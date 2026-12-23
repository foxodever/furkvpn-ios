import SwiftUI

struct TemplatesScreen: View {
    @Environment(TemplateStore.self) private var store
    @State private var editing: MessageTemplate?
    @State private var creating: MessageTemplate?
    @State private var restored: Int?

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
                    Text("В тексте можно писать {имя} — подставится имя собеседника, и {группа} — название сообщества. По ключевым словам шаблона приложение подсказывает его в чате и в уведомлении (💡). Шаблоны с колокольчиком (до \(TemplateStore.notificationLimit)) всегда есть кнопками в уведомлениях: удерживайте уведомление, чтобы ответить, не открывая приложение.")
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
                    Menu {
                        Button {
                            creating = blank()
                        } label: {
                            Label("Новый шаблон", systemImage: "square.and.pencil")
                        }
                        if TemplateStore.hasPack {
                            Button {
                                restored = store.restorePack()
                            } label: {
                                Label("Вернуть шаблоны FurkVPN", systemImage: "arrow.counterclockwise")
                            }
                        }
                    } label: {
                        Image(systemName: "plus")
                    } primaryAction: {
                        creating = blank()
                    }
                    .accessibilityLabel("Новый шаблон")
                }
            }
            .sheet(item: $editing) { t in
                TemplateEditor(template: t, isNew: false)
            }
            .alert(restoredTitle,
                   isPresented: Binding(get: { restored != nil }, set: { if !$0 { restored = nil } })) {
                Button("OK", role: .cancel) {}
            }
            .sheet(item: $creating) { t in
                TemplateEditor(template: t, isNew: true)
            }
        }
    }

    private var restoredTitle: String {
        restored == 0 ? "Все шаблоны уже на месте" : "Добавлено шаблонов: \(restored ?? 0)"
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
            if !template.keywords.isEmpty {
                Image(systemName: "lightbulb.max")
                    .font(.footnote)
                    .foregroundStyle(.yellow)
                    .accessibilityLabel("Подсказывается по ключевым словам")
            }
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
    @State private var keywords: String
    @State private var sample = ""
    let isNew: Bool

    init(template: MessageTemplate, isNew: Bool) {
        _template = State(initialValue: template)
        _keywords = State(initialValue: template.keywords.joined(separator: ", "))
        self.isNew = isNew
    }

    private var parsedKeywords: [String] {
        keywords.split(whereSeparator: { $0 == "," || $0 == "\n" || $0 == ";" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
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
                    TextField("оплат, не работ, ~привет", text: $keywords, axis: .vertical)
                        .lineLimit(1...5)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Проверить: сообщение клиента", text: $sample, axis: .vertical)
                        .lineLimit(1...3)
                    if !sample.trimmingCharacters(in: .whitespaces).isEmpty {
                        let score = Suggester.score(parsedKeywords, tokens: Suggester.tokens(sample))
                        Label(score >= 1 ? "Подскажется" : score > 0 ? "Подскажется, если нет лучших" : "Не подскажется",
                              systemImage: score > 0 ? "lightbulb.max.fill" : "lightbulb.slash")
                            .foregroundStyle(score >= 1 ? Color.green : score > 0 ? Color.orange : Color.secondary)
                    }
                } header: {
                    Text("Ключевые слова")
                } footer: {
                    Text("Через запятую. Слово ищется по началу: «оплат» — оплата, оплатил. Несколько слов — подряд: «не работ». «~» в начале — слабый признак.")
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
                        template.keywords = parsedKeywords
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
