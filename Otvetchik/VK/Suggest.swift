import Foundation

/// Подсказка шаблона по тексту клиента. Тот же алгоритм — в Telegram-боте (server/lib/suggest.js):
/// у шаблона есть ключевые слова, совпадение — по началу слова.
///   "оплат"      — любое слово, начинающееся с «оплат» (оплата, оплатил…), вес 1;
///   "не работ"   — слова подряд, вес 2;
///   "~привет"    — слабый признак, вес 0,3 (идёт в дело, только если сильных совпадений нет);
///   слово до 2 букв ("пк", "t2") — только точное совпадение.
enum Suggester {
    struct Keyword: Equatable {
        let parts: [String]
        let weight: Double
    }

    static func tokens(_ text: String) -> [String] {
        var out: [String] = []
        var current = ""
        for ch in text.lowercased() {
            if ch.isLetter || ch.isNumber {
                current.append(ch == "ё" ? "е" : ch)
            } else if !current.isEmpty {
                out.append(current)
                current = ""
            }
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    static func parse(_ raw: String) -> Keyword? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var weak = false
        if s.hasPrefix("~") {
            weak = true
            s.removeFirst()
        }
        let parts = tokens(s)
        guard !parts.isEmpty else { return nil }
        return Keyword(parts: parts, weight: weak ? 0.3 : (parts.count > 1 ? 2 : 1))
    }

    static func matches(_ k: Keyword, in tokens: [String]) -> Bool {
        guard tokens.count >= k.parts.count else { return false }
        for start in 0...(tokens.count - k.parts.count) {
            var ok = true
            for (offset, part) in k.parts.enumerated() {
                let token = tokens[start + offset]
                if part.count <= 2 ? token != part : !token.hasPrefix(part) {
                    ok = false
                    break
                }
            }
            if ok { return true }
        }
        return false
    }

    static func score(_ keywords: [String], tokens: [String]) -> Double {
        keywords.compactMap(parse).reduce(0) { $0 + (matches($1, in: tokens) ? $1.weight : 0) }
    }

    /// До `limit` шаблонов: сначала с бо́льшим весом, при равенстве — в порядке списка.
    static func suggest<T>(for text: String, in items: [T], keywords: (T) -> [String], limit: Int = 3) -> [T] {
        let toks = tokens(text)
        guard !toks.isEmpty, limit > 0 else { return [] }
        let scored = items.enumerated()
            .map { (index: $0.offset, item: $0.element, score: score(keywords($0.element), tokens: toks)) }
            .filter { $0.score > 0 }
        let strong = scored.filter { $0.score >= 1 }
        let pool = strong.isEmpty ? scored : strong
        let ranked = pool.sorted { a, b in a.score != b.score ? a.score > b.score : a.index < b.index }
        return ranked.prefix(limit).map(\.item)
    }
}

/// Набор шаблонов в JSON (общий с Telegram-ботом; новые версии собирает ИИ на сервере).
struct TemplatePack: Decodable {
    struct Item: Decodable {
        let key: String?
        let title: String
        let text: String
        let category: String?
        let keywords: [String]?
        let notify: Bool?
    }

    let version: Int
    let updated: String?
    let source: String?
    let summary: String?
    let templates: [Item]

    var messageTemplates: [MessageTemplate] {
        templates.map {
            MessageTemplate(title: $0.title, text: $0.text, inNotifications: $0.notify ?? false, keywords: $0.keywords ?? [],
                            category: $0.category ?? "", packKey: $0.key ?? TemplatePack.key(for: $0.title), packText: $0.text)
        }
    }

