import Foundation

// Объекты API ВКонтакте (версия 5.199). Декодер переводит snake_case в camelCase, поэтому
// свойства и CodingKeys названы в camelCase. Всё необязательное разбирается «мягко»:
// незнакомое вложение или новое поле не должно ломать весь ответ.

struct VKGroup: Codable, Hashable, Identifiable {
    let id: Int
    let name: String
    let screenName: String?
    let photo100: String?
    let photo200: String?

    var photoURL: URL? { (photo200 ?? photo100).flatMap(URL.init(string:)) }
    var link: URL { URL(string: "https://vk.com/\(screenName ?? "club\(id)")")! }
    /// Сообщения сообщества в веб-версии ВК.
    var inboxLink: URL { URL(string: "https://vk.com/gim\(id)")! }
}

struct VKProfile: Decodable, Hashable {
    let id: Int
    let firstName: String?
    let lastName: String?
    let photo100: String?
}

struct VKImage: Decodable, Hashable {
    let url: String?
    let width: Int?
    let height: Int?
}

struct VKPhoto: Decodable, Hashable {
    let sizes: [VKImage]?

    /// Наименьший размер не уже `width` точек (или самый большой из имеющихся).
    func image(minWidth width: Int) -> VKImage? {
        let all = (sizes ?? []).filter { $0.url != nil }.sorted { ($0.width ?? 0) < ($1.width ?? 0) }
        return all.first { ($0.width ?? 0) >= width } ?? all.last
    }
}

struct VKSticker: Decodable, Hashable {
    let stickerId: Int?
    let productId: Int?
    let images: [VKImage]?
    let imagesWithBackground: [VKImage]?

    var url: URL? {
        let all = (images ?? imagesWithBackground ?? []).sorted { ($0.width ?? 0) < ($1.width ?? 0) }
        let pick = all.first { ($0.width ?? 0) >= 256 } ?? all.last
        return pick?.url.flatMap(URL.init(string:))
    }
}

struct VKDoc: Decodable, Hashable {
    let title: String?
    let ext: String?
    let url: String?
    let size: Int?
}

struct VKAudioMessage: Decodable, Hashable {
    let duration: Int?
    let linkMp3: String?
    let transcript: String?
}

struct VKVideo: Decodable, Hashable {
    let id: Int?
    let ownerId: Int?
    let title: String?
    let image: [VKImage]?

    var link: URL? {
        guard let id, let ownerId else { return nil }
        return URL(string: "https://vk.com/video\(ownerId)_\(id)")
    }
    var preview: URL? {
        let all = (image ?? []).sorted { ($0.width ?? 0) < ($1.width ?? 0) }
        return (all.first { ($0.width ?? 0) >= 400 } ?? all.last)?.url.flatMap(URL.init(string:))
    }
}

struct VKLink: Decodable, Hashable {
    let url: String?
    let title: String?
}

struct VKAttachment: Decodable, Hashable {
    let type: String
    let photo: VKPhoto?
    let sticker: VKSticker?
    let doc: VKDoc?
    let audioMessage: VKAudioMessage?
    let video: VKVideo?
    let link: VKLink?

    enum CodingKeys: String, CodingKey { case type, photo, sticker, doc, audioMessage, video, link }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = (try? c.decode(String.self, forKey: .type)) ?? "unknown"
        photo = try? c.decode(VKPhoto.self, forKey: .photo)
        sticker = try? c.decode(VKSticker.self, forKey: .sticker)
        doc = try? c.decode(VKDoc.self, forKey: .doc)
        audioMessage = try? c.decode(VKAudioMessage.self, forKey: .audioMessage)
        video = try? c.decode(VKVideo.self, forKey: .video)
        link = try? c.decode(VKLink.self, forKey: .link)
    }

    var summary: String {
        switch type {
        case "photo": return "Фото"
        case "sticker": return "Стикер"
        case "audio_message": return "Голосовое сообщение"
        case "doc": return doc?.title.map { "Файл: \($0)" } ?? "Файл"
        case "video": return "Видео"
        case "link": return "Ссылка"
        case "wall": return "Запись"
        case "wall_reply": return "Комментарий"
        case "audio": return "Аудиозапись"
        case "gift": return "Подарок"
        case "market": return "Товар"
        case "poll": return "Опрос"
        case "graffiti": return "Граффити"
        case "call": return "Звонок"
        default: return "Вложение"
        }
    }
}

/// Пересланное сообщение или то, на которое ответили.
struct VKQuoted: Decodable, Hashable {
    let fromId: Int?
    let text: String?
    let attachments: [VKAttachment]?

    var preview: String {
        if let text, !text.isEmpty { return text }
        return attachments?.first.map { "[\($0.summary)]" } ?? "Сообщение"
    }
}

