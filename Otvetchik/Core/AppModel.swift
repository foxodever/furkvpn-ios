import SwiftUI
import UserNotifications

struct ChatRoute: Hashable {
    let peerId: Int
}

enum AppTab: Hashable {
    case dialogs, templates, settings, search
}

enum LiveStatus: Equatable {
    case off, connecting, online, polling, error(String)
}

struct ChatHistory {
    var messages: [VKMessage] = []
    var total = 0
    var loaded = false
    var loading = false
    var error: String?

    var hasMore: Bool { loaded && messages.count < total }
}

enum LoginError: LocalizedError {
    case empty, invalidToken, notCommunityToken, noMessages(String)

    var errorDescription: String? {
        switch self {
        case .empty: return "Вставьте ключ доступа сообщества."
        case .invalidToken: return "Ключ недействителен или отозван."
        case .notCommunityToken: return "Это не ключ сообщества. Создайте его в настройках сообщества: Управление → Работа с API."
        case .noMessages(let why): return "У ключа нет доступа к сообщениям сообщества. Проверьте, что сообщения сообщества включены, а у ключа отмечено право «Сообщения сообщества».\n\n\(why)"
        }
    }
}

/// Состояние приложения: вход, диалоги, история, Long Poll и всё, что из него следует.
@MainActor @Observable
final class AppModel {
    static let shared = AppModel()

    private(set) var group: VKGroup?
    @ObservationIgnored private(set) var api: VKAPI?
    var isLoggedIn: Bool { group != nil && api != nil }

    var tab: AppTab = .dialogs
    var dialogsPath: [ChatRoute] = []
    var searchPath: [ChatRoute] = []
    private(set) var openPeerId: Int?
    private(set) var isActive = true

    private(set) var dialogs: [Dialog] = []
    private(set) var dialogsTotal = 0
    private(set) var dialogsLoaded = false
    private(set) var loadingDialogs = false
    private(set) var dialogsError: String?
    private(set) var peers: [Int: PeerInfo] = [:]
    private(set) var histories: [Int: ChatHistory] = [:]
    private(set) var typing: [Int: Date] = [:]
    private(set) var live: LiveStatus = .off
    private(set) var lastEventAt: Date?
    /// Предупреждение после входа (например, Long Poll не включился) или после подключения сервера ИИ.
    var notice: String?
    var noticeTitle = "Вход выполнен"

    // Сервер ИИ: черновики к диалогам
    private(set) var aiConnected = AIServer.isConfigured
    private(set) var aiSuggestions: [Int: AISuggestion] = [:]
    private(set) var aiLoading: Set<Int> = []
    private(set) var aiErrors: [Int: String] = [:]

    @ObservationIgnored private var liveTask: Task<Void, Never>?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var lastRefresh = Date.distantPast

    private init() {}

    var unreadDialogs: Int { dialogs.filter { $0.unread > 0 }.count }
    var hasMoreDialogs: Bool { dialogsLoaded && dialogs.count < dialogsTotal }

    // MARK: - Вход

    /// Поднять сохранённый вход без интерфейса: фоновая проверка, ответ из уведомления.
    @discardableResult
    func restore() -> Bool {
        if isLoggedIn { return true }
        guard let token = Keychain.get("token"),
              let data = UserDefaults.standard.data(forKey: "group"),
              let g = try? JSONDecoder().decode(VKGroup.self, from: data) else { return false }
        api = VKAPI(token: token)
        group = g
        peers[-g.id] = PeerInfo(group: g)
        return true
    }

    func bootstrap() async {
        guard !started else { return }
        started = true
        Notifier.registerCategories()
        if restore() { await startSession() }
    }

    private func startSession() async {
        KeepAlive.shared.update()
        startLive()
        _ = await Notifier.requestAuthorization()
        await reloadDialogs()
        BackgroundRefresh.schedule()
        await TemplateStore.shared.sync()
    }

