import SwiftUI

/** Settings → Routing: the user's rules over the server's ones (same storage format as Android). */
struct RoutingView: View {
    @EnvironmentObject private var model: AppModel
    @State private var adding: RouteAction?
    /** «Через VPN»: the address whose server is being chosen. */
    @State private var picking: PickedRule?
    /** The entry being edited. */
    @State private var editing: EditedRule?

    private struct PickedRule: Identifiable {
        var entry: String
        var id: String { entry }
    }

    private struct EditedRule: Identifiable {
        var action: RouteAction
        var entry: String
        var id: String { action.rawValue + "/" + entry }
    }

    var body: some View {
        Form {
            Section(footer: Text("Они важнее правил сервера")) {
                Toggle("Использовать свои правила", isOn: $model.routing.enabled)
            }
            if model.routing.enabled {
                Section(header: Text("Быстрые настройки")) {
                    Toggle(isOn: $model.routing.lanDirect) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Локальная сеть напрямую")
                            Text("Роутер, принтеры, телевизоры и другие устройства дома").font(.caption).foregroundColor(.secondary)
                        }
                    }
                    Toggle(isOn: $model.routing.ruDirect) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Сайты .ru, .рф и .su напрямую")
                            Text("Эти сайты будут видеть ваш настоящий адрес").font(.caption).foregroundColor(.secondary)
                        }
                    }
                }
                ForEach([RouteAction.direct, .proxy, .block]) { action in
                    RuleSection(action: action, onAdd: { adding = action },
                                onEdit: { editing = EditedRule(action: action, entry: $0) },
                                onPick: { picking = PickedRule(entry: $0) })
                }
            }
        }
        .navigationTitle("Маршрутизация")
        .navigationBarTitleDisplayMode(.inline)
        // The sheets are the screen's own, one of each: a modifier put on a Section goes to every row of it,
        // and several sheets on one state close one another together with the settings they are shown over.
        .sheet(item: $adding) { action in
            AddRulesSheet(action: action).environmentObject(model)
        }
        .sheet(item: $picking) { picked in
            RouteServerSheet(entry: picked.entry).environmentObject(model)
        }
        .sheet(item: $editing) { edited in
            EditRuleSheet(action: edited.action, entry: edited.entry).environmentObject(model)
        }
    }
}

extension RouteAction {
    var title: String {
        switch self {
        case .direct: return "Напрямую"
        case .proxy: return "Через VPN"
        case .block: return "Блокировать"
        }
    }

    var hint: String {
        switch self {
        case .direct: return "Без VPN"
        case .proxy: return "Даже если сервер отправил бы их напрямую"
        case .block: return "Эти сайты не будут открываться"
        }
    }
}

private struct RuleSection: View {
    @EnvironmentObject private var model: AppModel
    var action: RouteAction
    var onAdd: () -> Void
    /** A tap on an entry, or «Изменить» of its menu: it is opened for editing. */
    var onEdit: (String) -> Void
    /** «Через VPN»: the button of an address, its server is to be chosen. */
    var onPick: (String) -> Void
    @State private var showAll = false
    @State private var confirmClear = false

    /**
     * «Через VPN»: each address can go through a server of its own. The extension takes that server's config
     * from the shared files: not in a build without them.
     */
    private var picksServer: Bool { action == .proxy && Store.groupId != nil && model.subscription != nil }

    /**
     * The button of an address: the server it goes through. A long name is cut here, not by a width of the
     * button: a button of a set width is that wide for «Текущий» too.
     */
    private func serverLabel(_ entry: String) -> String {
        guard let key = model.routing.server(for: entry) else { return "Текущий" }
        guard let name = model.subscription?.selectable.first(where: { $0.key == key })?.displayName else { return "Не найден" }
        return name.count > 22 ? name.prefix(21).trimmingCharacters(in: .whitespaces) + "…" : name
    }

