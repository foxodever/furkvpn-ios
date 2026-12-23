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

/// Набор шаблонов в JSON (общий с Telegram-ботом).
struct TemplatePack: Decodable {
    struct Item: Decodable {
        let title: String
        let text: String
        let keywords: [String]?
        let notify: Bool?
    }

    let version: Int
    let templates: [Item]

    var messageTemplates: [MessageTemplate] {
        templates.map {
            MessageTemplate(title: $0.title, text: $0.text, inNotifications: $0.notify ?? false, keywords: $0.keywords ?? [])
        }
    }
}