struct VKMessage: Decodable, Hashable, Identifiable {
    let id: Int
    let date: Int
    let peerId: Int
    let fromId: Int
    let text: String
    let out: Int
    let conversationMessageId: Int?
    let attachments: [VKAttachment]
    let fwdMessages: [VKQuoted]
    let replyMessage: VKQuoted?

    enum CodingKeys: String, CodingKey {
        case id, date, peerId, fromId, text, out, conversationMessageId, attachments, fwdMessages, replyMessage
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(Int.self, forKey: .id)) ?? 0
        date = (try? c.decode(Int.self, forKey: .date)) ?? Int(Date().timeIntervalSince1970)
        peerId = (try? c.decode(Int.self, forKey: .peerId)) ?? 0
        fromId = (try? c.decode(Int.self, forKey: .fromId)) ?? 0
        text = (try? c.decode(String.self, forKey: .text)) ?? ""
        out = (try? c.decode(Int.self, forKey: .out)) ?? 0
        conversationMessageId = try? c.decode(Int.self, forKey: .conversationMessageId)
        attachments = (try? c.decode([VKAttachment].self, forKey: .attachments)) ?? []
        fwdMessages = (try? c.decode([VKQuoted].self, forKey: .fwdMessages)) ?? []
        replyMessage = try? c.decode(VKQuoted.self, forKey: .replyMessage)
    }

    /// Своё сообщение, только что отправленное из приложения.
    init(sentId: Int, peerId: Int, fromId: Int, text: String) {
        id = sentId
        date = Int(Date().timeIntervalSince1970)
        self.peerId = peerId
        self.fromId = fromId
        self.text = text
        out = 1
        conversationMessageId = nil
        attachments = []
        fwdMessages = []
        replyMessage = nil
    }

    /// В беседах у сообщений сообщества id = 0, тогда различаем по conversation_message_id.
    var key: String { id != 0 ? "m\(id)" : "c\(peerId)_\(conversationMessageId ?? date)" }
    var isOutgoing: Bool { out == 1 || fromId < 0 }
    var dateValue: Date { Date(timeIntervalSince1970: TimeInterval(date)) }

    var previewText: String {
        if !text.isEmpty { return text }
        if let first = attachments.first {
            return attachments.count > 1 ? "[\(first.summary) и ещё \(attachments.count - 1)]" : "[\(first.summary)]"
        }
        if !fwdMessages.isEmpty { return "[Пересланные сообщения]" }
        return "Сообщение"
    }

    static func ordered(_ a: VKMessage, _ b: VKMessage) -> Bool {
        if a.date != b.date { return a.date < b.date }
        if a.id != b.id { return a.id < b.id }
        return (a.conversationMessageId ?? 0) < (b.conversationMessageId ?? 0)
    }
}

struct VKPeer: Decodable, Hashable {
    let id: Int
    let type: String?
}

struct VKCanWrite: Decodable, Hashable {
    let allowed: Bool?
    let reason: Int?
}

struct VKChatSettings: Decodable, Hashable {
    struct Photo: Decodable, Hashable { let photo100: String? }
    let title: String?
    let photo: Photo?
}

struct VKConversation: Decodable, Hashable {
    let peer: VKPeer
    let inRead: Int?
    let outRead: Int?
    let unreadCount: Int?
    let canWrite: VKCanWrite?
    let chatSettings: VKChatSettings?
}

struct VKConversationItem: Decodable {
    let conversation: VKConversation
    let lastMessage: VKMessage?
}

struct ConversationsResponse: Decodable {
    let count: Int
    let items: [VKConversationItem]
    let profiles: [VKProfile]?
    let groups: [VKGroup]?
}

struct ConversationsByIdResponse: Decodable {
    let items: [VKConversation]
    let profiles: [VKProfile]?
    let groups: [VKGroup]?
}

struct HistoryResponse: Decodable {
    let count: Int
    let items: [VKMessage]
    let profiles: [VKProfile]?
    let groups: [VKGroup]?
}

/// groups.getById: до 5.194 — массив, теперь — объект { groups: [...] }.
struct GroupsById: Decodable {
    let groups: [VKGroup]
    enum CodingKeys: String, CodingKey { case groups }
    init(from decoder: Decoder) throws {
        if let list = try? [VKGroup](from: decoder) {
            groups = list
        } else {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            groups = try c.decode([VKGroup].self, forKey: .groups)
        }
    }
}

/// messages.send с peer_id отдаёт число; на всякий случай понимаем и массив.
struct SendResult: Decodable {
    let id: Int
    private struct Item: Decodable { let messageId: Int? }
    init(from decoder: Decoder) throws {
        if let n = try? Int(from: decoder) {
            id = n
        } else {
            id = (try [Item](from: decoder)).first?.messageId ?? 0
        }
    }
}

// MARK: - Long Poll