    var body: some View {
        let entries = model.routing.rules(action)
        let visible = showAll ? entries : Array(entries.prefix(5))
        Section(header: Text(action.title), footer: Text(action.hint)) {
            if entries.isEmpty {
                Text("Пока пусто").foregroundColor(.secondary)
            }
            ForEach(visible, id: \.self) { entry in
                // A tap opens the entry for editing (a typo is fixed without typing it again); holding it
                // shows the menu, a swipe to the left deletes it.
                HStack {
                    Button {
                        onEdit(entry)
                    } label: {
                        HStack {
                            Text(Core.routeDisplay(entry)).foregroundColor(.primary)
                            Spacer()
                            if let kind = kindLabel(entry) {
                                Text(kind).font(.caption).foregroundColor(.secondary)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if picksServer {
                        Button {
                            onPick(entry)
                        } label: {
                            Text(serverLabel(entry)).font(.caption).lineLimit(1)
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .contextMenu {
                    Button { onEdit(entry) } label: { Label("Изменить", systemImage: "pencil") }
                    if picksServer {
                        Button { onPick(entry) } label: { Label("Через какой сервер", systemImage: "server.rack") }
                    }
                    Button(role: .destructive) {
                        model.removeRoutingRule(entry, from: action)
                    } label: {
                        Label("Удалить", systemImage: "trash")
                    }
                }
            }
            .onDelete { offsets in
                offsets.map { visible[$0] }.forEach { model.removeRoutingRule($0, from: action) }
            }
            if entries.count > 5 {
                Button(showAll ? "Свернуть" : "Показать все · \(entries.count)") { showAll.toggle() }
            }
            Button { onAdd() } label: { Label("Добавить", systemImage: "plus") }
            if entries.count > 1 {
                // The dialog is the button's own, not the section's: see the sheets of the screen.
                Button("Удалить все", role: .destructive) { confirmClear = true }
                    .confirmationDialog("Очистить список «\(action.title)»?", isPresented: $confirmClear, titleVisibility: .visible) {
                        Button("Удалить все", role: .destructive) { model.clearRoutingRules(action) }
                        Button("Отмена", role: .cancel) {}
                    } message: {
                        Text("Будут удалены все записи: \(entries.count).")
                    }
            }
        }
    }

    private func kindLabel(_ entry: String) -> String? {
        if entry.hasPrefix("keyword:") { return "слово" }
        if entry.hasPrefix("full:") { return "точно" }
        if entry.hasPrefix("regexp:") { return "regexp" }
        return nil
    }
}

/** «Через VPN»: which server an address goes through — the connected one, or any of the subscription. */
private struct RouteServerSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    var entry: String

    private struct ServerGroup: Identifiable {
        var id: String
        var title: String?
        var servers: [ServerEntry]
    }

    /** The subscription's servers under its section headers. */
    private var groups: [ServerGroup] {
        var result: [ServerGroup] = []
        var current = ServerGroup(id: "top", title: nil, servers: [])
        for server in model.subscription?.servers ?? [] {
            if server.kind == .separator {
                if !current.servers.isEmpty { result.append(current) }
                current = ServerGroup(id: server.key, title: server.title, servers: [])
            } else {
                current.servers.append(server)
            }
        }
        if !current.servers.isEmpty { result.append(current) }
        return result
    }

    var body: some View {
        let chosen = model.routing.server(for: entry)
        NavigationView {
            List {
                Section(footer: Text("«\(Core.routeDisplay(entry))» пойдёт через выбранный сервер, а всё остальное — через тот, к которому вы подключены.")) {
                    Button {
                        pick(nil)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Текущий").foregroundColor(.primary)
                                Text("Тот, к которому вы подключены").font(.caption).foregroundColor(.secondary)
                            }
                            Spacer()
                            if chosen == nil { Image(systemName: "checkmark").foregroundColor(.accentColor) }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                ForEach(groups) { group in
                    Section(header: group.title.map { Text($0) }) {
                        ForEach(group.servers) { server in
                            Button {
                                pick(server.key)
                            } label: {
                                HStack {
                                    ServerTitle(server: server)
                                    Spacer()
                                    if chosen == server.key { Image(systemName: "checkmark").foregroundColor(.accentColor) }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .navigationTitle("Через какой сервер")
            .navigationBarTitleDisplayMode(.inline)
            .barItem(.cancellationAction) { Button("Отмена") { dismiss() } }
        }
        .navigationViewStyle(.stack)
        .sheetGlass()
    }

    private func pick(_ key: String?) {
        model.setRoutingServer(key, for: entry)
        dismiss()
    }
}

/** An entry opened for editing: fixed and saved in its place, or deleted. */
private struct EditRuleSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    var action: RouteAction
    var entry: String
    @State private var text: String
    @State private var invalid: [String] = []

    init(action: RouteAction, entry: String) {
        self.action = action
        self.entry = entry
        _text = State(initialValue: Core.routeEditable(entry))
    }

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("Сайт или IP-адрес"),
                        footer: Text("youtube.com, .ru, 1.2.3.4, 10.0.0.0/8. Сайт включает все поддомены. keyword:yandex — все адреса со словом yandex.")) {
                    TextField("youtube.com", text: $text)
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .keyboardType(.URL)
                }
                if !invalid.isEmpty {
                    Section {
                        Text("Не распознано: \(invalid.joined(separator: ", "))").foregroundColor(.red)
                    }
                }
                Section {
                    Button("Удалить запись", role: .destructive) {
                        model.removeRoutingRule(entry, from: action)
                        dismiss()
                    }
                }
            }
            .navigationTitle("Изменить запись")
            .navigationBarTitleDisplayMode(.inline)
            .barItem(.cancellationAction) { Button("Отмена") { dismiss() } }
            .barItem(.confirmationAction) {
                Button("Сохранить") { save() }.disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .navigationViewStyle(.stack)
        .sheetGlass()
    }

    private func save() {
        let (valid, rejected) = Core.parseRouteList(text)
        if !rejected.isEmpty {
            invalid = rejected
        } else if !valid.isEmpty {
            model.replaceRoutingRule(entry, with: valid, in: action)
            dismiss()
        }
    }
}

private struct AddRulesSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    var action: RouteAction
    @State private var text = ""
    @State private var invalid: [String] = []

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("Сайты или IP-адреса"),
                        footer: Text("По одному в строке или через запятую: youtube.com, .ru, 1.2.3.4, 10.0.0.0/8. Сайт включает все поддомены. keyword:yandex — все адреса со словом yandex.")) {
                    TextEditor(text: $text)
                        .frame(minHeight: 140)
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .keyboardType(.URL)
                    HStack {
                        prefixButton("+ слово", "keyword:")
                        prefixButton("+ точно", "full:")
                        prefixButton("+ regexp", "regexp:")
                    }
                }
                if !invalid.isEmpty {
                    Section {
                        Text("Не распознано: \(invalid.joined(separator: ", "))").foregroundColor(.red)
                    }
                }
            }
            .navigationTitle("Добавить в «\(action.title)»")
            .navigationBarTitleDisplayMode(.inline)
            .barItem(.cancellationAction) { Button("Отмена") { dismiss() } }
            .barItem(.confirmationAction) {
                Button("Добавить") { add() }.disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .sheetGlass()
    }

    private func prefixButton(_ title: String, _ prefix: String) -> some View {
        Button(title) {
            if let last = text.last, !"\n ,;\t".contains(last) { text += "\n" }
            text += prefix
        }
        .buttonStyle(.bordered)
        .font(.caption)
    }

    private func add() {
        let (valid, rejected) = Core.parseRouteList(text)
        if !valid.isEmpty { model.addRoutingRules(valid, to: action) }
        if rejected.isEmpty {
            dismiss()
        } else {
            invalid = rejected
            text = rejected.joined(separator: "\n")
        }
    }
}