    /// Проверяет ключ, включает Long Poll и сохраняет вход. Возвращает предупреждения (вход при этом удался).
    func login(token raw: String) async throws -> [String] {
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw LoginError.empty }
        let api = VKAPI(token: token)
        let group: VKGroup
        do {
            guard let g = try await api.groupsById().first else { throw LoginError.notCommunityToken }
            group = g
        } catch let e as VKError {
            if e.code == 5 { throw LoginError.invalidToken }
            if e.code == 100 || e.code == 15 { throw LoginError.notCommunityToken }
            throw e
        }
        do {
            _ = try await api.conversations(offset: 0, count: 1)
        } catch let e as VKError {
            throw LoginError.noMessages(e.localizedDescription)
        }
        var warnings: [String] = []
        do {
            let s = try await api.longPollSettings(groupId: group.id)
            if !s.receivesMessages {
                try await api.enableLongPoll(groupId: group.id, wasEnabled: s.isEnabled)
            }
        } catch {
            warnings.append("Не удалось включить Long Poll — у ключа нет права «Управление сообществом». Приложение будет само проверять сообщения каждые несколько секунд.")
        }
        if !Keychain.set(token, for: "token") {
            warnings.append("Связка ключей недоступна в этой сборке, ключ сохранён в данных приложения.")
        }
        UserDefaults.standard.set(try? JSONEncoder().encode(group), forKey: "group")

