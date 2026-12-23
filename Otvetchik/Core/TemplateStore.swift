import SwiftUI

@MainActor @Observable
final class TemplateStore {
    static let shared = TemplateStore()
    static let notificationLimit = 4
    private static let key = "templates.v1"
    private static let packVersionKey = "templates.packVersion"
    private static let serverVersionKey = "templates.serverVersion"
    private static let serverInfoKey = "templates.serverInfo"

    private(set) var items: [MessageTemplate]

    // Шаблоны с сервера ИИ
    private(set) var serverVersion: Int = UserDefaults.standard.integer(forKey: TemplateStore.serverVersionKey)
    private(set) var serverInfo: String? = UserDefaults.standard.string(forKey: TemplateStore.serverInfoKey)
    private(set) var syncing = false
    private(set) var syncError: String?
    @ObservationIgnored private var lastSync = Date.distantPast

    private init() {
        let pack = Self.loadPack()
        var saved = UserDefaults.standard.data(forKey: Self.key)
            .flatMap { try? JSONDecoder().decode([MessageTemplate].self, from: $0) }
        if let s = saved, let pack, s.contains(where: { $0.packKey == nil }) {
            saved = PackMerge.adoptKeys(s, bundled: pack.messageTemplates)
        }
        let seenVersion = UserDefaults.standard.integer(forKey: Self.packVersionKey)

        guard let pack, pack.version > seenVersion else {
            items = saved ?? pack?.messageTemplates ?? MessageTemplate.defaults
            return
        }
        if let saved, !Self.isUntouchedDefaults(saved) {
            items = saved
            Self.merge(pack.messageTemplates, into: &items)
        } else {
            items = pack.messageTemplates
        }
        Self.trimNotifications(&items)
        UserDefaults.standard.set(pack.version, forKey: Self.packVersionKey)
        persist()
    }

    var inNotifications: [MessageTemplate] {
        Array(items.filter(\.inNotifications).prefix(Self.notificationLimit))
    }

    func canAddToNotifications(_ t: MessageTemplate) -> Bool {
        t.inNotifications || items.filter(\.inNotifications).count < Self.notificationLimit
    }

    func template(id: UUID) -> MessageTemplate? { items.first { $0.id == id } }
    func template(packKey: String) -> MessageTemplate? { items.first { $0.packKey == packKey } }

    /// Разделы в порядке первого появления; без раздела — «Мои».
    var categories: [String] {
        var seen: [String] = []
        for t in items where !seen.contains(t.categoryTitle) { seen.append(t.categoryTitle) }
        return seen
    }

    // MARK: - Сервер ИИ

    /// Забрать набор с сервера (не чаще раза в 10 минут, если не force) и слить с шаблонами iPhone.
    func sync(force: Bool = false) async {
        guard let server = AIServer.current, !syncing else { return }
        if !force && Date().timeIntervalSince(lastSync) < 600 { return }
        syncing = true
        defer { syncing = false }
        do {
            let pack = try await server.templates()
            lastSync = Date()
            syncError = nil
            guard force || pack.version != serverVersion else { return }
            items = PackMerge.merge(items, with: pack.messageTemplates, notifyLimit: Self.notificationLimit)
            serverVersion = pack.version
            serverInfo = pack.source
            UserDefaults.standard.set(pack.version, forKey: Self.serverVersionKey)
            UserDefaults.standard.set(pack.source, forKey: Self.serverInfoKey)
            save()
        } catch is CancellationError {
        } catch {
            syncError = error.localizedDescription
        }
    }

    func resetServerInfo() {
        serverVersion = 0
        serverInfo = nil
        UserDefaults.standard.removeObject(forKey: Self.serverVersionKey)
        UserDefaults.standard.removeObject(forKey: Self.serverInfoKey)
    }

    /// Подходящие к тексту клиента шаблоны (до трёх).
    func suggestions(for text: String, limit: Int = 3) -> [MessageTemplate] {
        Suggester.suggest(for: text, in: items, keywords: \.keywords, limit: limit)
    }