    /// Ключ по названию — как у сервера для шаблонов без key (sha1, первые 6 знаков).
    static func key(for title: String) -> String {
        String(SHA1.hex(Data(title.utf8)).prefix(6))
    }
}

/// SHA-1 без CryptoKit (этот файл собирается и на Linux для тестов).
enum SHA1 {
    static func hex(_ data: Data) -> String {
        var h: [UInt32] = [0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0]
        var msg = [UInt8](data)
        let bitLen = UInt64(msg.count) * 8
        msg.append(0x80)
        while msg.count % 64 != 56 { msg.append(0) }
        for i in (0..<8).reversed() { msg.append(UInt8(truncatingIfNeeded: bitLen >> (UInt64(i) * 8))) }
        func rotl(_ x: UInt32, _ n: UInt32) -> UInt32 { (x << n) | (x >> (32 - n)) }
        for chunk in stride(from: 0, to: msg.count, by: 64) {
            var w = [UInt32](repeating: 0, count: 80)
            for i in 0..<16 {
                let b = chunk + i * 4
                w[i] = UInt32(msg[b]) << 24 | UInt32(msg[b + 1]) << 16 | UInt32(msg[b + 2]) << 8 | UInt32(msg[b + 3])
            }
            for i in 16..<80 { w[i] = rotl(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1) }
            var a = h[0], b = h[1], c = h[2], d = h[3], e = h[4]
            for i in 0..<80 {
                let (f, k): (UInt32, UInt32)
                switch i {
                case 0..<20: (f, k) = ((b & c) | (~b & d), 0x5A827999)
                case 20..<40: (f, k) = (b ^ c ^ d, 0x6ED9EBA1)
                case 40..<60: (f, k) = ((b & c) | (b & d) | (c & d), 0x8F1BBCDC)
                default: (f, k) = (b ^ c ^ d, 0xCA62C1D6)
                }
                let t = rotl(a, 5) &+ f &+ e &+ k &+ w[i]
                e = d; d = c; c = rotl(b, 30); b = a; a = t
            }
            h[0] = h[0] &+ a; h[1] = h[1] &+ b; h[2] = h[2] &+ c; h[3] = h[3] &+ d; h[4] = h[4] &+ e
        }
        return h.map { String(format: "%08x", $0) }.joined()
    }
}

/// Слияние набора с сервера с шаблонами на iPhone (чистая логика — проверяется тестами на Linux).
enum PackMerge {
    /// Шаблоны версии 1.1 хранились без ключа: узнаём их по названию во встроенном наборе.
    /// packText — текст из встроенного набора, чтобы понять, правил ли его пользователь.
    static func adoptKeys(_ items: [MessageTemplate], bundled: [MessageTemplate]) -> [MessageTemplate] {
        let byTitle = Dictionary(bundled.map { ($0.title.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
        return items.map { t in
            guard t.packKey == nil, let b = byTitle[t.title.lowercased()] else { return t }
            var t = t
            t.packKey = b.packKey
            t.packText = b.text
            if t.category.isEmpty { t.category = b.category }
            return t
        }
    }

    /// - шаблоны iPhone (packKey == nil) не трогаем;
    /// - шаблон сервера, который пользователь не правил, обновляем; правленный оставляем как есть;
    /// - исчезнувший с сервера и не правленный — удаляем;
    /// - новые добавляем; колокольчик у новых — как на сервере, но не больше лимита.
    static func merge(_ items: [MessageTemplate], with pack: [MessageTemplate], notifyLimit: Int) -> [MessageTemplate] {
        var result: [MessageTemplate] = []
        var byKey: [String: MessageTemplate] = [:]
        for t in pack { if let k = t.packKey { byKey[k] = t } }
        var used = Set<String>()
        for var t in items {
            guard let key = t.packKey else {
                result.append(t)
                continue
            }
            if let fresh = byKey[key] {
                used.insert(key)
                if t.editedLocally {
                    t.keywords = fresh.keywords
                    t.category = fresh.category
                } else {
                    t.title = fresh.title
                    t.text = fresh.text
                    t.keywords = fresh.keywords
                    t.category = fresh.category
                    t.packText = fresh.text
                }
                result.append(t)
            } else if t.editedLocally {
                t.packKey = nil // сервер его убрал, но пользователь правил — становится своим
                t.packText = nil
                result.append(t)
            }
        }
        var notify = result.filter(\.inNotifications).count
        for var t in pack where !used.contains(t.packKey ?? "") {
            if t.inNotifications {
                if notify < notifyLimit { notify += 1 } else { t.inNotifications = false }
            }
            result.append(t)
        }
        return result
    }
}
