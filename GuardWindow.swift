import AppKit
import QuartzCore

enum Notice: Equatable {
    case confirmEnrollment, authIncomplete
    case turn, center
    case verify, blink, enroll(Int), permission, dark, missing, multiple, camera, black
    case mismatch, timeout, setup, incomplete, owner, registered, replacing, initial, saving, denied
    var copy: (String, String) {
        switch self {
        case .confirmEnrollment: return ("Регистрация лица", "Подтвердите регистрацию в системном окне macOS.")
        case .authIncomplete: return ("Регистрация лица", "macOS не подтвердила личность. Повторите попытку.")
        case .turn: return ("Проверка лица", "Слегка поверните голову в любую сторону.")
        case .center: return ("Проверка лица", "Снова посмотрите прямо в камеру.")
        case .verify: return ("Посмотрите в камеру", "Идёт проверка для открытия Telegram.")
        case .blink: return ("Посмотрите в камеру", "Медленно моргните и снова откройте глаза.")
        case .enroll(let n): return ("Регистрация лица", ["Посмотрите прямо.", "Слегка поверните голову в любую сторону.", "Поверните голову в противоположную сторону."][min(n / 6, 2)])
        case .permission: return ("Разрешите доступ к камере", "Включите Telegram Guard в настройках камеры.")
        case .dark: return ("Недостаточно света", "Повернитесь к источнику света.")
        case .missing: return ("Лицо не видно", "Посмотрите в камеру и расположите лицо в центре кадра.")
        case .multiple: return ("В кадре несколько человек", "Для проверки в кадре должны остаться только вы.")
        case .camera: return ("Камера недоступна", "Не удалось получить изображение с камеры.")
        case .black: return ("Изображение слишком тёмное", "Проверьте шторку камеры и освещение.")
        case .mismatch, .timeout: return ("Не удалось подтвердить лицо", "Для доступа потребуется новая проверка.")
        case .setup: return ("Проверка недоступна", "Проверьте регистрацию лица и доступ к Связке ключей.")
        case .incomplete: return ("Регистрация не завершена", "Запустите регистрацию ещё раз при хорошем освещении.")
        case .saving: return ("Не удалось сохранить лицо", "Проверьте доступ к Связке ключей.")
        case .owner: return ("Подтвердите вход", "Используйте системную проверку владельца Mac.")
        case .registered: return ("Лицо зарегистрировано", "Профиль сохранён в Связке ключей.")
        case .replacing: return ("Регистрация лица", "После успешной регистрации новое лицо заменит текущее.")
        case .initial: return ("Регистрация лица", "Для регистрации понадобится камера. Кадры обрабатываются на этом Mac.")
        case .denied: return ("Подтверждение отменено", "Доступ к Telegram закрыт.")
        }
    }
}

final class Preview: NSView {
    var picture: NSImage? { didSet { needsDisplay = true } }
    var symbol = "camera" { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(roundedRect: bounds, xRadius: 12, yRadius: 12).addClip()
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua,.aqua]) == .darkAqua ?
                NSColor(white: 0.18, alpha: 1) : NSColor(white: 0.91, alpha: 1)
        }.setFill()
        bounds.fill()
        if let image = picture, image.size.width > 0, image.size.height > 0 {
            let scale = max(bounds.width / image.size.width, bounds.height / image.size.height)
            let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
            let mirror = NSAffineTransform()
            mirror.translateX(by: bounds.width, yBy: 0); mirror.scaleX(by: -1, yBy: 1); mirror.concat()
            image.draw(in: NSRect(x: (bounds.width-size.width)/2, y: (bounds.height-size.height)/2, width: size.width, height: size.height))
        } else if let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 26, weight: .regular).applying(.init(hierarchicalColor: .secondaryLabelColor))) {
            icon.draw(at: NSPoint(x: bounds.midX-icon.size.width/2, y: bounds.midY-icon.size.height/2), from: .zero, operation: .sourceOver, fraction: 1)
        }
    }
}

final class CancelWindow: NSWindow {
    var cancel: () -> Void = {}
    override func cancelOperation(_ sender: Any?) { cancel() }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.keyCode == 53 { cancel(); return true }
        return super.performKeyEquivalent(with: event)
    }
}