struct FlexString: Decodable, Hashable {
    let value: String
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let s = try? c.decode(String.self) {
            value = s
        } else {
            value = String(try c.decode(Int64.self))
        }
    }
}

struct FlexBool: Decodable, Hashable {
    let value: Bool
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let b = try? c.decode(Bool.self) {
            value = b
        } else {
            value = (try c.decode(Int.self)) != 0
        }
    }
}

struct LongPollServer: Decodable {
    let key: String
    let server: String
    var ts: String

    enum CodingKeys: String, CodingKey { case key, server, ts }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        server = try c.decode(String.self, forKey: .server)
        ts = try c.decode(FlexString.self, forKey: .ts).value
    }
}

struct LongPollSettings: Decodable {
    struct Events: Decodable {
        let messageNew: Int?
        let messageReply: Int?
        let messageEdit: Int?
        let messageTypingState: Int?
    }
    let isEnabled: Bool
    let apiVersion: String?
    let events: Events?

    enum CodingKeys: String, CodingKey { case isEnabled, apiVersion, events }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = (try? c.decode(FlexBool.self, forKey: .isEnabled))?.value ?? false
        apiVersion = (try? c.decode(FlexString.self, forKey: .apiVersion))?.value
        events = try? c.decode(Events.self, forKey: .events)
    }

    var receivesMessages: Bool {
        isEnabled && (events?.messageNew ?? 0) == 1 && (events?.messageReply ?? 0) == 1
    }
}

struct LPTyping: Decodable, Hashable {
    let state: String?
    let fromId: Int
    let toId: Int?
}

struct LPEvent: Decodable {
    let type: String
    let message: VKMessage?
    let typing: LPTyping?

    private struct Wrapped: Decodable { let message: VKMessage? }
    enum CodingKeys: String, CodingKey { case type, object }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = (try? c.decode(String.self, forKey: .type)) ?? "unknown"
        switch type {
        case "message_new":
            // С 5.103 в object лежит { message, client_info }, раньше — само сообщение.
            if let m = (try? c.decode(Wrapped.self, forKey: .object))?.message {
                message = m
            } else {
                message = try? c.decode(VKMessage.self, forKey: .object)
            }
            typing = nil
        case "message_reply", "message_edit":
            message = try? c.decode(VKMessage.self, forKey: .object)
            typing = nil
        case "message_typing_state":
            message = nil
            typing = try? c.decode(LPTyping.self, forKey: .object)
        default:
            message = nil
            typing = nil
        }
    }
}

struct LongPollResponse: Decodable {
    let ts: String?
    let updates: [LPEvent]?
    let failed: Int?

    enum CodingKeys: String, CodingKey { case ts, updates, failed }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ts = (try? c.decode(FlexString.self, forKey: .ts))?.value
        updates = try? c.decode([LPEvent].self, forKey: .updates)
        failed = try? c.decode(Int.self, forKey: .failed)
    }
}

// MARK: - То, что показывает приложение

struct PeerInfo: Hashable {
    let id: Int
    var name: String
    var firstName: String?
    var photo: URL?

    init(id: Int, name: String, firstName: String? = nil, photo: URL? = nil) {
        self.id = id
        self.name = name
        self.firstName = firstName
        self.photo = photo
    }

    init(profile p: VKProfile) {
        let full = [p.firstName, p.lastName].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        self.init(id: p.id, name: full.isEmpty ? "id\(p.id)" : full, firstName: p.firstName,
                  photo: p.photo100.flatMap(URL.init(string:)))
    }

    init(group g: VKGroup) {
        self.init(id: -g.id, name: g.name, photo: g.photoURL)
    }
}

struct Dialog: Identifiable, Hashable {
    var id: Int { peerId }
    let peerId: Int
    var lastMessage: VKMessage?
    var unread: Int
    var inRead: Int
    var outRead: Int
    var canWrite: Bool

    init(peerId: Int, lastMessage: VKMessage?, unread: Int, inRead: Int = 0, outRead: Int = 0, canWrite: Bool = true) {
        self.peerId = peerId
        self.lastMessage = lastMessage
        self.unread = unread
        self.inRead = inRead
        self.outRead = outRead
        self.canWrite = canWrite
    }

    init(item: VKConversationItem) {
        let c = item.conversation
        self.init(peerId: c.peer.id, lastMessage: item.lastMessage, unread: c.unreadCount ?? 0,
                  inRead: c.inRead ?? 0, outRead: c.outRead ?? 0, canWrite: c.canWrite?.allowed ?? true)
    }

    /// Последним написал клиент — значит, ждёт ответа.
    var awaitingReply: Bool { lastMessage.map { !$0.isOutgoing } ?? false }
}

