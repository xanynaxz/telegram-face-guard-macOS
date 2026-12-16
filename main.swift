import AppKit
import Security

umask(0o077)
signal(SIGTERM, SIG_DFL)
signal(SIGPIPE, SIG_IGN)
let mode = CommandLine.arguments.dropFirst().first ?? "start"
if mode == "authorize-stop" {
    exit(authenticate("Отключить защиту Telegram") ? 0 : 1)
}
if mode == "delete-key" {
    guard authenticate("Удалить профиль Telegram Guard") else { exit(1) }
    let result = SecItemDelete(key as CFDictionary)
    exit(result == errSecSuccess || result == errSecItemNotFound ? 0 : 1)
}
if mode == "require-profile" { exit((try? template()) == nil ? 1 : 0) }
if mode == "profile" {
    do { _ = try template(); print("В Keychain зарегистрировано одно лицо") }
    catch GuardError.keychain(errSecItemNotFound) { print("Лицо ещё не зарегистрировано") }
    catch { print("Keychain недоступен или профиль повреждён"); exit(1) }
    exit(0)
}
if mode == "selftest" {
    var a = Blink(), b = Blink()
    for (i,v) in [0.24, 0.08, 0.23].enumerated() { a.see(v, at: Double(i)/10) }
    for i in 0..<20 { b.see(0.24, at: Double(i)/10) }
    guard a.passed && !b.passed && !valid([1]) else { exit(1) }
    print("Blink sequence, static frame, invalid template: OK"); exit(0)
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let agent = GuardAgent()
var flow: Flow?, menu: MenuController?
#if UI_TEST
if mode == "ui-test" { runInterfaceTests(); exit(0) }
#endif
switch mode {
case "agent":
    agent.start(); menu = MenuController(active: true)
case "start":
    do {
        try enableService()
        exit(0)
    } catch GuardError.keychain(errSecItemNotFound) {
        flow = Flow(enroll: true, lastAttempt: false)
        flow!.start()
    } catch {
        let alert = NSAlert()
        alert.messageText = "Не удалось включить защиту"
        alert.informativeText = "Проверьте доступ к Связке ключей и разрешение для Telegram Guard в объектах входа macOS."
        app.activate(ignoringOtherApps: true)
        alert.runModal()
        exit(1)
    }
case "menu":
    if (try? launchctl(["print", jobDomain + "/" + jobLabel])) == 0 { exit(0) }
    menu = MenuController(active: false)
case "verify", "enroll":
    flow = Flow(enroll: mode == "enroll", lastAttempt: CommandLine.arguments.last == "last")
    flow!.start()
default: exit(64)
}
app.run()
