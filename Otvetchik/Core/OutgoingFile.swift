import Foundation

/// Вложение, которое уходит клиенту: фото — фотографией ВК, видео и прочее — файлом
/// (загрузка видео ключу сообщества недоступна).
struct OutgoingFile: Identifiable, Sendable {
    enum Kind: Sendable { case photo, file }

    let id = UUID()
    let kind: Kind
    let data: Data
    let name: String
    let mime: String
    /// Маленькая картинка для полосы вложений (JPEG).
    var thumbnail: Data?
    var isVideo = false

    var sizeText: String { ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file) }
}

/// Стикеры для отправки: недавние, увиденные в диалогах и базовые наборы.
enum StickerShelf {
    private static let key = "stickers.recent"

    static var recent: [Int] { UserDefaults.standard.array(forKey: key) as? [Int] ?? [] }

    static func remember(_ id: Int) {
        var r = recent.filter { $0 != id }
        r.insert(id, at: 0)
        UserDefaults.standard.set(Array(r.prefix(24)), forKey: key)
    }

    /// Первые бесплатные наборы ВКонтакте.
    static let basic = Array(1...48)

    static func url(_ id: Int) -> URL? { URL(string: "https://vk.com/sticker/1-\(id)-128") }
}
