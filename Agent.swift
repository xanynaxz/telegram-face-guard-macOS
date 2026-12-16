import AppKit

final class Attempt {
    let app: NSRunningApplication
    var worker: Process?
    init(_ app: NSRunningApplication) { self.app = app }
    func signal(_ signal: Int32) -> Bool {
        guard !app.isTerminated, app.processIdentifier > 1,
              NSRunningApplication(processIdentifier: app.processIdentifier) == app else { return false }
        return Darwin.kill(app.processIdentifier, signal) == 0
    }
}
final class GuardAgent {
    let ws = NSWorkspace.shared
    var pending = [pid_t: Attempt](), admitted = [pid_t: NSRunningApplication]()
    var failures = 0, sleeping = false
    var timer: Timer?, shutdown: DispatchSourceSignal?
    func start() {
        prunePhotos()
        let nc = ws.notificationCenter
        for name in [NSWorkspace.willLaunchApplicationNotification, NSWorkspace.didLaunchApplicationNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { [self] note in
                if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication { inspect(app) }
            }
        }
        nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [self] _ in
            sleeping = true; invalidate(); sweep()
        }
        nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [self] _ in
            sleeping = false; invalidate(); sweep()
        }
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { [self] in
            for item in pending.values { cancel(item); _ = item.signal(SIGKILL) }
            exit(0)
        }
        source.resume(); shutdown = source
        sweep()
        timer = Timer.scheduledTimer(withTimeInterval: 0.75, repeats: true) { [self] _ in sweep() }
        audit("Служба запущена")
    }
    func cancel(_ item: Attempt) { if let p = item.worker, p.isRunning { p.terminate() }; item.worker = nil }
    func invalidate() {
        for item in pending.values { cancel(item) }
        pending.removeAll(); admitted.removeAll()
    }
    func sweep() {
        admitted = admitted.filter { !$0.value.isTerminated }
        for (pid,item) in pending where item.app.isTerminated { cancel(item); pending.removeValue(forKey: pid) }
        for app in ws.runningApplications { inspect(app) }
    }
    func inspect(_ app: NSRunningApplication) {
        guard targetIDs.contains(app.bundleIdentifier ?? ""), !app.isTerminated else { return }
        let pid = app.processIdentifier
        if admitted[pid] == app || pending[pid]?.app == app { return }
        let item = Attempt(app)
        _ = app.hide()
        guard item.signal(SIGSTOP) else {
            let closed = app.forceTerminate()
            audit(closed ? "Запрошено закрытие Telegram после сбоя блокировки" : "Не удалось заблокировать Telegram")
            return
        }
        pending[pid] = item
        if !sleeping { run(item) }
    }
    func finish(_ item: Attempt, granted: Bool) {
        let pid = item.app.processIdentifier
        pending.removeValue(forKey: pid)
        if granted && item.signal(SIGCONT) {
            admitted[pid] = item.app; failures = 0
            _ = item.app.unhide()
            if #available(macOS 14.0, *) { NSApp.yieldActivation(to: item.app) }
            if !item.app.activate(options: []) { audit("macOS не передала фокус Telegram") }
            audit("Доступ разрешён pid=\(pid)")
        } else {
            // SIGTERM remains pending on a stopped process. Never resume on denial.
            _ = item.signal(SIGTERM); _ = item.signal(SIGKILL)
            audit("Доступ отклонён pid=\(pid)")
        }
    }
    func run(_ item: Attempt) {
        let p = Process(), pid = item.app.processIdentifier
        p.executableURL = Bundle.main.executableURL
        let replies = Pipe(), commands = Pipe()
        p.standardOutput = replies; p.standardInput = commands
        p.arguments = ["verify", String(pid), failures >= 2 ? "last" : "first"]
        replies.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            guard let message = String(data: data, encoding: .utf8),
                  ["deny 1\n","deny 3\n","deny 4\n"].contains(message) else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.pending[pid] === item, item.worker === p else { return }
                if message == "deny 1\n" { self.failures += 1 }
                self.finish(item, granted: false)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    if item.app.isTerminated { try? commands.fileHandleForWriting.write(contentsOf: Data("closed\n".utf8)) }
                    try? commands.fileHandleForWriting.close()
                }
            }
        }
        item.worker = p
        p.terminationHandler = { [weak self] process in DispatchQueue.main.async {
            guard let self = self, self.pending[pid] === item, item.worker === process else { return }
            guard !item.app.isTerminated, process.terminationReason == .exit else { self.finish(item, granted: false); return }
            let code = process.terminationStatus
            if code == 0 { self.finish(item, granted: true); return }
            if code == 1 { self.failures += 1 }
            self.finish(item, granted: false)
        }}
        do { try p.run() } catch { audit("Не удалось начать проверку"); finish(item, granted: false); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 150) { [weak self] in
            guard let self = self, self.pending[pid] === item, item.worker === p else { return }
            self.cancel(item); self.finish(item, granted: false)
        }
    }
}
