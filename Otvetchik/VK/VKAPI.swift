import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct VKError: LocalizedError, Equatable {
    let code: Int
    let message: String

    var errorDescription: String? {
        switch code {
        case 5: return "Ключ доступа недействителен или отозван. Войдите заново."
        case 6, 9: return "ВКонтакте просит отправлять запросы реже. Попробуйте через минуту."
        case 7, 15, 27: return "У ключа не хватает прав (\(message)). Создайте ключ с правами «Сообщения сообщества» и «Управление сообществом»."
        case 100: return "Неверный параметр запроса: \(message)"
        case 901: return "Пользователь запретил сообщения от сообщества."
        case 902: return "Нельзя отправить: настройки приватности собеседника."
        case 914: return "Сообщение слишком длинное."
        case 917, 945, 946: return "Нет доступа к этому диалогу."
        case 912: return "В сообществе выключены возможности ботов."
        case -2: return "Не удалось разобрать ответ ВКонтакте: \(message)"
        default: return "ВКонтакте: \(message) (код \(code))"
        }
    }
}

/// Клиент API ВКонтакте с ключом сообщества.
final class VKAPI: @unchecked Sendable {
    static let version = "5.199"
    private static let hosts = ["api.vk.com", "api.vk.ru"]

    let token: String
    private let session: URLSession
    private let longPollSession: URLSession
    private let uploadSession: URLSession

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }()

    init(token: String) {
        self.token = token
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 30
        session = URLSession(configuration: c)
        let l = URLSessionConfiguration.default
        l.timeoutIntervalForRequest = 45
        longPollSession = URLSession(configuration: l)
        let u = URLSessionConfiguration.default
        u.timeoutIntervalForRequest = 120
        u.timeoutIntervalForResource = 600
        uploadSession = URLSession(configuration: u)
    }

    private struct Envelope<T: Decodable>: Decodable {
        struct Failure: Decodable { let errorCode: Int; let errorMsg: String }
        let response: T?
        let error: Failure?
    }

    func call<T: Decodable>(_ method: String, _ params: [String: String] = [:], as type: T.Type = T.self) async throws -> T {
        var p = params
        p["access_token"] = token
        p["v"] = Self.version
        let body = Self.form(p)
        var lastError: Error = URLError(.cannotConnectToHost)
        for host in Self.hosts {
            for attempt in 1...3 {
                var req = URLRequest(url: URL(string: "https://\(host)/method/\(method)")!)
                req.httpMethod = "POST"
                req.httpBody = body
                req.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
                let data: Data
                do {
                    data = try await session.data(for: req).0
                } catch let e as URLError {
                    if e.code == .cancelled { throw CancellationError() }
                    lastError = e
                    break // другой адрес API
                }
                let envelope: Envelope<T>
                do {
                    envelope = try Self.decoder.decode(Envelope<T>.self, from: data)
                } catch {
                    throw VKError(code: -2, message: "\(method): \(error)")
                }
                if let e = envelope.error {
                    if (e.errorCode == 6 || e.errorCode == 10) && attempt < 3 {
                        try await Task.sleep(nanoseconds: 450_000_000 * UInt64(attempt))
                        continue
                    }
                    throw VKError(code: e.errorCode, message: e.errorMsg)
                }
                guard let r = envelope.response else { throw VKError(code: -2, message: "\(method): пустой ответ") }
                return r
            }
        }
        throw lastError
    }

    private static let formAllowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    static func form(_ p: [String: String]) -> Data {
        let pairs = p.map { k, v in
            "\(k.addingPercentEncoding(withAllowedCharacters: formAllowed) ?? k)=\(v.addingPercentEncoding(withAllowedCharacters: formAllowed) ?? "")"
        }
        return Data(pairs.joined(separator: "&").utf8)
    }

    // MARK: - Методы

    func groupsById(_ ids: [Int] = []) async throws -> [VKGroup] {
        var p = ["fields": "photo_100,photo_200,screen_name"]
        if !ids.isEmpty { p["group_ids"] = ids.map(String.init).joined(separator: ",") }
        return try await call("groups.getById", p, as: GroupsById.self).groups
    }

    func conversations(filter: String = "all", offset: Int, count: Int) async throws -> ConversationsResponse {
        try await call("messages.getConversations", [
            "filter": filter, "offset": "\(offset)", "count": "\(count)",
            "extended": "1", "fields": "photo_100,first_name,last_name",
        ])
    }

    func conversationsById(_ peers: [Int]) async throws -> ConversationsByIdResponse {
        try await call("messages.getConversationsById", [
            "peer_ids": peers.map(String.init).joined(separator: ","), "extended": "1", "fields": "photo_100",
        ])
    }

    func history(peer: Int, offset: Int, count: Int) async throws -> HistoryResponse {
        try await call("messages.getHistory", [
            "peer_id": "\(peer)", "offset": "\(offset)", "count": "\(count)", "extended": "1", "fields": "photo_100",
        ])
    }

    /// attachments — строки вида photo-1_2_key, doc-1_3; стикер уходит отдельным сообщением.
    func send(peer: Int, text: String, attachments: [String] = [], stickerId: Int? = nil) async throws -> Int {
        var p = ["peer_id": "\(peer)", "random_id": "\(Int32.random(in: 1...Int32.max))"]
        if !text.isEmpty { p["message"] = text }
        if !attachments.isEmpty { p["attachment"] = attachments.joined(separator: ",") }
        if let stickerId { p["sticker_id"] = "\(stickerId)" }
        return try await call("messages.send", p, as: SendResult.self).id
    }

    // MARK: - Вложения (видео — файлом: video.save ключу сообщества недоступен)

    private struct UploadServer: Decodable { let uploadUrl: String }
    private struct PhotoUpload: Decodable { let server: FlexString; let photo: String; let hash: String }
    private struct SavedItem: Decodable { let id: Int; let ownerId: Int; let accessKey: String? }
    private struct DocUpload: Decodable { let file: String?; let error: String?; let errorDescr: String? }
    private struct SavedDoc: Decodable { let type: String?; let doc: SavedItem?; let audioMessage: SavedItem? }

    func uploadPhoto(peer: Int, data: Data, fileName: String, mime: String) async throws -> String {
        let server: UploadServer = try await call("photos.getMessagesUploadServer", ["peer_id": "\(peer)"])
        let raw = try await upload(server.uploadUrl, field: "photo", data: data, fileName: fileName, mime: mime)
        guard let up = try? Self.decoder.decode(PhotoUpload.self, from: raw), up.photo != "[]", !up.photo.isEmpty else {
            throw VKError(code: -3, message: "ВК не принял фото")
        }
        let saved: [SavedItem] = try await call("photos.saveMessagesPhoto", ["photo": up.photo, "server": up.server.value, "hash": up.hash])
        guard let p = saved.first else { throw VKError(code: -3, message: "ВК не сохранил фото") }
        return "photo\(p.ownerId)_\(p.id)" + (p.accessKey.map { "_\($0)" } ?? "")
    }

    func uploadDoc(peer: Int, data: Data, fileName: String, mime: String) async throws -> String {
        let server: UploadServer = try await call("docs.getMessagesUploadServer", ["peer_id": "\(peer)", "type": "doc"])
        let raw = try await upload(server.uploadUrl, field: "file", data: data, fileName: fileName, mime: mime)
        let up = try? Self.decoder.decode(DocUpload.self, from: raw)
        guard let file = up?.file else {
            throw VKError(code: -3, message: "ВК не принял файл" + ((up?.errorDescr ?? up?.error).map { ": \($0)" } ?? ""))
        }
        let saved: SavedDoc = try await call("docs.save", ["file": file, "title": fileName])
        guard let d = saved.doc ?? saved.audioMessage else { throw VKError(code: -3, message: "ВК не сохранил файл") }
        return "doc\(d.ownerId)_\(d.id)" + (d.accessKey.map { "_\($0)" } ?? "")
    }

    private func upload(_ urlString: String, field: String, data: Data, fileName: String, mime: String) async throws -> Data {
        guard let url = URL(string: urlString) else { throw VKError(code: -3, message: "Нет адреса загрузки") }
        let boundary = "otvetchik-\(UUID().uuidString)"
        // Имя файла в заголовке — латиницей; настоящее уходит в docs.save (title).
        let ext = (fileName as NSString).pathExtension
        let safe = "file" + (ext.isEmpty ? "" : ".\(ext.filter { $0.isASCII && ($0.isLetter || $0.isNumber) })")
        var body = Data()
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(field)\"; filename=\"\(safe)\"\r\nContent-Type: \(mime)\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        do {
            return try await uploadSession.upload(for: req, from: body).0
        } catch let e as URLError where e.code == .cancelled {
            throw CancellationError()
        }
    }

    func markAsRead(peer: Int) async throws {
        _ = try await call("messages.markAsRead", ["peer_id": "\(peer)", "mark_conversation_as_read": "1"], as: Int.self)
    }

    func users(_ ids: [Int]) async throws -> [VKProfile] {
        try await call("users.get", ["user_ids": ids.map(String.init).joined(separator: ","), "fields": "photo_100"])
    }

    func longPollSettings(groupId: Int) async throws -> LongPollSettings {
        try await call("groups.getLongPollSettings", ["group_id": "\(groupId)"])
    }

    /// Включает Bots Long Poll и события сообщений. Версию API трогает, только если Long Poll был выключен:
    /// другой бот этого сообщества может ждать события в своём формате.
    func enableLongPoll(groupId: Int, wasEnabled: Bool) async throws {
        var p = [
            "group_id": "\(groupId)", "enabled": "1",
            "message_new": "1", "message_reply": "1", "message_edit": "1", "message_typing_state": "1",
        ]
        if !wasEnabled { p["api_version"] = Self.version }
        _ = try await call("groups.setLongPollSettings", p, as: Int.self)
    }

    func longPollServer(groupId: Int) async throws -> LongPollServer {
        try await call("groups.getLongPollServer", ["group_id": "\(groupId)"])
    }

    func longPollCheck(_ s: LongPollServer) async throws -> LongPollResponse {
        guard var comps = URLComponents(string: s.server) else { throw URLError(.badURL) }
        comps.queryItems = [
            URLQueryItem(name: "act", value: "a_check"), URLQueryItem(name: "key", value: s.key),
            URLQueryItem(name: "ts", value: s.ts), URLQueryItem(name: "wait", value: "25"),
        ]
        guard let url = comps.url else { throw URLError(.badURL) }
        do {
            let (data, _) = try await longPollSession.data(from: url)
            return try Self.decoder.decode(LongPollResponse.self, from: data)
        } catch let e as URLError where e.code == .cancelled {
            throw CancellationError()
        }
    }
}
