import AppKit
import AVFoundation

// Keep single-frame changes off the display while retaining every accepted count.
struct StableNotice {
    var candidate: Notice?, since = 0.0, displayed: Notice?
    mutating func update(_ next: Notice, time: Double) -> Bool {
        if candidate != next { candidate = next; since = time }
        let transient = next == .missing || next == .dark
        guard next != displayed, !transient || time-since >= 0.45 else { return false }
        displayed = next; return true
    }
}
let cancelCode: Int32 = 4
final class Flow {
    let ui: GuardWindow, enroll: Bool, lastAttempt: Bool
    var stable = StableNotice(), committed = false
    init(enroll: Bool, lastAttempt: Bool) {
        self.enroll = enroll; self.lastAttempt = lastAttempt
        ui = GuardWindow(enroll: enroll)
    }
    func start() {
        ui.onCancel = { [self] in exit(committed ? 0 : cancelCode) }
        if enroll {
            NSApp.setActivationPolicy(.regular)
            let replacing: Bool
            do { _ = try template(); replacing = true }
            catch GuardError.keychain(errSecItemNotFound) { replacing = false }
            catch { end(3, .setup); ui.present(); return }
            ui.show(replacing ? .replacing : .initial, action: replacing ? "Заменить зарегистрированное лицо…" : "Начать регистрацию")
            ui.onPrimary = beginEnrollment
        } else if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
            ui.show(.verify, action: "Разрешить использование камеры")
            ui.detail.stringValue = "Камера нужна для локальной проверки лица."
            ui.onPrimary = { [self] in beginVerify() }
        } else { beginVerify() }
        ui.present()
    }
    func beginEnrollment() {
        stable = StableNotice()
        ui.setCount(0)
        ui.preview.picture = nil
        ui.preview.symbol = "camera"
        ui.show(.confirmEnrollment)
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            if authenticate("Зарегистрировать лицо для открытия Telegram") { capture(); return }
            DispatchQueue.main.async { [self] in
                ui.show(.authIncomplete, action: "Попробовать снова")
                ui.onPrimary = beginEnrollment
                ui.present()
            }
        }
    }
    func beginVerify() {
        ui.show(.verify)
        DispatchQueue.global(qos: .userInitiated).async { [self] in capture() }
    }
    func capture() {
        let (code, reason) = scan(enroll: enroll, frameUpdate: { data in
            DispatchQueue.main.async { [self] in ui.preview.picture = NSImage(data: data) }
        }, tell: { notice in
            DispatchQueue.main.async { [self] in
                if stable.update(notice, time: ProcessInfo.processInfo.systemUptime) { ui.show(notice) }
            }
        }, commit: { vector in
            // Serialize the Keychain commit with the close and Escape handlers.
            try DispatchQueue.main.sync { try save(vector); self.committed = true }
        })
        DispatchQueue.main.async { [self] in end(code, reason) }
    }
    func grant() -> Never {
        if #available(macOS 14.0, *), CommandLine.arguments.count >= 3,
           let pid = Int32(CommandLine.arguments[2]),
           let target = NSRunningApplication(processIdentifier: pid), targetIDs.contains(target.bundleIdentifier ?? "") {
            NSApp.yieldActivation(to: target)
        }
        ui.window.orderOut(nil)
        exit(0)
    }
    func end(_ code: Int32, _ reason: Notice) {
        if code == 0 && !enroll { grant() }
        if code == 0 {
            do { try enableService() }
            catch {
                ui.show(.registered, action: "Повторить запуск службы")
                ui.detail.stringValue = "Лицо сохранено. Не удалось включить службу."
                ui.onPrimary = { [self] in end(0, .registered) }
                return
            }
            ui.show(.registered, action: "Готово"); ui.onPrimary = { exit(0) }
            return
        }
        if !enroll && (code == 2 || (code == 1 && lastAttempt)) {
            ui.show(reason, action: "Подтвердить через macOS", settingsLink: reason == .permission)
            ui.onPrimary = { [self] in
                ui.show(.owner)
                DispatchQueue.global(qos: .userInitiated).async { [self] in
                    if authenticate("Разрешить запуск Telegram") { DispatchQueue.main.async { self.grant() }; return }
                    DispatchQueue.main.async { self.deny(.denied, code: cancelCode) }
                }
            }
        } else if enroll {
            ui.show(reason, action: "Попробовать снова", settingsLink: reason == .permission)
            ui.onPrimary = start
            ui.present()
        } else { deny(reason, code: code) }
    }
    func deny(_ reason: Notice, code: Int32) {
        ui.show(reason, action: "Закрыть")
        ui.onPrimary = { exit(code) }
        // The agent terminates the target while this error remains readable.
        FileHandle.standardOutput.write(Data("deny \(code)\n".utf8))
        DispatchQueue.global().async { [self] in
            if readLine() == "closed" { DispatchQueue.main.async { self.ui.show(reason, action: "Закрыть", closedTelegram: true) } }
        }
    }
}

func launchctl(_ args: [String]) throws -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    process.arguments = args; process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run(); process.waitUntilExit()
    return process.terminationStatus
}
let jobDomain = "gui/\(getuid())", jobLabel = "local.telegram-guard"
func enableService() throws {
    _ = try template()
    let dir = home.appendingPathComponent("Library/LaunchAgents")
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let plist = dir.appendingPathComponent(jobLabel + ".plist")
    let fields: [String: Any] = ["Label": jobLabel, "ProgramArguments": [Bundle.main.executableURL!.path, "agent"],
        "RunAtLoad": true, "KeepAlive": true, "LimitLoadToSessionType": "Aqua", "ThrottleInterval": 2, "Umask": 0o077]
    let data = try PropertyListSerialization.data(fromPropertyList: fields, format: .xml, options: 0)
    try data.write(to: plist, options: .atomic)
    guard try launchctl(["enable", jobDomain + "/" + jobLabel]) == 0 else { throw GuardError.invalid }
    if try launchctl(["print", jobDomain + "/" + jobLabel]) != 0 {
        guard try launchctl(["bootstrap", jobDomain, plist.path]) == 0 else { throw GuardError.invalid }
    }
}
final class MenuController: NSObject, NSMenuDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let status = NSMenuItem(), registration = NSMenuItem()
    let active: Bool
    var child: Process?
    init(active: Bool) {
        self.active = active
        super.init()
        let menu = NSMenu()
        menu.delegate = self; menu.autoenablesItems = false
        item.button?.image = NSImage(systemSymbolName: "lock", accessibilityDescription: "Telegram Guard")
        item.button?.image?.isTemplate = true
        status.isEnabled = false; menu.addItem(status); menu.addItem(.separator())
        registration.target = self; registration.action = #selector(register)
        menu.addItem(registration); item.menu = menu
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        let has: Bool
        do { _ = try template(); has = true; status.title = active ? "Защита активна" : "Сервис недоступен" }
        catch GuardError.keychain(errSecItemNotFound) { has = false; status.title = "Нужно зарегистрировать лицо" }
        catch { has = false; status.title = "Связка ключей недоступна" }
        registration.title = has ? "Заменить зарегистрированное лицо…" : "Зарегистрировать лицо…"
        registration.isEnabled = child?.isRunning != true
    }
    @objc func register() {
        let p = Process(); p.executableURL = Bundle.main.executableURL; p.arguments = ["enroll"]
        p.terminationHandler = { [weak self] _ in DispatchQueue.main.async {
            if self?.active == false, (try? launchctl(["print", jobDomain + "/" + jobLabel])) == 0 { exit(0) }
        }}
        do { try p.run(); child = p } catch { NSSound.beep() }
    }
}
