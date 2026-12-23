import SwiftUI

struct TemplatesScreen: View {
    @Environment(TemplateStore.self) private var store
    @Environment(AppModel.self) private var model
    @State private var editing: MessageTemplate?
    @State private var creating: MessageTemplate?
    @State private var restored: Int?
    @State private var query = ""
    @State private var learning = false
    @State private var learnProgress: String?
    @State private var learnMessage: (title: String, text: String)?

    private var searching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    private var found: [MessageTemplate] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return store.items.filter {
            $0.title.lowercased().contains(q) || $0.text.lowercased().contains(q)
                || $0.keywords.contains { $0.contains(q) }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if model.aiConnected && !searching {
                    aiSection
                }
                if searching {
                    Section {
                        ForEach(found) { row($0) }
                    }
                } else {
                    ForEach(store.categories, id: \.self) { category in
                        Section {
                            ForEach(store.items(in: category)) { row($0) }
                                .onDelete { store.delete(in: category, at: $0) }
                                .onMove { store.move(in: category, from: $0, to: $1) }
                        } header: {
                            Text(category)
                        }
                    }
                    Section {
                    } footer: {
                        Text("В тексте можно писать {имя} — подставится имя собеседника, и {группа} — название сообщества. По ключевым словам шаблона приложение подсказывает его в чате и в уведомлении (💡). Шаблоны с колокольчиком (до \(TemplateStore.notificationLimit)) всегда есть кнопками в уведомлениях: удерживайте уведомление, чтобы ответить, не открывая приложение.")
                    }
                }
            }
            .searchable(text: $query, prompt: "Поиск по шаблонам")
            .refreshable { await store.sync(force: true) }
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
                } else if searching && found.isEmpty {
                    ContentUnavailableView.search(text: query)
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
                        if model.aiConnected {
                            Button {
                                Task { await store.sync(force: true) }
                            } label: {
                                Label("Обновить с сервера", systemImage: "arrow.triangle.2.circlepath")
                            }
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
            .alert(learnMessage?.title ?? "",
                   isPresented: Binding(get: { learnMessage != nil }, set: { if !$0 { learnMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(learnMessage?.text ?? "")
            }
            .sheet(item: $creating) { t in
                TemplateEditor(template: t, isNew: true)
            }
            .task { await store.sync() }
            .task { await resumeLearning() }
        }
    }

    private func row(_ t: MessageTemplate) -> some View {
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

    private var aiSection: some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: "sparkles")
                    .font(.title2)
                    .foregroundStyle(.purple)
                    .frame(width: 36)
                VStack(alignment: .leading, spacing: 3) {
                    Text(store.serverVersion > 0 ? "Набор ИИ · версия \(store.serverVersion)" : "Набор ИИ ещё не загружен")
                        .font(.subheadline.weight(.semibold))
                    if let info = store.serverInfo {
                        Text(info)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let e = store.syncError {
                        Text(e)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                Spacer(minLength: 0)
                if store.syncing {
                    ProgressView()
                }
            }
            if learning {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(learnProgress ?? "Обучение идёт…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else {
                Button {
                    Task { await learn() }
                } label: {
                    Label("Обучить ИИ на переписке", systemImage: "brain")
                }
            }
        } footer: {
            Text("ИИ читает ответы из «Агент черновики» и диалоги сообщества и обновляет шаблоны. Ваши правки в тексте шаблона сохраняются. Сервер делает это сам раз в сутки; откатить — /undo в боте.")
        }
    }

    private var restoredTitle: String {
        restored == 0 ? "Все шаблоны уже на месте" : "Добавлено шаблонов: \(restored ?? 0)"
    }

    private func blank() -> MessageTemplate {
        MessageTemplate(title: "", text: "", inNotifications: false)
    }

    /// Если обучение уже идёт (запустили из бота или раньше), показать его ход.
    private func resumeLearning() async {
        guard model.aiConnected, !learning, let server = AIServer.current,
              let s = try? await server.learnStatus(), s.running else { return }
        await follow(server)
    }

    private func learn() async {
        guard let server = AIServer.current, !learning else { return }
        do {
            _ = try await server.startLearn()
        } catch {
            learnMessage = ("Не запустилось", error.localizedDescription)
            return
        }
        await follow(server)
    }

    private func follow(_ server: AIServer) async {
        learning = true
        defer { learning = false; learnProgress = nil }
        var failures = 0
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(3))
            do {
                let s = try await server.learnStatus()
                failures = 0
                learnProgress = s.progress
                guard !s.running else { continue }
                // Удачный прогон обнуляет error на сервере, так что error — про последний запуск.
                if let e = s.error {
                    learnMessage = ("Обучение не удалось", e)
                } else if let r = s.result {
                    await store.sync(force: true)
                    learnMessage = ("Шаблоны обновлены", Self.describe(r))
                } else {
                    await store.sync(force: true)
                }
                return
            } catch {
                failures += 1
                if failures >= 5 {
                    learnMessage = ("Нет связи с сервером", error.localizedDescription)
                    return
                }
            }
        }
    }

    private static func describe(_ r: LearnStatus.Result) -> String {
        var lines = ["Всего шаблонов: \(r.total)."]
        if !r.added.isEmpty { lines.append("Новые: " + r.added.prefix(8).joined(separator: ", ") + (r.added.count > 8 ? "…" : "")) }
        if !r.changed.isEmpty { lines.append("Обновлены: \(r.changed.count)") }
        if !r.removed.isEmpty { lines.append("Убраны: " + r.removed.prefix(6).joined(separator: ", ") + (r.removed.count > 6 ? "…" : "")) }
        if let p = r.provider { lines.append("ИИ: \(p) \(r.model ?? "")") }
        return lines.joined(separator: "\n")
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
            if template.editedLocally {
                Image(systemName: "pencil")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Изменён вами — ИИ не перезапишет текст")
            }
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
                    HStack {
                        TextField("Мои", text: $template.category)
                        Menu {
                            ForEach(store.categories.filter { $0 != "Мои" && $0 != "Общее" }, id: \.self) { c in
                                Button(c) { template.category = c }
                            }
                        } label: {
                            Image(systemName: "chevron.up.chevron.down")
                        }
                        .disabled(store.categories.isEmpty)
                    }
                } header: {
                    Text("Раздел")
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
                    } footer: {
                        if template.packKey != nil {
                            Text("Шаблон из общего набора. Если поменять текст, ИИ больше не будет его переписывать.")
                        }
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
                        template.category = template.category.trimmingCharacters(in: .whitespaces)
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
