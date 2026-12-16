import AppKit
import AVFoundation
import Vision
import CoreImage

struct Reply: Decodable { let state: String; let vector: [Double]? }
final class Engine {
    let process = Process(), input = Pipe(), output = Pipe()
    init() throws {
        let resources = Bundle.main.resourceURL!
        let root = Bundle.main.bundleURL.deletingLastPathComponent()
        process.executableURL = root.appendingPathComponent("venv/bin/python3")
        process.arguments = ["-I", "-B", resources.appendingPathComponent("face.py").path]
        process.standardInput = input
        process.standardOutput = output
        try process.run()
    }
    deinit {
        try? input.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
    }
    func infer(_ data: Data) throws -> Reply {
        var length = UInt32(data.count).bigEndian
        try input.fileHandleForWriting.write(contentsOf: withUnsafeBytes(of: &length) { Data($0) } + data)
        var result = Data()
        while result.count < 16384 {
            let chunk = output.fileHandleForReading.availableData
            guard !chunk.isEmpty else { throw GuardError.engine }
            result.append(chunk)
            if result.last == 10 { return try JSONDecoder().decode(Reply.self, from: result) }
        }
        throw GuardError.engine
    }
}

final class Frames: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let lock = NSCondition()
    var latest: CVPixelBuffer?
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        lock.lock(); defer { lock.unlock() }
        latest = CMSampleBufferGetImageBuffer(sampleBuffer)
        lock.signal()
    }
    func next() -> CVPixelBuffer? {
        lock.lock(); defer { lock.unlock() }
        if latest == nil { _ = lock.wait(until: Date().addingTimeInterval(0.4)) }
        defer { latest = nil }
        return latest
    }
}
func cameraAllowed() -> Bool {
    if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
        let done = DispatchSemaphore(value: 0)
        AVCaptureDevice.requestAccess(for: .video) { _ in done.signal() }
        _ = done.wait(timeout: .now() + 60)
    }
    return AVCaptureDevice.authorizationStatus(for: .video) == .authorized
}
struct Blink {
    var openRatio = 0.0, closedAt: Double?, passed = false
    mutating func see(_ ratio: Double, at t: Double) {
        if let start = closedAt {
            if t-start > 0.85 { closedAt = nil }
            else if ratio >= max(0.16, openRatio * 0.78) { passed = true; closedAt = nil }
        } else if openRatio >= 0.18 && ratio < openRatio * 0.55 {
            closedAt = t
        }
        openRatio = max(openRatio, min(0.40, ratio))
    }
}
func eyeRatio(_ region: VNFaceLandmarkRegion2D?, _ box: CGRect, _ image: CVPixelBuffer) -> Double? {
    guard let points = region?.normalizedPoints, points.count >= 4 else { return nil }
    let xs = points.map { Double($0.x) }, ys = points.map { Double($0.y) }
    let width = (xs.max()! - xs.min()!) * box.width * Double(CVPixelBufferGetWidth(image))
    guard width > 2 else { return nil }
    return (ys.max()! - ys.min()!) * box.height * Double(CVPixelBufferGetHeight(image)) / width
}
func scan(enroll: Bool, frameUpdate: (Data) -> Void, tell: (Notice) -> Void, commit: ([Double]) throws -> Void) -> (Int32, Notice) {
    var last: Data?
    func reject(_ reason: Notice, _ code: Int32 = 1) -> (Int32, Notice) {
        if !enroll { retainFailure(last, reason.copy.0) }
        return (code, reason)
    }
    do {
        let owner = enroll ? [] : try template()
        guard cameraAllowed() else { return reject(.permission, 2) }
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .unspecified) ?? AVCaptureDevice.default(for: .video) else { return reject(.camera, 2) }
        let input: AVCaptureDeviceInput
        do { input = try AVCaptureDeviceInput(device: device) } catch { return reject(.camera, 2) }
        let session = AVCaptureSession(), output = AVCaptureVideoDataOutput(), frames = Frames()
        if session.canSetSessionPreset(.vga640x480) { session.sessionPreset = .vga640x480 }
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.alwaysDiscardsLateVideoFrames = true
        guard session.canAddInput(input) else { return reject(.camera, 2) }
        session.addInput(input)
        guard session.canAddOutput(output) else { return reject(.camera, 2) }
        session.addOutput(output)
        if let connection = output.connection(with: .video), connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = false
        }
        output.setSampleBufferDelegate(frames, queue: DispatchQueue(label: "guard.frames"))
        let engine = try Engine(), renderer = CIContext()
        session.startRunning(); defer { session.stopRunning() }
        var blink = Blink(), samples = [[Double]](), seen = 0, lit = 0, captured = 0
        let turnFirst = Bool.random()
        var turned = false, centered = false
        var lastSample = -1.0, turnDirection = 0.0
        if enroll { tell(.enroll(0)) }
        let start = ProcessInfo.processInfo.systemUptime
        while true {
            let t = ProcessInfo.processInfo.systemUptime - start
            if t >= (enroll ? 30 : 5) { break }
            guard let frame = frames.next() else { continue }
            captured += 1
            guard let jpeg = renderer.jpegRepresentation(of: CIImage(cvPixelBuffer: frame), colorSpace: CGColorSpaceCreateDeviceRGB(), options: [:]) else { throw GuardError.camera }
            last = jpeg
            frameUpdate(jpeg)
            let prediction = try engine.infer(jpeg)
            if prediction.state == "multiple" { return reject(.multiple) }
            if prediction.state != "dark" { lit += 1 }
            let request = VNDetectFaceLandmarksRequest()
            try VNImageRequestHandler(cvPixelBuffer: frame, options: [:]).perform([request])
            let faces = request.results ?? []
            if faces.count > 1 { return reject(.multiple) }
            guard let face = faces.first, let v = prediction.vector, valid(v) else {
                tell(prediction.state == "dark" ? .dark : .missing)
                if !enroll { seen = 0; blink = Blink(); turned = false; centered = false }
                continue
            }
            if let reference = enroll ? samples.first : owner, similarity(reference, v) < matchThreshold { return reject(.mismatch) }
            seen += 1
            if enroll {
                let phase = samples.count / 6
                let yaw = face.yaw?.doubleValue ?? 0
                if phase == 1 && turnDirection == 0 && abs(yaw) > 0.14 { turnDirection = yaw > 0 ? 1 : -1 }
                let wanted = phase == 0 ? abs(yaw) < 0.16 : (phase == 1 ? yaw * turnDirection > 0.14 : yaw * turnDirection < -0.14)
                if wanted && t-lastSample >= 0.18 {
                    samples.append(v); lastSample = t
                }
                if samples.count == 18 {
                    let sum = samples.reduce(Array(repeating: 0.0, count: 128)) { zip($0,$1).map(+) }
                    let norm = sqrt(similarity(sum,sum))
                    do { try commit(sum.map { $0/norm }) } catch { return reject(.saving, 3) }
                    return (0, .registered)
                }
                tell(.enroll(samples.count))
            } else if let left = eyeRatio(face.landmarks?.leftEye, face.boundingBox, frame),
                      let right = eyeRatio(face.landmarks?.rightEye, face.boundingBox, frame) {
                if !centered && (turnFirst || blink.passed) {
                    tell(turned ? .center : .turn)
                    if let yaw = face.yaw?.doubleValue {
                        if abs(yaw) > 0.18 { turned = true }
                        if turned && abs(yaw) < 0.10 { centered = true }
                    }
                } else if !blink.passed {
                    tell(.blink)
                    blink.see((left+right)/2, at: t)
                } else { tell(.verify) }
                if seen >= 5 && centered && blink.passed && t >= 3 { return (0, .verify) }
            }
        }
        if captured == 0 { return reject(.camera, 2) }
        if lit == 0 { return reject(.black, 2) }
        return reject(enroll ? .incomplete : .timeout)
    } catch {
        let diagnostic = error as NSError
        audit("Ошибка обработки камеры: \(diagnostic.domain), код \(diagnostic.code)")
        return reject(.setup, 3)
    }
}
