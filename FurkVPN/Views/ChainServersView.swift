import SwiftUI

/**
 * Settings → «Проксировать сервера» (Shared/Chain.swift): the switch and, under the subscription's section
 * headers, the servers that go through a bypass when they don't answer by themselves. Which ones can, and
 * which are on by themselves, the core says (the same rules as in the Android app); the user's own choices
 * are kept on top of that.
 */
struct ChainServersView: View {
    @EnvironmentObject private var model: AppModel

    private struct ServerGroup: Identifiable {
        var id: String
        var title: String?
        var servers: [ServerEntry]
    }

    /** The servers that can go through a bypass under their headers, in the order the core lists them. */
    private func groups(_ lists: ChainLists) -> [ServerGroup] {
        var byKey: [String: ServerEntry] = [:]
        for entry in model.subscription?.servers ?? [] { byKey[entry.key] = entry }
        var result: [ServerGroup] = []
        var current = ServerGroup(id: "top", title: nil, servers: [])
        for key in lists.candidates {
            guard let entry = byKey[key] else { continue }
            if entry.kind == .separator {
                if !current.servers.isEmpty { result.append(current) }
                current = ServerGroup(id: entry.key, title: entry.title, servers: [])
            } else {
                current.servers.append(entry)
            }
        }
        if !current.servers.isEmpty { result.append(current) }
        return result
    }

    private static let about = "Экспериментально. Если домашний сервер не отвечает в вашей сети (белые списки, блокировка), а обходы работают, приложение подключится к нему через обход. Сайты при этом видят адрес домашнего сервера, а скорость ниже обычной."

    var body: some View {
        let lists = model.chainLists
        let available = !lists.vias.isEmpty
        let on = available && Chain.on(model.chain, lists)
        let enabled = Chain.enabled(model.chain, lists)
        Form {
            Section(footer: Text(footer(available: available, on: on))) {
                Toggle("Подключаться через обходы", isOn: Binding(get: { on }, set: { model.chain.chosen = $0 }))
                    .disabled(!available)
            }
            if on {
                ForEach(groups(lists)) { group in
                    Section(header: group.title.map { Text($0) }) {
                        ForEach(group.servers) { server in
                            Button {
                                toggle(server.key, lists)
                            } label: {
                                HStack {
                                    ServerTitle(server: server)
                                    Spacer()
                                    if enabled.contains(server.key) {
                                        Image(systemName: "checkmark").foregroundColor(.accentColor)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            // Something of the user's own to undo: the switch or a server.
            if model.chain.touched {
                Section {
                    Button("Сбросить") { model.chain = ChainSettings() }
                }
            }
        }
        .navigationTitle("Проксировать сервера")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func footer(available: Bool, on: Bool) -> String {
        guard available else { return Self.about + "\n\nВ вашей подписке нет серверов-обходов." }
        guard on else { return Self.about }
        let which = model.config.whitelist.chainServers == nil ? "Сами включены основные серверы стран." : "Набор по умолчанию задаёт FurkVPN."
        return Self.about + "\n\nНиже — для каких серверов. " + which
    }

    /** A server on by itself is turned off by the user's own "off", any other one on by their "on". */
    private func toggle(_ key: String, _ lists: ChainLists) {
        var settings = model.chain
        let wasOn = Chain.enabled(settings, lists).contains(key)
        let byItself = lists.defaults.contains(key)
        settings.on.removeAll { $0 == key }
        settings.off.removeAll { $0 == key }
        if wasOn, byItself { settings.off.append(key) }
        if !wasOn, !byItself { settings.on.append(key) }
        model.chain = settings
    }
}