        liveTask?.cancel()
        liveTask = nil
        dialogs = []
        histories = [:]
        peers = [-group.id: PeerInfo(group: group)]
        self.api = api
        self.group = group
        started = true
        await startSession()
        return warnings
    }

    func logout() {
        liveTask?.cancel()
        liveTask = nil
        Keychain.set(nil, for: "token")
        UserDefaults.standard.removeObject(forKey: "group")
        api = nil
        group = nil
        dialogs = []
        dialogsTotal = 0
        dialogsLoaded = false
        dialogsError = nil
        histories = [:]
        peers = [:]
        typing = [:]
        dialogsPath = []
        searchPath = []
        openPeerId = nil
        live = .off
        tab = .dialogs
        KeepAlive.shared.update()
        Notifier.reset()
    }

    func scenePhaseChanged(_ phase: ScenePhase) {
        isActive = phase == .active
        guard isLoggedIn else { return }
        switch phase {
        case .active:
            KeepAlive.shared.update()
            if liveTask == nil { startLive() }
            Task {
                if Date().timeIntervalSince(lastRefresh) > 30 { await reloadDialogs() }
                if let peer = openPeerId {
                    await loadHistory(peer, older: false)
                    await markReadIfNeeded(peer)
                    await Notifier.clearDelivered(peer: peer)
                }
                await TemplateStore.shared.sync()
            }
        case .background:
            BackgroundRefresh.schedule()
        default:
            break
        }
    }

    func open(url: URL) {
        guard url.scheme == "otvetchik" else { return }
        if url.host == "connect" {
            let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let server = q.first { $0.name == "server" }?.value ?? ""
            let token = q.first { $0.name == "token" }?.value ?? ""
            noticeTitle = "Сервер ИИ"
            if AIServer.configure(server: server, token: token) {
                aiConnected = true
                aiSuggestions = [:]
                notice = "Подключено. Шаблоны теперь собирает ИИ по ответам поддержки, а в чате появится черновик ответа."
                Task { await TemplateStore.shared.sync(force: true) }
            } else {
                notice = "Ссылка подключения неверная — откройте /app в Telegram-боте ещё раз."
            }
            return
        }
        guard url.host == "chat", let peer = Int(url.lastPathComponent) else { return }
        showChat(peer)
    }

    func disconnectAI() {
        AIServer.disconnect()
        aiConnected = false
        aiSuggestions = [:]
        aiErrors = [:]
        TemplateStore.shared.resetServerInfo()
    }

    /// Черновик и шаблоны от ИИ к последнему входящему (один раз на сообщение, если не force).
    func requestAI(peer: Int, force: Bool = false) async {
        guard let server = AIServer.current, let last = histories[peer]?.messages.last, !last.isOutgoing else { return }
        if !force, let s = aiSuggestions[peer], s.lastId == last.id { return }
        guard !aiLoading.contains(peer) else { return }
        aiLoading.insert(peer)
        defer { aiLoading.remove(peer) }
        do {
            let r = try await server.suggest(peer: peer, force: force)
            aiSuggestions[peer] = r
            aiErrors[peer] = r.error
        } catch is CancellationError {
        } catch {
            aiErrors[peer] = error.localizedDescription
        }
    }

    func showChat(_ peer: Int) {
        tab = .dialogs
        dialogsPath = [ChatRoute(peerId: peer)]
    }

    // MARK: - Long Poll

    func startLive() {
        liveTask?.cancel()
        liveTask = nil
        guard isLoggedIn else { return }
        liveTask = Task { await runLongPoll() }
    }

    private func runLongPoll() async {
        guard let api, let group else { return }
        live = .connecting
        var server: LongPollServer?
        var failures = 0
        var repaired = false
        var keyResets: [Date] = []
        while !Task.isCancelled {
            do {
                if server == nil {
                    server = try await api.longPollServer(groupId: group.id)
                }
                guard var s = server else { continue }
                let r = try await api.longPollCheck(s)
                if let failed = r.failed {
                    // 1 — история событий устарела (берём новый ts), 2 и 3 — нужен новый ключ.
                    if failed == 1, let ts = r.ts {
                        s.ts = ts
                        server = s
                    } else {
                        server = nil
                        // Ключ раз за разом сбрасывает другой клиент Long Poll того же сообщества
                        // (например, Telegram-бот на сервере) — не перетягиваем, а опрашиваем диалоги.
                        let now = Date()
                        keyResets = keyResets.filter { now.timeIntervalSince($0) < 90 } + [now]
                        if keyResets.count >= 3 {
                            await runPolling()
                            return
                        }
                    }
                    await resync()
                    continue
                }
                if let ts = r.ts { s.ts = ts }
                server = s
                failures = 0
                live = .online
                let updates = r.updates ?? []
                if !updates.isEmpty { lastEventAt = Date() }
                for event in updates { await handle(event) }
            } catch is CancellationError {
                break
            } catch let e as VKError {
                if Task.isCancelled { break }
                server = nil
                failures += 1
                if e.code == 5 {
                    live = .error(e.localizedDescription)
                    return
                }
                // Long Poll выключен или без событий сообщений: один раз пробуем включить.
                if !repaired {
                    repaired = true
                    if let s = try? await api.longPollSettings(groupId: group.id), !s.receivesMessages,
                       (try? await api.enableLongPoll(groupId: group.id, wasEnabled: s.isEnabled)) != nil {
                        continue
                    }
                }
                if failures >= 2 {
                    await runPolling()
                    return
                }
                live = .error(e.localizedDescription)
                try? await Task.sleep(for: .seconds(3))
            } catch {
                if Task.isCancelled { break }
                failures += 1
                if failures > 1 { live = .error("Нет связи с ВКонтакте") }
                if failures > 3 { server = nil }
                try? await Task.sleep(for: .seconds(min(30, 1 << min(failures, 5))))
            }
        }
    }

    /// Запасной путь без Long Poll: опрос первой страницы диалогов.
    private func runPolling() async {
        live = .polling
        while !Task.isCancelled {
            await refreshTop(notify: true)
            try? await Task.sleep(for: .seconds(isActive ? 6 : 20))
        }
    }

    private func handle(_ e: LPEvent) async {
        switch e.type {
        case "message_new":
            if let m = e.message { await ingest(message: m, notify: true) }
        case "message_reply":
            if let m = e.message { await ingest(message: m, notify: false) }
        case "message_edit":
            if let m = e.message { applyEdit(m) }
        case "message_typing_state":
            if let t = e.typing, t.state == nil || t.state == "typing" { markTyping(t.fromId) }
        default:
            break
        }
    }

    private func resync() async {
        await refreshTop(notify: true)
        if let peer = openPeerId { await loadHistory(peer, older: false) }
    }

    /// Сообщение из Long Poll или только что отправленное.
    private func ingest(message m: VKMessage, notify: Bool) async {
        let peer = m.peerId
        let unknown = [m.fromId, peer].filter { peers[$0] == nil }
        if !unknown.isEmpty { await ensurePeers(unknown) }

        if var h = histories[peer], h.loaded {
            let isNew = !h.messages.contains { $0.key == m.key }
            upsert(m, into: &h)
            if isNew { h.total += 1 }
            histories[peer] = h
        }

        let viewing = openPeerId == peer && isActive
        var isNewer = true
        if let i = dialogs.firstIndex(where: { $0.peerId == peer }) {
            var d = dialogs[i]
            let previous = d.lastMessage
            isNewer = previous.map { $0.key != m.key && VKMessage.ordered($0, m) } ?? true
            if previous?.key == m.key || isNewer { d.lastMessage = m }
            if isNewer {
                if m.isOutgoing {
                    d.unread = 0
                } else if !viewing {
                    d.unread += 1
                }
                dialogs.remove(at: i)
                dialogs.insert(d, at: 0)
            } else {
                dialogs[i] = d
            }
        } else {
            dialogs.insert(Dialog(peerId: peer, lastMessage: m, unread: (m.isOutgoing || viewing) ? 0 : 1), at: 0)
            dialogsTotal += 1
        }
        typing[m.fromId] = nil

        if m.isOutgoing {
            await Notifier.clearDelivered(peer: peer)
        } else if viewing {
            await markRead(peer, force: true)
        } else if notify && isNewer {
            await Notifier.post(m, sender: peers[m.fromId], chatTitle: chatTitle(for: peer), strict: false)
        }
        updateBadge()
    }

    private func applyEdit(_ m: VKMessage) {
        if var h = histories[m.peerId], let i = h.messages.firstIndex(where: { $0.key == m.key }) {
            h.messages[i] = m
            histories[m.peerId] = h
        }
        if let i = dialogs.firstIndex(where: { $0.peerId == m.peerId }), dialogs[i].lastMessage?.key == m.key {
            dialogs[i].lastMessage = m
        }
    }

    private func markTyping(_ user: Int) {
        let now = Date()
        typing[user] = now
        Task {
            try? await Task.sleep(for: .seconds(6))
            if typing[user] == now { typing[user] = nil }
        }
    }

    func isTyping(_ peer: Int) -> Bool { typing[peer] != nil }

    // MARK: - Диалоги

    func reloadDialogs() async {
        guard let api else { return }
        loadingDialogs = true
        defer { loadingDialogs = false }
        do {
            let r = try await api.conversations(offset: 0, count: 50)
            ingest(profiles: r.profiles, groups: r.groups)
            ingestChats(r.items.map(\.conversation))
            dialogs = r.items.map(Dialog.init(item:))
            dialogsTotal = r.count
            dialogsLoaded = true
            dialogsError = nil
            lastRefresh = Date()
            if isActive {
                // Что пользователь увидел в списке, о том уже не напоминаем.
                for d in dialogs {
                    if let m = d.lastMessage, !m.isOutgoing { Notifier.raiseWatermark(m.id) }
                }
            }
            updateBadge()
        } catch {
            dialogsError = error.localizedDescription
        }
    }

    func loadMoreDialogs() async {
        guard let api, hasMoreDialogs, !loadingDialogs else { return }
        loadingDialogs = true
        defer { loadingDialogs = false }
        guard let r = try? await api.conversations(offset: dialogs.count, count: 50) else { return }
        ingest(profiles: r.profiles, groups: r.groups)
        ingestChats(r.items.map(\.conversation))
        let known = Set(dialogs.map(\.peerId))
        dialogs += r.items.map(Dialog.init(item:)).filter { !known.contains($0.peerId) }
        dialogsTotal = r.count
    }

    /// Первая страница с сервера; новые входящие, которых ещё не видели, — уведомлением.
    private func refreshTop(notify: Bool) async {
        guard let api, let r = try? await api.conversations(offset: 0, count: 30) else { return }
        ingest(profiles: r.profiles, groups: r.groups)
        ingestChats(r.items.map(\.conversation))
        for item in r.items {
            let fresh = Dialog(item: item)
            let previous = dialogs.first { $0.peerId == fresh.peerId }?.lastMessage
            if let i = dialogs.firstIndex(where: { $0.peerId == fresh.peerId }) {
                dialogs[i] = fresh
            } else {
                dialogs.append(fresh)
                dialogsTotal = max(dialogsTotal, r.count)
            }
            guard let m = item.lastMessage, previous?.key != m.key else { continue }
            if var h = histories[m.peerId], h.loaded {
                upsert(m, into: &h)
                h.total += 1
                histories[m.peerId] = h
            }
            let viewing = openPeerId == m.peerId && isActive
            if notify && !m.isOutgoing && !viewing && fresh.unread > 0 {
                await Notifier.post(m, sender: peers[m.fromId], chatTitle: chatTitle(for: m.peerId), strict: true)
            }
        }
        dialogs.sort { a, b in
            guard let x = a.lastMessage else { return false }
            guard let y = b.lastMessage else { return true }
            return VKMessage.ordered(y, x)
        }
        dialogsLoaded = true
        updateBadge()
    }

    func backgroundCheck() async {
        guard restore() else { return }
        await refreshTop(notify: true)
    }

    // MARK: - Чат

    func openChat(_ peer: Int) async {
        openPeerId = peer
        if peers[peer] == nil { await ensurePeers([peer]) }
        await loadHistory(peer, older: false)
        await markReadIfNeeded(peer)
        await Notifier.clearDelivered(peer: peer)
    }

    func closeChat(_ peer: Int) {
        if openPeerId == peer { openPeerId = nil }
    }

    func loadHistory(_ peer: Int, older: Bool) async {
        guard let api else { return }
        var h = histories[peer] ?? ChatHistory()
        if h.loading || (older && !h.hasMore) { return }
        h.loading = true
        histories[peer] = h
        do {
            let r = try await api.history(peer: peer, offset: older ? h.messages.count : 0, count: 50)
            ingest(profiles: r.profiles, groups: r.groups)
            var cur = histories[peer] ?? ChatHistory()
            for m in r.items { upsert(m, into: &cur) }
            cur.total = max(r.count, cur.messages.count)
            cur.loaded = true
            cur.loading = false
            cur.error = nil
            histories[peer] = cur
        } catch {
            var cur = histories[peer] ?? ChatHistory()
            cur.loading = false
            cur.error = error.localizedDescription
            histories[peer] = cur
        }
    }

    private func upsert(_ m: VKMessage, into h: inout ChatHistory) {
        h.messages.removeAll { $0.key == m.key }
        let index = h.messages.firstIndex { VKMessage.ordered(m, $0) } ?? h.messages.count
        h.messages.insert(m, at: index)
    }

    func send(_ text: String, to peer: Int) async throws {
        try await send(text, to: peer, files: [])
    }

    /// Текст и вложения (до 10): фото — фотографиями, видео и прочее — файлами.
    func send(_ text: String, to peer: Int, files: [OutgoingFile]) async throws {
        guard let api, let group else { throw LoginError.invalidToken }
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty || !files.isEmpty else { return }
        var attachments: [String] = []
        for f in files.prefix(10) {
            switch f.kind {
            case .photo: attachments.append(try await api.uploadPhoto(peer: peer, data: f.data, fileName: f.name, mime: f.mime))
            case .file: attachments.append(try await api.uploadDoc(peer: peer, data: f.data, fileName: f.name, mime: f.mime))
            }
        }
        let hadUnread = (dialogs.first { $0.peerId == peer }?.unread ?? 0) > 0
        let id = try await api.send(peer: peer, text: body, attachments: attachments)
        await ingest(message: VKMessage(sentId: id, peerId: peer, fromId: -group.id, text: body), notify: false)
        if !attachments.isEmpty { await loadHistory(peer, older: false) }
        if hadUnread { try? await api.markAsRead(peer: peer) }
    }

    func sendSticker(_ stickerId: Int, to peer: Int) async throws {
        guard let api else { throw LoginError.invalidToken }
        _ = try await api.send(peer: peer, text: "", stickerId: stickerId)
        StickerShelf.remember(stickerId)
        await loadHistory(peer, older: false)
    }

    func markReadIfNeeded(_ peer: Int) async {
        guard Prefs.autoRead, isActive else { return }
        await markRead(peer, force: false)
    }

    func markRead(_ peer: Int, force: Bool) async {
        guard let api else { return }
        if !force, let d = dialogs.first(where: { $0.peerId == peer }), d.unread == 0 { return }
        do {
            try await api.markAsRead(peer: peer)
        } catch {
            return
        }
        if let i = dialogs.firstIndex(where: { $0.peerId == peer }) { dialogs[i].unread = 0 }
        updateBadge()
        await Notifier.clearDelivered(peer: peer)
    }

    // MARK: - Уведомления

    func handleNotification(action: String, peer: Int?, firstName: String?, typed: String?) async {
        guard let peer, restore() else { return }
        switch action {
        case UNNotificationDefaultActionIdentifier:
            showChat(peer)
        case Notifier.replyAction:
            await sendFromNotification(typed ?? "", peer: peer)
        case Notifier.readAction:
            await markRead(peer, force: true)
        case let id where id.hasPrefix(Notifier.templatePrefix):
            guard let uuid = UUID(uuidString: String(id.dropFirst(Notifier.templatePrefix.count))),
                  let t = TemplateStore.shared.template(id: uuid) else { return }
            let name = (firstName?.isEmpty == false ? firstName : nil) ?? peers[peer]?.firstName
            await sendFromNotification(t.rendered(firstName: name, groupName: group?.name), peer: peer)
        default:
            break
        }
    }

    private func sendFromNotification(_ text: String, peer: Int) async {
        do {
            try await send(text, to: peer)
            await Notifier.clearDelivered(peer: peer)
        } catch {
            await Notifier.postNotice("Не отправлено", error.localizedDescription, peer: peer)
        }
    }

    private func updateBadge() {
        Notifier.setBadge(unreadDialogs)
    }

    // MARK: - Собеседники

    func title(for peer: Int) -> String {
        peers[peer]?.name ?? (peer >= 2_000_000_000 ? "Беседа" : "id\(peer)")
    }

    private func chatTitle(for peer: Int) -> String? {
        peer >= 2_000_000_000 ? peers[peer]?.name : nil
    }

    private func ingest(profiles: [VKProfile]?, groups: [VKGroup]?) {
        for p in profiles ?? [] { peers[p.id] = PeerInfo(profile: p) }
        for g in groups ?? [] { peers[-g.id] = PeerInfo(group: g) }
    }

    private func ingestChats(_ list: [VKConversation]) {
        for c in list where c.peer.id >= 2_000_000_000 {
            guard let s = c.chatSettings else { continue }
            peers[c.peer.id] = PeerInfo(id: c.peer.id, name: s.title ?? "Беседа",
                                        photo: s.photo?.photo100.flatMap(URL.init(string:)))
        }
    }

    func ensurePeers(_ ids: [Int]) async {
        guard let api else { return }
        let users = Array(Set(ids.filter { $0 > 0 && $0 < 2_000_000_000 && peers[$0] == nil }))
        let groups = Array(Set(ids.filter { $0 < 0 && peers[$0] == nil }.map { -$0 }))
        let chats = Array(Set(ids.filter { $0 >= 2_000_000_000 && peers[$0] == nil }))
        if !users.isEmpty, let list = try? await api.users(users) {
            for p in list { peers[p.id] = PeerInfo(profile: p) }
        }
        if !groups.isEmpty, let list = try? await api.groupsById(groups) {
            for g in list { peers[-g.id] = PeerInfo(group: g) }
        }
        if !chats.isEmpty, let r = try? await api.conversationsById(chats) {
            ingest(profiles: r.profiles, groups: r.groups)
            ingestChats(r.items)
        }
    }

    // MARK: - Настройки

    func checkLongPoll() async -> String {
        guard let api, let group else { return "Вход не выполнен." }
        do {
            let s = try await api.longPollSettings(groupId: group.id)
            if s.receivesMessages {
                startLive()
                return "Long Poll включён, события сообщений приходят (версия API \(s.apiVersion ?? "—"))."
            }
            try await api.enableLongPoll(groupId: group.id, wasEnabled: s.isEnabled)
            startLive()
            return "Long Poll был выключен или без событий сообщений — включил."
        } catch {
            return error.localizedDescription
        }
    }
}