struct MessageTemplate: Identifiable, Codable, Hashable {
    var id = UUID()
    var title: String
    var text: String
    var inNotifications: Bool
    /// Признаки для подсказки (см. Suggester): «оплат», «не работ», «~привет».
    var keywords: [String] = []
    /// Раздел: «Оплата», «Подключение»… (у шаблонов с сервера его ставит ИИ).
    var category: String = ""
    /// Ключ шаблона в наборе сервера; nil — шаблон создан на iPhone.
    var packKey: String?
    /// Текст с сервера при последней синхронизации: если пользователь его не менял, следующая версия заменит.
    var packText: String?

    init(id: UUID = UUID(), title: String, text: String, inNotifications: Bool, keywords: [String] = [],
         category: String = "", packKey: String? = nil, packText: String? = nil) {
        self.id = id
        self.title = title
        self.text = text
        self.inNotifications = inNotifications
        self.keywords = keywords
        self.category = category
        self.packKey = packKey
        self.packText = packText
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        inNotifications = try c.decodeIfPresent(Bool.self, forKey: .inNotifications) ?? false
        keywords = try c.decodeIfPresent([String].self, forKey: .keywords) ?? []
        category = try c.decodeIfPresent(String.self, forKey: .category) ?? ""
        packKey = try c.decodeIfPresent(String.self, forKey: .packKey)
        packText = try c.decodeIfPresent(String.self, forKey: .packText)
    }

    /// Пользователь правил текст шаблона с сервера.
    var editedLocally: Bool { packKey != nil && packText != nil && packText != text }

    var categoryTitle: String { category.isEmpty ? (packKey == nil ? "Мои" : "Общее") : category }

    /// {имя} — имя собеседника, {группа} — название сообщества.
    func rendered(firstName: String?, groupName: String?) -> String {
        let name = (firstName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var s = text.replacingOccurrences(of: #"\{(имя|name)\}"#,
                                          with: NSRegularExpression.escapedTemplate(for: name),
                                          options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: #"\{(группа|group)\}"#,
                                   with: NSRegularExpression.escapedTemplate(for: groupName ?? ""),
                                   options: [.regularExpression, .caseInsensitive])
        if name.isEmpty {
            // «Здравствуйте, !» → «Здравствуйте!»
            s = s.replacingOccurrences(of: #"[ \t]*,[ \t]*([!?.])"#, with: "$1", options: .regularExpression)
            s = s.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static let defaults: [MessageTemplate] = [
        MessageTemplate(title: "Приветствие", text: "Здравствуйте, {имя}! Чем можем помочь?", inNotifications: true),
        MessageTemplate(title: "Приняли", text: "Спасибо, {имя}! Приняли ваш вопрос, ответим в ближайшее время.", inNotifications: true),
        MessageTemplate(title: "Уточнить", text: "Уточните, пожалуйста: что именно не работает и на каком устройстве?", inNotifications: true),
        MessageTemplate(title: "Готово", text: "Готово! Проверьте, пожалуйста, всё ли теперь работает.", inNotifications: false),
    ]
}

/// Ссылка или короткое имя сообщества → адрес страницы и, если есть, числовой ID.
enum GroupRef {
    /// "https://vk.com/club123" → "club123", "vk.ru/furkvpn" → "furkvpn", "123" → "club123".
    static func path(from input: String) -> String? {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if s.hasPrefix("@") { s.removeFirst() }
        if let r = s.range(of: #"^(https?://)?(m\.)?vk\.(com|ru)/"#, options: [.regularExpression, .caseInsensitive]) {
            s = String(s[r.upperBound...])
        }
        s = String(s.prefix { $0 != "?" && $0 != "#" && $0 != "/" })
        guard !s.isEmpty else { return nil }
        if Int(s) != nil { return "club\(s)" }
        guard s.range(of: #"^[A-Za-z0-9_.]+$"#, options: .regularExpression) != nil else { return nil }
        return s
    }

    static func numericId(from input: String) -> Int? {
        guard let p = path(from: input),
              let r = p.range(of: #"^(club|public|event)\d+$"#, options: .regularExpression) else { return nil }
        return Int(p[r].drop { !$0.isNumber })
    }
}

enum TokenScanner {
    /// Ключи сообщества: новые «vk1.a.…», старые — 85 шестнадцатеричных знаков.
    static func find(in text: String) -> String? {
        for pattern in [#"vk1\.a\.[A-Za-z0-9_\-]{40,}"#, #"(?<![0-9a-f])[0-9a-f]{85}(?![0-9a-f])"#] {
            if let r = text.range(of: pattern, options: .regularExpression) { return String(text[r]) }
        }
        return nil
    }
}

enum RuPlural {
    static func form(_ n: Int, _ one: String, _ few: String, _ many: String) -> String {
        let n10 = n % 10, n100 = n % 100
        if n10 == 1 && n100 != 11 { return one }
        if (2...4).contains(n10) && !(12...14).contains(n100) { return few }
        return many
    }
}
