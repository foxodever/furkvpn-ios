import Foundation

/// Сервер ИИ (Telegram-бот «Ответчик» на сервере FurkVPN): шаблоны, которые собирает ChatGPT/Claude
/// по ответам поддержки, и черновик ответа к диалогу. Подключается ссылкой из бота (/app):
/// otvetchik://connect?server=https://…/otvetchik&token=…
struct AISuggestion: Decodable, Equatable {
    let templates: [String]
    let draft: String
    let confident: Bool?
    let firstName: String?
    let provider: String?
    let lastId: Int?
    let error: String?
}

struct AIServerStatus: Decodable {
    struct AI: Decodable { let configured: Bool; let lines: [String]; let drafts: Bool? }
    struct Templates: Decodable { let version: Int?; let count: Int?; let updated: String? }
    struct Learn: Decodable { let running: Bool; let progress: String?; let error: String? }
    let ai: AI
    let templates: Templates
    let learn: Learn
}

struct LearnStatus: Decodable {
    struct Result: Decodable {
        let added: [String]
        let changed: [String]
        let removed: [String]
        let total: Int
        let provider: String?
        let model: String?
    }

    let running: Bool
    let progress: String?
    let error: String?
    let result: Result?
    let version: Int?
}

private struct AIServerFailure: Decodable {
    let error: String
}

struct AIServerError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

final class AIServer: @unchecked Sendable {
    private static let urlKey = "ai.server"
    private static let tokenAccount = "ai.token"

    let base: URL
    private let token: String
    private let session: URLSession

    private init(base: URL, token: String) {
        self.base = base
        self.token = token
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 90
        session = URLSession(configuration: c)
    }

    /// Текущее подключение (nil — сервер не подключён).
    static var current: AIServer? {
        guard let s = UserDefaults.standard.string(forKey: urlKey), let url = URL(string: s),
              let token = Keychain.get(tokenAccount), !token.isEmpty else { return nil }
        return AIServer(base: url, token: token)
    }

    static var isConfigured: Bool { current != nil }

    /// Только https: ключ уходит в заголовке.
    @discardableResult
    static func configure(server: String, token: String) -> Bool {
        guard let url = URL(string: server.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme == "https", url.host != nil,
              token.count >= 16 else { return false }
        UserDefaults.standard.set(url.absoluteString, forKey: urlKey)
        Keychain.set(token, for: tokenAccount)
        return true
    }

    static func disconnect() {
        UserDefaults.standard.removeObject(forKey: urlKey)
        Keychain.set(nil, for: tokenAccount)
    }

    private func request<T: Decodable>(_ path: String, method: String = "GET", body: [String: Any]? = nil, timeout: TimeInterval = 30) async throws -> T {
        var req = URLRequest(url: base.appendingPathComponent(path))
        req.httpMethod = method
        req.timeoutInterval = timeout
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await session.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            if let f = try? JSONDecoder().decode(AIServerFailure.self, from: data) { throw AIServerError(message: f.error) }
            throw AIServerError(message: code == 401 ? "Сервер не принял ключ — подключите приложение заново (/app в боте)" : "Сервер ИИ ответил \(code)")
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    func templates() async throws -> TemplatePack {
        try await request("api/templates")
    }

    func suggest(peer: Int, force: Bool) async throws -> AISuggestion {
        try await request("api/suggest", method: "POST", body: ["peer_id": peer, "force": force], timeout: 90)
    }

    func startLearn() async throws -> LearnStatus {
        try await request("api/learn", method: "POST", body: [:])
    }

    func learnStatus() async throws -> LearnStatus {
        try await request("api/learn")
    }

    func status() async throws -> AIServerStatus {
        try await request("api/status")
    }
}