final class GuardWindow: NSObject, NSWindowDelegate {
    let window: CancelWindow, enrollment: Bool
    let preview = Preview(), progress = NSProgressIndicator()
    let title = NSTextField(wrappingLabelWithString: ""), detail = NSTextField(wrappingLabelWithString: "")
    let intro = NSTextField(wrappingLabelWithString: "Это лицо будет использоваться для открытия Telegram.")
    let counter = NSTextField(labelWithString: "")
    let primary = NSButton(), settings = NSButton()
    private let column = NSStackView(), actions = NSStackView(), meter = NSStackView()
    var onPrimary: () -> Void = {}, onCancel: () -> Void = { exit(4) }
    private var spoken = ""
    init(enroll: Bool) {
        enrollment = enroll
        let size = NSSize(width: enroll ? 480 : 400, height: enroll ? 455 : 340)
        window = CancelWindow(contentRect: NSRect(origin: .zero,size: size), styleMask: [.titled,.closable,.resizable], backing: .buffered, defer: false)
        super.init()
        window.title = "Telegram Guard"; window.isOpaque = true
        window.backgroundColor = .windowBackgroundColor
        window.contentMinSize = size; window.isReleasedWhenClosed = false; window.delegate = self
        window.cancel = { [weak self] in self?.onCancel() }
        window.animationBehavior = .none
        let body = window.contentView!
        column.orientation = .vertical; column.spacing = 8
        column.alignment = enroll ? .leading : .centerX
        column.translatesAutoresizingMaskIntoConstraints = false
        body.addSubview(column)
        NSLayoutConstraint.activate([column.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 24),
            column.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -24),
            (enroll ? column.centerYAnchor.constraint(equalTo: body.centerYAnchor) : column.topAnchor.constraint(equalTo: body.topAnchor, constant: 36)),
            column.topAnchor.constraint(greaterThanOrEqualTo: body.topAnchor, constant: 24)])
        title.font = .systemFont(ofSize: max(21, NSFont.systemFontSize + 8), weight: .semibold)
        for field in [intro,detail] { field.font = .systemFont(ofSize: max(14,NSFont.systemFontSize)); field.textColor = .secondaryLabelColor }
        for field in [title,detail,intro] {
            field.alignment = enroll ? .left : .center
            field.lineBreakMode = .byWordWrapping
            field.maximumNumberOfLines = 0
            field.preferredMaxLayoutWidth = size.width-48
            field.setContentCompressionResistancePriority(.required, for: .vertical)
        }
        if enroll { column.addArrangedSubview(title); column.addArrangedSubview(intro); column.setCustomSpacing(16, after: intro) }
        column.addArrangedSubview(preview)
        preview.widthAnchor.constraint(equalToConstant: enroll ? 432 : 224).isActive = true
        preview.heightAnchor.constraint(equalToConstant: enroll ? 260 : 150).isActive = true
        preview.setAccessibilityElement(true); preview.setAccessibilityRole(.image); preview.setAccessibilityLabel("Зеркальное изображение с камеры")
        column.setCustomSpacing(16, after: preview)
        if !enroll { column.addArrangedSubview(title) }
        column.addArrangedSubview(detail)
        for field in enroll ? [title,intro,detail] : [title,detail] {
            field.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }
        if enroll {
            meter.orientation = .horizontal; meter.spacing = 10
            progress.isIndeterminate = false; progress.minValue = 0; progress.maxValue = 18
            progress.setAccessibilityLabel("Принято кадров")
            counter.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            counter.textColor = .secondaryLabelColor
            meter.addArrangedSubview(progress); meter.addArrangedSubview(counter)
            column.addArrangedSubview(meter); meter.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
            setCount(0)
        }
        actions.orientation = .vertical; actions.spacing = 6; actions.alignment = enroll ? .leading : .centerX
        for button in [primary,settings] {
            button.bezelStyle = .rounded; button.target = self; actions.addArrangedSubview(button)
        }
        primary.action = #selector(act); primary.keyEquivalent = "\r"; primary.bezelColor = .controlAccentColor
        settings.title = "Открыть Системные настройки"; settings.action = #selector(openSettings)
        column.addArrangedSubview(actions); actions.isHidden = true
        window.center()
    }
    func setCount(_ count: Int) {
        progress.doubleValue = Double(count); counter.stringValue = "\(count) из 18"
    }
    func show(_ notice: Notice, action: String? = nil, settingsLink: Bool = false, closedTelegram: Bool = false) {
        let (heading, hint) = notice.copy
        title.stringValue = enrollment && notice != .registered ? "Регистрация лица" : heading
        let enrollmentHint = enrollment && heading != title.stringValue ? "\(heading). \(hint)" : hint
        detail.stringValue = closedTelegram ? "\(hint) Telegram закрыт." : enrollmentHint
        if case .enroll(let n) = notice { setCount(n) }
        primary.isHidden = action == nil; primary.title = action ?? ""
        settings.isHidden = !settingsLink; actions.isHidden = action == nil && !settingsLink
        meter.isHidden = [.initial,.replacing,.registered].contains(notice)
        if [.camera,.black,.permission,.setup,.saving,.multiple,.mismatch,.timeout,.incomplete,.denied,.registered].contains(notice) {
            preview.picture = nil
            preview.symbol = notice == .registered ? "person.crop.circle" : (notice == .permission ? "lock" : "exclamationmark.triangle")
        }
        window.contentView?.layoutSubtreeIfNeeded()
        let minimum = max(enrollment ? 455.0 : 340.0, column.fittingSize.height + (enrollment ? 48 : 60))
        window.contentMinSize = NSSize(width: enrollment ? 480 : 400,height: minimum)
        if let body = window.contentView, body.bounds.height < minimum {
            window.setContentSize(NSSize(width: body.bounds.width,height: minimum))
        }
        let announcement = title.stringValue + ". " + detail.stringValue
        if spoken != announcement && window.isVisible {
            NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [.announcement: announcement, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
        spoken = announcement
    }
    func present() {
        window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
    }
    @objc func act() { onPrimary() }
    @objc func openSettings() { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")!) }
    func windowShouldClose(_ sender: NSWindow) -> Bool { onCancel(); return false }
}
