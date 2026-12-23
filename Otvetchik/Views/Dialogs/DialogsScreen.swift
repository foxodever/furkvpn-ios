import SwiftUI

enum DialogFilter: String, CaseIterable, Identifiable {
    case all = "Все"
    case awaiting = "Ждут ответа"
    case unread = "Непрочитанные"

    var id: String { rawValue }

    func matches(_ d: Dialog) -> Bool {
        switch self {
        case .all: return true
        case .awaiting: return d.awaitingReply
        case .unread: return d.unread > 0
        }
    }
}

struct DialogsScreen: View {
    @Environment(AppModel.self) private var model
    @State private var filter: DialogFilter = .all

    private var visible: [Dialog] { model.dialogs.filter(filter.matches) }

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $model.dialogsPath) {
            List {
                ForEach(visible) { dialog in
                    NavigationLink(value: ChatRoute(peerId: dialog.peerId)) {
                        DialogRow(dialog: dialog)
                    }
                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
                        if dialog.unread > 0 {
                            Button {
                                Task { await model.markRead(dialog.peerId, force: true) }
                            } label: {
                                Label("Прочитано", systemImage: "checkmark.message.fill")
                            }
                            .tint(.blue)
                        }
                    }
                }
                if model.hasMoreDialogs {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                    .listRowSeparator(.hidden)
                    .task { await model.loadMoreDialogs() }
                }
            }
            .listStyle(.plain)
            .overlay { emptyState }
            .refreshable { await model.reloadDialogs() }
            .navigationTitle(model.group?.name ?? "Диалоги")
            .toolbarTitleDisplayMode(.inlineLarge)
            .safeAreaBar(edge: .top) {
                Picker("Фильтр", selection: $filter) {
                    ForEach(DialogFilter.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.bottom, 8)
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            Task { await model.reloadDialogs() }
                        } label: {
                            Label("Обновить", systemImage: "arrow.clockwise")
                        }
                        if let group = model.group {
                            Link(destination: group.inboxLink) {
                                Label("Сообщения в ВК", systemImage: "safari")
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                }
            }
            .navigationDestination(for: ChatRoute.self) { route in
                ChatScreen(peerId: route.peerId)
            }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if visible.isEmpty {
            if !model.dialogsLoaded {
                if let error = model.dialogsError {
                    ContentUnavailableView {
                        Label("Не загрузилось", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(error)
                    } actions: {
                        Button("Повторить") { Task { await model.reloadDialogs() } }
                            .buttonStyle(.glassProminent)
                    }
                } else {
                    ProgressView()
                }
            } else {
                switch filter {
                case .all:
                    ContentUnavailableView("Сообщений пока нет", systemImage: "tray",
                                           description: Text("Когда кто-то напишет сообществу, диалог появится здесь."))
                case .awaiting:
                    ContentUnavailableView("Всем ответили", systemImage: "checkmark.seal",
                                           description: Text("Нет диалогов, где последним писал клиент."))
                case .unread:
                    ContentUnavailableView("Всё прочитано", systemImage: "checkmark.circle",
                                           description: Text("Непрочитанных диалогов нет."))
                }
            }
        }
    }
}

struct DialogRow: View {
    @Environment(AppModel.self) private var model
    let dialog: Dialog

    var body: some View {
        let peer = model.peers[dialog.peerId]
        HStack(spacing: 12) {
            AvatarView(url: peer?.photo, name: model.title(for: dialog.peerId), seed: dialog.peerId, size: 52)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(model.title(for: dialog.peerId))
                        .font(.headline)
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    if let m = dialog.lastMessage {
                        Text(Fmt.dialogTime(m.date))
                            .font(.caption)
                            .foregroundStyle(dialog.unread > 0 ? Color.accentColor : Color.secondary)
                    }
                }
                HStack(alignment: .top, spacing: 8) {
                    preview
                        .font(.subheadline)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if dialog.unread > 0 {
                        Text("\(dialog.unread)")
                            .font(.caption.weight(.bold))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .frame(minWidth: 22)
                            .background(Color.accentColor, in: .capsule)
                    } else if dialog.awaitingReply {
                        Image(systemName: "arrowshape.turn.up.left.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .accessibilityLabel("Ждёт ответа")
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var preview: some View {
        if model.isTyping(dialog.peerId) {
            Text("печатает…").foregroundStyle(Color.accentColor)
        } else if let m = dialog.lastMessage {
            if m.isOutgoing {
                Text("\(Text("Вы: ").foregroundStyle(.primary))\(Text(m.previewText).foregroundStyle(.secondary))")
            } else {
                Text(m.previewText).foregroundStyle(.secondary)
            }
        } else {
            Text("Нет сообщений").foregroundStyle(.tertiary)
        }
    }
}

struct SearchScreen: View {
    @Environment(AppModel.self) private var model
    let query: String

    private var results: [Dialog] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        return model.dialogs.filter {
            model.title(for: $0.peerId).localizedCaseInsensitiveContains(q)
                || ($0.lastMessage?.text.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $model.searchPath) {
            List(results) { dialog in
                NavigationLink(value: ChatRoute(peerId: dialog.peerId)) {
                    DialogRow(dialog: dialog)
                }
            }
            .listStyle(.plain)
            .overlay {
                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    ContentUnavailableView("Поиск по диалогам", systemImage: "magnifyingglass",
                                           description: Text("Имя собеседника или текст последнего сообщения."))
                } else if results.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
            }
            .navigationTitle("Поиск")
            .navigationDestination(for: ChatRoute.self) { route in
                ChatScreen(peerId: route.peerId)
            }
        }
    }
}
