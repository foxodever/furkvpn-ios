import SwiftUI

@MainActor @Observable
final class TemplateStore {
    static let shared = TemplateStore()
    static let notificationLimit = 4
    private static let key = "templates.v1"

    private(set) var items: [MessageTemplate]

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode([MessageTemplate].self, from: data) {
            items = saved
        } else {
            items = MessageTemplate.defaults
        }
    }

    var inNotifications: [MessageTemplate] {
        Array(items.filter(\.inNotifications).prefix(Self.notificationLimit))
    }

    func canAddToNotifications(_ t: MessageTemplate) -> Bool {
        t.inNotifications || items.filter(\.inNotifications).count < Self.notificationLimit
    }

    func template(id: UUID) -> MessageTemplate? { items.first { $0.id == id } }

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

    func toggleNotifications(_ t: MessageTemplate) {
        guard var copy = template(id: t.id) else { return }
        if !copy.inNotifications && !canAddToNotifications(copy) { return }
        copy.inNotifications.toggle()
        upsert(copy)
    }

    private func save() {
        if let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
        Notifier.registerCategories(inNotifications)
    }
}
