import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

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
    @State private var files: [OutgoingFile] = []
    @State private var showPhotoPicker = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showFileImporter = false
    @State private var showStickers = false
    @State private var loadingFiles = false
    @FocusState private var focused: Bool

    private var history: ChatHistory { model.histories[peerId] ?? ChatHistory() }
    private var dialog: Dialog? { model.dialogs.first { $0.peerId == peerId } }
    private var peer: PeerInfo? { model.peers[peerId] }

    /// Последние входящие (до трёх подряд), пока на них не ответили.
    private var trailingIncoming: [VKMessage] {
        Array(history.messages.reversed().prefix { !$0.isOutgoing }.prefix(3).reversed())
    }

    private func render(_ t: MessageTemplate) -> String {
        t.rendered(firstName: peer?.firstName, groupName: model.group?.name)
    }

    /// Черновик ИИ, шаблоны, которые выбрал ИИ, и подсказки по ключевым словам.
    private var suggestions: [CarouselItem] {
        let trailing = trailingIncoming
        guard let last = trailing.last else { return [] }
        var out: [CarouselItem] = []
        var used = Set<UUID>()
        if let ai = model.aiSuggestions[peerId], ai.lastId == nil || ai.lastId == last.id {
            let draft = ai.draft.trimmingCharacters(in: .whitespacesAndNewlines)
            if !draft.isEmpty {
                let text = MessageTemplate(title: "", text: draft, inNotifications: false)
                    .rendered(firstName: peer?.firstName ?? ai.firstName, groupName: model.group?.name)
                out.append(CarouselItem(id: "draft-\(last.id)", kind: .draft,
                                        title: ai.confident == false ? "Черновик ИИ · проверьте" : "Черновик ИИ",
                                        text: text, category: ""))
            }
            for key in ai.templates {
                guard let t = templates.template(packKey: key), used.insert(t.id).inserted else { continue }
                out.append(.template(t, kind: .ai, text: render(t)))
            }
        }
        for t in templates.suggestions(for: trailing.map(\.text).joined(separator: "\n")) where used.insert(t.id).inserted {
            out.append(.template(t, kind: .hint, text: render(t)))
        }
        return out
    }

    /// Все шаблоны для большой карусели: подходящие первыми.
    private func allItems(after suggestions: [CarouselItem]) -> [CarouselItem] {
        let shown = Set(suggestions.map(\.id))
        return suggestions + templates.items.filter { !shown.contains($0.id.uuidString) }
            .map { CarouselItem.template($0, kind: .plain, text: render($0)) }
    }

    /// Стикеры, которые встречались в этом диалоге.
    private var seenStickers: [Int] {
        var seen = Set<Int>()
        return history.messages.reversed()
            .flatMap(\.attachments)
            .compactMap { $0.sticker?.stickerId }
            .filter { seen.insert($0).inserted }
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
            let suggestions = self.suggestions
            Composer(text: $draft, showTemplates: $showTemplates, files: $files, focused: $focused,
                     suggestions: suggestions, allItems: allItems(after: suggestions),
                     categories: templates.categories,
                     aiLoading: model.aiLoading.contains(peerId),
                     sending: sending || loadingFiles, canWrite: dialog?.canWrite ?? true,
                     onInsert: { use($0, sendNow: false) }, onSendItem: { use($0, sendNow: true) },
                     onAttach: attach, onSend: { send(draft) })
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
        .sheet(isPresented: $showStickers) {
            StickerPicker(seen: seenStickers) { id in sendSticker(id) }
                .presentationDetents([.medium, .large])
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoItems, maxSelectionCount: max(1, 10 - files.count),
                      matching: .any(of: [.images, .videos]), preferredItemEncoding: .compatible)
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            photoItems = []
            loadPicked(items)
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                for url in urls.prefix(max(0, 10 - files.count)) {
                    do { files.append(try AttachmentLoader.load(file: url)) } catch { self.error = error.localizedDescription }
                }
            case .failure(let failure):
                error = failure.localizedDescription
            }
        }
        .task {
            await model.openChat(peerId)
            try? await Task.sleep(for: .milliseconds(600))
            canLoadOlder = true
        }
        .task(id: history.messages.last?.key) {
            guard model.aiConnected, history.loaded else { return }
            // Короткая пауза: клиент часто пишет несколькими сообщениями подряд.
            try? await Task.sleep(for: .milliseconds(1200))
            guard !Task.isCancelled else { return }
            await model.requestAI(peer: peerId)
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
            if model.aiConnected {
                Button {
                    Task { await model.requestAI(peer: peerId, force: true) }
                } label: {
                    Label("Новый черновик ИИ", systemImage: "sparkles")
                }
                .disabled(trailingIncoming.isEmpty || model.aiLoading.contains(peerId))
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

    private func use(_ item: CarouselItem, sendNow: Bool) {
        if (sendNow || templateSendsImmediately) && files.isEmpty {
            send(item.text)
        } else {
            draft = item.text
            focused = true
        }
        withAnimation(.smooth) { showTemplates = false }
    }

    private func attach(_ kind: Composer.Attach) {
        guard files.count < 10 || kind == .sticker else {
            error = "Не больше 10 вложений в одном сообщении"
            return
        }
        switch kind {
        case .photos: showPhotoPicker = true
        case .file: showFileImporter = true
        case .sticker: showStickers = true
        }
    }

    private func loadPicked(_ items: [PhotosPickerItem]) {
        loadingFiles = true
        Task {
            for item in items where files.count < 10 {
                do { files.append(try await AttachmentLoader.load(item)) } catch { self.error = error.localizedDescription }
            }
            loadingFiles = false
        }
    }

    private func send(_ text: String) {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let outgoing = files
        guard !body.isEmpty || !outgoing.isEmpty, !sending, !loadingFiles else { return }
        sending = true
        Task {
            do {
                try await model.send(body, to: peerId, files: outgoing)
                if draft.trimmingCharacters(in: .whitespacesAndNewlines) == body { draft = "" }
                files.removeAll { f in outgoing.contains { $0.id == f.id } }
                sentCount += 1
            } catch {
                self.error = error.localizedDescription
            }
            sending = false
        }
    }

    private func sendSticker(_ id: Int) {
        showStickers = false
        guard !sending else { return }
        sending = true
        Task {
            do {
                try await model.sendSticker(id, to: peerId)
                sentCount += 1
            } catch {
                self.error = error.localizedDescription
            }
            sending = false
        }
    }
}
