import AppKit
import Security
import LocalAuthentication
import Darwin

let fm = FileManager.default
let home = fm.homeDirectoryForCurrentUser
let logURL = home.appendingPathComponent("Library/Logs/telegram-guard.log")
let photos = home.appendingPathComponent("Library/Logs/telegram-guard-failures")
let service = "local.telegram-guard.sface.v1"
let targetIDs: Set<String> = ["com.tdesktop.Telegram", "ru.keepcoder.Telegram", "org.telegram.desktop"]
let matchThreshold = 0.55 // cosine similarity between unit SFace vectors
func audit(_ message: String) {
#if UI_TEST
    print("TEST:", message)
#else
    let fd = open(logURL.path, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { return }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    try? file.write(contentsOf: Data("\(ISO8601DateFormatter().string(from: Date())) \(message)\n".utf8))
#endif
}
func prunePhotos() {
    let keys: Set<URLResourceKey> = [.creationDateKey, .isRegularFileKey, .isSymbolicLinkKey]
    guard photos.resolvingSymlinksInPath().path == photos.standardizedFileURL.path,
          let files = try? fm.contentsOfDirectory(at: photos, includingPropertiesForKeys: Array(keys)) else { return }
    let snapshots = files.compactMap { url -> (URL, Date)? in
        guard url.pathExtension == "jpg", UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil,
              let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true,
              values.isSymbolicLink == false, let date = values.creationDate else { return nil }
        return (url, date)
    }.sorted { $0.1 > $1.1 }
    for (index, entry) in snapshots.enumerated() where index >= 20 || entry.1.timeIntervalSinceNow < -604800 {
        do { try fm.removeItem(at: entry.0) } catch { audit("Не удалось удалить старый снимок") }
    }
}
func retainFailure(_ data: Data?, _ reason: String) {
    guard let data = data else { audit("\(reason) (кадр недоступен)"); return }
    do {
        try fm.createDirectory(at: photos, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard photos.resolvingSymlinksInPath().path == photos.standardizedFileURL.path else { throw GuardError.invalid }
        let name = UUID().uuidString + ".jpg"
        try data.write(to: photos.appendingPathComponent(name), options: .withoutOverwriting)
        prunePhotos()
        audit("\(reason) фото=\(name)")
    } catch { audit("\(reason) (ошибка сохранения фото)") }
}
enum GuardError: Error { case invalid, keychain(OSStatus), camera, engine }
let key: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                          kSecAttrService as String: service, kSecAttrAccount as String: "owner"]
func template() throws -> [Double] {
    var query = key
    query[kSecReturnData as String] = true
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    guard status == errSecSuccess else { throw GuardError.keychain(status) }
    guard let data = item as? Data else { throw GuardError.invalid }
    let vector = try JSONDecoder().decode([Double].self, from: data)
    guard valid(vector) else { throw GuardError.invalid }
    return vector
}
func valid(_ vector: [Double]) -> Bool {
    vector.count == 128 && abs(similarity(vector, vector) - 1) < 0.001
}
func similarity(_ a: [Double], _ b: [Double]) -> Double { zip(a,b).reduce(0) { $0 + $1.0 * $1.1 } }
func save(_ vector: [Double]) throws {
    guard valid(vector) else { throw GuardError.invalid }
    let fields: [String: Any] = [kSecValueData as String: try JSONEncoder().encode(vector),
                                  kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
    var status = SecItemUpdate(key as CFDictionary, fields as CFDictionary)
    if status == errSecItemNotFound { status = SecItemAdd(key.merging(fields) { $1 } as CFDictionary, nil) }
    guard status == errSecSuccess else { throw GuardError.keychain(status) }
}
func authenticate(_ reason: String) -> Bool {
    let context = LAContext()
    var error: NSError?
    guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else { return false }
    let done = DispatchSemaphore(value: 0)
    var granted = false
    context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { success, _ in
        granted = success
        done.signal()
    }
    if done.wait(timeout: .now() + 60) == .timedOut { context.invalidate(); return false }
    return granted
}