    /// Шаблоны для кнопок уведомления: сначала подсказанные, затем закреплённые.
    func notificationActions(for text: String) -> [MessageTemplate] {
        var out = suggestions(for: text)
        for t in inNotifications where !out.contains(where: { $0.id == t.id }) {
            out.append(t)
        }
        return Array(out.prefix(Self.notificationLimit))
    }

    func upsert(_ t: MessageTemplate) {
        if let i = items.firstIndex(where: { $0.id == t.id }) {
            items[i] = t
        } else {
            items.append(t)
        }
        save()
    }

    func delete(at offsets: IndexSet) {
        items.remove(atOffsets: offsets)
        save()
    }

    func delete(_ t: MessageTemplate) {
        items.removeAll { $0.id == t.id }
        save()
    }

    func move(from source: IndexSet, to destination: Int) {
        items.move(fromOffsets: source, toOffset: destination)
        save()
    }

    /// Шаблоны раздела в общем порядке.
    func items(in category: String) -> [MessageTemplate] {
        items.filter { $0.categoryTitle == category }
    }

    /// Перестановка внутри раздела (индексы — внутри раздела).
    func move(in category: String, from source: IndexSet, to destination: Int) {
        let slots = items.indices.filter { items[$0].categoryTitle == category }
        var section = slots.map { items[$0] }
        section.move(fromOffsets: source, toOffset: destination)
        for (i, slot) in slots.enumerated() { items[slot] = section[i] }
        save()
    }

    func delete(in category: String, at offsets: IndexSet) {
        let section = items(in: category)
        let ids = Set(offsets.filter { $0 < section.count }.map { section[$0].id })
        items.removeAll { ids.contains($0.id) }
        save()
    }

    func toggleNotifications(_ t: MessageTemplate) {
        guard var copy = template(id: t.id) else { return }
        if !copy.inNotifications && !canAddToNotifications(copy) { return }
        copy.inNotifications.toggle()
        upsert(copy)
    }

    /// Вернуть недостающие шаблоны FurkVPN (по названию). Возвращает, сколько добавлено.
    @discardableResult
    func restorePack() -> Int {
        guard let pack = Self.loadPack() else { return 0 }
        let before = items.count
        Self.merge(pack.messageTemplates, into: &items)
        Self.trimNotifications(&items)
        save()
        return items.count - before
    }

    static var hasPack: Bool { loadPack() != nil }

    private func save() {
        persist()
        Notifier.registerCategories()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }

    // MARK: - Набор шаблонов из приложения

    private static func loadPack() -> TemplatePack? {
        guard let url = Bundle.main.url(forResource: "templates-furkvpn", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(TemplatePack.self, from: data)
    }

    /// Пользователь ничего не менял в четырёх шаблонах версии 1.0.
    private static func isUntouchedDefaults(_ saved: [MessageTemplate]) -> Bool {
        saved.map { [$0.title, $0.text] } == MessageTemplate.defaults.map { [$0.title, $0.text] }
    }

    /// Добавить из набора то, чего нет по названию; у одноимённых без ключевых слов — взять слова из набора.
    private static func merge(_ pack: [MessageTemplate], into items: inout [MessageTemplate]) {
        func norm(_ s: String) -> String { s.lowercased().trimmingCharacters(in: .whitespaces) }
        for var t in pack {
            if let i = items.firstIndex(where: { norm($0.title) == norm(t.title) }) {
                if items[i].keywords.isEmpty { items[i].keywords = t.keywords }
            } else {
                t.inNotifications = false
                items.append(t)
            }
        }
    }

    private static func trimNotifications(_ items: inout [MessageTemplate]) {
        var left = notificationLimit
        for i in items.indices where items[i].inNotifications {
            if left > 0 { left -= 1 } else { items[i].inNotifications = false }
        }
    }
}
