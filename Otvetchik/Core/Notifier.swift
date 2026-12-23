import Foundation
import UserNotifications

/// Локальные уведомления о новых сообщениях с действиями: «Ответить», шаблоны, «Прочитано».
@MainActor
enum Notifier {
    static let messageCategory = "vk.message"
    static let replyAction = "reply"
    static let readAction = "read"
    static let templatePrefix = "tpl."

    private static let watermarkKey = "notify.watermark"
    private static let notifiedKey = "notify.keys"

    static func requestAuthorization() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        if settings.authorizationStatus == .notDetermined {
            return (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        }
        return settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
    }

    /// Категория «по умолчанию» — с закреплёнными шаблонами; плюс категории под подсказки
    /// (набор шаблонов зависит от текста сообщения). Наборы помним, чтобы кнопки
    /// у старых уведомлений не пропадали после перезапуска.
    static func registerCategories() {
        let store = TemplateStore.shared
        var categories: Set<UNNotificationCategory> = [makeCategory(messageCategory, store.inNotifications)]
        for combo in combos {
            let templates = combo.compactMap { s in UUID(uuidString: s).flatMap { store.template(id: $0) } }
            if !templates.isEmpty {
                categories.insert(makeCategory(categoryId(combo), templates))
            }
        }
        UNUserNotificationCenter.current().setNotificationCategories(categories)
    }

    private static let combosKey = "notify.combos"

    private static var combos: [[String]] {
        get { (UserDefaults.standard.array(forKey: combosKey) as? [[String]]) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: combosKey) }
    }

    private static func categoryId(_ combo: [String]) -> String {
        messageCategory + "." + combo.map { String($0.prefix(8)) }.joined(separator: ".")
    }

    private static func makeCategory(_ id: String, _ templates: [MessageTemplate]) -> UNNotificationCategory {
        var actions: [UNNotificationAction] = [
            UNTextInputNotificationAction(identifier: replyAction, title: "Ответить", options: [],
                                          textInputButtonTitle: "Отправить", textInputPlaceholder: "Сообщение"),
        ]
        for t in templates {
            actions.append(UNNotificationAction(identifier: templatePrefix + t.id.uuidString, title: t.title, options: [],
                                                icon: UNNotificationActionIcon(systemImageName: "text.bubble")))
        }
        actions.append(UNNotificationAction(identifier: readAction, title: "Прочитано", options: [],
                                            icon: UNNotificationActionIcon(systemImageName: "checkmark.circle")))
        return UNNotificationCategory(identifier: id, actions: actions, intentIdentifiers: [],
                                      hiddenPreviewsBodyPlaceholder: "Новое сообщение", options: [])
    }

    /// Категория под текст сообщения: подсказанные шаблоны идут первыми.
    private static func category(for text: String) async -> String {
        let store = TemplateStore.shared
        let templates = store.notificationActions(for: text)
        let combo = templates.map(\.id.uuidString)
        guard combo != store.inNotifications.map(\.id.uuidString) else { return messageCategory }
        var list = combos
        if list.last == combo { return categoryId(combo) }
        if let i = list.firstIndex(of: combo) {
            list.remove(at: i)
        }
        list.append(combo)
        if list.count > 40 { list.removeFirst(list.count - 40) }
        combos = list
        registerCategories()
        // Регистрация применяется асинхронно: дождаться, иначе у уведомления не будет кнопок.
        _ = await UNUserNotificationCenter.current().notificationCategories()
        return categoryId(combo)
    }

    // MARK: - Чтобы не напоминать об одном и том же дважды

    /// Наибольший id входящего, о котором уже знаем (показали уведомление или пользователь видел список).
    static var watermark: Int {
        get { UserDefaults.standard.integer(forKey: watermarkKey) }
        set { UserDefaults.standard.set(newValue, forKey: watermarkKey) }
    }

    static func raiseWatermark(_ id: Int) {
        if id > watermark { watermark = id }
    }

    private static func wasNotified(_ key: String) -> Bool {
        (UserDefaults.standard.stringArray(forKey: notifiedKey) ?? []).contains(key)
    }

    private static func remember(_ key: String) {
        var keys = UserDefaults.standard.stringArray(forKey: notifiedKey) ?? []
        keys.append(key)
        if keys.count > 400 { keys.removeFirst(keys.count - 400) }
        UserDefaults.standard.set(keys, forKey: notifiedKey)
    }

    /// strict: проверять и «водяной знак» (фоновая проверка, пересинхронизация), а не только повтор.
    static func post(_ m: VKMessage, sender: PeerInfo?, chatTitle: String?, strict: Bool) async {
        guard Prefs.notifications, !m.isOutgoing, !wasNotified(m.key) else { return }
        if strict && m.id != 0 && m.id <= watermark { return }
        remember(m.key)
        if m.id != 0 { raiseWatermark(m.id) }

        let c = UNMutableNotificationContent()
        let name = sender?.name ?? "Новое сообщение"
        c.title = chatTitle.map { "\(name) · \($0)" } ?? name
        c.body = Prefs.showText ? m.previewText : "Новое сообщение"
        c.sound = .default
        c.threadIdentifier = thread(m.peerId)
        c.categoryIdentifier = await category(for: m.text)
        c.userInfo = ["peer_id": m.peerId, "first_name": sender?.firstName ?? ""]
        if let url = sender?.photo, let attachment = await avatarAttachment(url) {
            c.attachments = [attachment]
        }
        let request = UNNotificationRequest(identifier: "msg.\(m.key)", content: c, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
    }

    /// Сообщение для самого пользователя: например, что ответ из уведомления не ушёл.
    static func postNotice(_ title: String, _ body: String, peer: Int?) async {
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.sound = .default
        if let peer {
            c.threadIdentifier = thread(peer)
            c.userInfo = ["peer_id": peer]
        }
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }

    static func clearDelivered(peer: Int) async {
        let center = UNUserNotificationCenter.current()
        let ids = await center.deliveredNotifications()
            .filter { $0.request.content.threadIdentifier == thread(peer) }
            .map(\.request.identifier)
        if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
    }

    static func clearAll() {
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        UNUserNotificationCenter.current().setBadgeCount(0) { _ in }
    }

    /// Выход из аккаунта.
    static func reset() {
        UserDefaults.standard.removeObject(forKey: watermarkKey)
        UserDefaults.standard.removeObject(forKey: notifiedKey)
        UserDefaults.standard.removeObject(forKey: combosKey)
        clearAll()
    }

    static func setBadge(_ n: Int) {
        UNUserNotificationCenter.current().setBadgeCount(n) { _ in }
    }

    private static func thread(_ peer: Int) -> String { "peer.\(peer)" }

    private static func avatarAttachment(_ url: URL) async -> UNNotificationAttachment? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 4
        guard let data = try? await URLSession.shared.data(for: request).0, !data.isEmpty else { return nil }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        guard (try? data.write(to: file)) != nil else { return nil }
        return try? UNNotificationAttachment(identifier: "avatar", url: file, options: nil)
    }
}
