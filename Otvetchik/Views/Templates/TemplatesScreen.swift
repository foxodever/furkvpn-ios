import SwiftUI

struct TemplatesScreen: View {
    @Environment(TemplateStore.self) private var store
    @State private var editing: MessageTemplate?
    @State private var creating: MessageTemplate?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(store.items) { t in
                        Button {
                            editing = t
                        } label: {
                            TemplateRow(template: t)
                        }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .leading) {
                            Button {
                                store.toggleNotifications(t)
                            } label: {
                                Label(t.inNotifications ? "Убрать из уведомлений" : "В уведомления",
                                      systemImage: t.inNotifications ? "bell.slash" : "bell")
                            }
                            .tint(t.inNotifications ? .gray : .orange)
                        }
                    }
                    .onDelete { store.delete(at: $0) }
                    .onMove { store.move(from: $0, to: $1) }
                } footer: {
                    Text("В тексте можно писать {имя} — подставится имя собеседника, и {группа} — название сообщества. Шаблоны с колокольчиком (до \(TemplateStore.notificationLimit)) появляются кнопками в уведомлениях: удерживайте уведомление, чтобы ответить, не открывая приложение.")
                }
            }
            .overlay {
                if store.items.isEmpty {
                    ContentUnavailableView {
                        Label("Шаблонов нет", systemImage: "text.bubble")
                    } description: {
                        Text("Добавьте готовые ответы, чтобы отправлять их одним нажатием.")
                    } actions: {
                        Button("Добавить шаблон") { creating = blank() }
                            .buttonStyle(.glassProminent)
                    }
                }
            }
            .navigationTitle("Шаблоны")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    EditButton()
                }
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        creating = blank()
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Новый шаблон")
                }
            }
            .sheet(item: $editing) { t in
                TemplateEditor(template: t, isNew: false)
            }
            .sheet(item: $creating) { t in
                TemplateEditor(template: t, isNew: true)
            }
        }
    }

    private func blank() -> MessageTemplate {
        MessageTemplate(title: "", text: "", inNotifications: false)
    }
}

private struct TemplateRow: View {
    let template: MessageTemplate

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(template.title.isEmpty ? "Без названия" : template.title)
                    .font(.headline)
                Text(template.text)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
            Spacer(minLength: 8)
            if template.inNotifications {
                Image(systemName: "bell.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .accessibilityLabel("В уведомлениях")
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}

struct TemplateEditor: View {
    @Environment(TemplateStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var template: MessageTemplate
    @State private var confirmDelete = false
    let isNew: Bool

    init(template: MessageTemplate, isNew: Bool) {
        _template = State(initialValue: template)
        self.isNew = isNew
    }

    private var valid: Bool {
        !template.title.trimmingCharacters(in: .whitespaces).isEmpty
            && !template.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Название") {
                    TextField("Например, «Приветствие»", text: $template.title)
                }
                Section {
                    TextField("Текст ответа", text: $template.text, axis: .vertical)
                        .lineLimit(4...12)
                    HStack {
                        insertButton("{имя}")
                        insertButton("{группа}")
                    }
                } header: {
                    Text("Текст")
                }
                Section {
                    Toggle("Кнопка в уведомлениях", isOn: $template.inNotifications)
                        .disabled(!template.inNotifications && !store.canAddToNotifications(template))
                } footer: {
                    if !template.inNotifications && !store.canAddToNotifications(template) {
                        Text("В уведомлениях уже \(TemplateStore.notificationLimit) шаблона — уберите один из них.")
                    }
                }
                if !template.text.isEmpty {
                    Section("Так увидит собеседник") {
                        Text(template.rendered(firstName: "Анна", groupName: AppModel.shared.group?.name))
                            .foregroundStyle(.secondary)
                    }
                }
                if !isNew {
                    Section {
                        Button("Удалить шаблон", role: .destructive) { confirmDelete = true }
                    }
                }
            }
            .navigationTitle(isNew ? "Новый шаблон" : "Шаблон")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") {
                        template.title = template.title.trimmingCharacters(in: .whitespaces)
                        store.upsert(template)
                        dismiss()
                    }
                    .disabled(!valid)
                }
            }
            .confirmationDialog("Удалить шаблон?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Удалить", role: .destructive) {
                    store.delete(template)
                    dismiss()
                }
            }
        }
        .presentationDetents([.large])
    }

    private func insertButton(_ token: String) -> some View {
        Button(token) {
            template.text += template.text.isEmpty || template.text.hasSuffix(" ") ? token : " " + token
        }
        .buttonStyle(.glass)
        .font(.footnote.monospaced())
    }
}
