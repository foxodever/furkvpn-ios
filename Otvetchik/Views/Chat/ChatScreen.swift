import SwiftUI

private enum ChatRow: Identifiable {
    case day(Date)
    case message(VKMessage)

    var id: String {
        switch self {
        case .day(let d): return "day-\(Int(d.timeIntervalSince1970))"
        case .message(let m): return m.key
        }
    }
}

struct ChatScreen: View {
    let peerId: Int

    @Environment(AppModel.self) private var model
    @Environment(TemplateStore.self) private var templates
    @AppStorage(Prefs.templateSendsKey) private var templateSendsImmediately = false

    @State private var draft = ""
    @State private var showTemplates = false
    @State private var sending = false
    @State private var sentCount = 0
    @State private var error: String?
    @State private var canLoadOlder = false
    @State private var newTemplate: MessageTemplate?
    @FocusState private var focused: Bool

    private var history: ChatHistory { model.histories[peerId] ?? ChatHistory() }
    private var dialog: Dialog? { model.dialogs.first { $0.peerId == peerId } }
    private var peer: PeerInfo? { model.peers[peerId] }

    /// Шаблоны к последним входящим (до трёх подряд), пока на них не ответили.
    private var suggested: [MessageTemplate] {
        let trailing = history.messages.reversed().prefix { !$0.isOutgoing }.prefix(3)
        guard !trailing.isEmpty else { return [] }
        return templates.suggestions(for: trailing.reversed().map(\.text).joined(separator: "\n"))
    }

    private var rows: [ChatRow] {
        var out: [ChatRow] = []
        var lastDay: Date?
        let cal = Calendar.current
        for m in history.messages {
            let day = cal.startOfDay(for: m.dateValue)
            if day != lastDay {
                out.append(.day(day))
                lastDay = day
            }
            out.append(.message(m))
        }
        return out
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 6) {
                    if history.hasMore && canLoadOlder {
                        ProgressView()
                            .padding(.vertical, 12)
                            .task { await loadOlder(proxy) }
                    }
                    ForEach(rows) { row in
                        switch row {
                        case .day(let date):
                            Text(Fmt.day(date))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .glassEffect(.regular, in: .capsule)
                                .padding(.vertical, 8)
                        case .message(let m):
                            MessageBubble(message: m, isRead: m.isOutgoing && m.id != 0 && m.id <= (dialog?.outRead ?? 0)) { text in
                                newTemplate = MessageTemplate(title: String(text.prefix(24)), text: text, inNotifications: false)
                            }
                            .id(m.key)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .defaultScrollAnchor(.bottom)
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
            .scrollDismissesKeyboard(.interactively)
            .overlay { placeholder }
            .onChange(of: history.messages.last?.key) { _, key in
                guard let key else { return }
                withAnimation(.smooth) { proxy.scrollTo(key, anchor: .bottom) }
            }
        }
        .safeAreaBar(edge: .bottom) {
            Composer(text: $draft, showTemplates: $showTemplates, focused: $focused,
                     templates: templates.items, suggested: suggested, sending: sending, canWrite: dialog?.canWrite ?? true,
                     onTemplate: useTemplate, onSend: { send(draft) })
        }
        .navigationTitle(model.title(for: peerId))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .principal) { header }
            ToolbarItem(placement: .topBarTrailing) { menu }
        }
        .sensoryFeedback(.success, trigger: sentCount)
        .alert("Не отправлено", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
        .sheet(item: $newTemplate) { t in
            TemplateEditor(template: t, isNew: true)
        }
        .task {
            await model.openChat(peerId)
            try? await Task.sleep(for: .milliseconds(600))
            canLoadOlder = true
        }
        .onDisappear { model.closeChat(peerId) }
    }

    @ViewBuilder
    private var placeholder: some View {
        if history.messages.isEmpty {
            if let error = history.error {
                ContentUnavailableView("Не загрузилось", systemImage: "wifi.exclamationmark", description: Text(error))
            } else if history.loaded {
                ContentUnavailableView("Пока пусто", systemImage: "bubble.left",
                                       description: Text("Напишите первым или выберите шаблон."))
            } else {
                ProgressView()
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            AvatarView(url: peer?.photo, name: model.title(for: peerId), seed: peerId, size: 30)
            VStack(alignment: .leading, spacing: 0) {
                Text(model.title(for: peerId))
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if model.isTyping(peerId) {
                    Text("печатает…")
                        .font(.caption2)
                        .foregroundStyle(Color.accentColor)
                } else if let d = dialog, !d.canWrite {
                    Text("сообщения запрещены")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .animation(.smooth, value: model.isTyping(peerId))
    }

    private var menu: some View {
        Menu {
            Button {
                Task { await model.markRead(peerId, force: true) }
            } label: {
                Label("Отметить прочитанным", systemImage: "checkmark.message")
            }
            Button {
                Task { await model.loadHistory(peerId, older: false) }
            } label: {
                Label("Обновить", systemImage: "arrow.clockwise")
            }
            if let group = model.group, let url = URL(string: "https://vk.com/gim\(group.id)?sel=\(peerId)") {
                Link(destination: url) { Label("Открыть в ВК", systemImage: "safari") }
            }
            if peerId > 0 && peerId < 2_000_000_000, let url = URL(string: "https://vk.com/id\(peerId)") {
                Link(destination: url) { Label("Профиль", systemImage: "person.crop.circle") }
            }
        } label: {
            Image(systemName: "ellipsis")
        }
    }

    private func loadOlder(_ proxy: ScrollViewProxy) async {
        let anchor = history.messages.first?.key
        await model.loadHistory(peerId, older: true)
        if let anchor { proxy.scrollTo(anchor, anchor: .top) }
    }

    private func useTemplate(_ t: MessageTemplate, sendNow: Bool) {
        let text = t.rendered(firstName: peer?.firstName, groupName: model.group?.name)
        if sendNow || templateSendsImmediately {
            send(text)
        } else {
            draft = text
            focused = true
        }
        withAnimation(.smooth) { showTemplates = false }
    }

    private func send(_ text: String) {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, !sending else { return }
        sending = true
        Task {
            do {
                try await model.send(body, to: peerId)
                if draft.trimmingCharacters(in: .whitespacesAndNewlines) == body { draft = "" }
                sentCount += 1
            } catch {
                self.error = error.localizedDescription
            }
            sending = false
        }
    }
}
