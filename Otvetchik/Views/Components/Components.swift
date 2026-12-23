import SwiftUI

struct AvatarView: View {
    let url: URL?
    let name: String
    let seed: Int
    var size: CGFloat = 48

    private static let palette: [Color] = [.blue, .purple, .pink, .orange, .teal, .green, .indigo, .cyan]

    var body: some View {
        AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.2))) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }

    private var placeholder: some View {
        ZStack {
            Circle().fill(Self.palette[abs(seed) % Self.palette.count].gradient)
            Text(initials)
                .font(.system(size: size * 0.38, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
        }
    }

    private var initials: String {
        let parts = name.split(separator: " ").prefix(2)
        let letters = parts.compactMap(\.first).map(String.init).joined()
        return letters.isEmpty ? "?" : letters.uppercased()
    }
}

enum Fmt {
    static func dialogTime(_ unix: Int) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(unix))
        let cal = Calendar.current
        if cal.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
        if cal.isDateInYesterday(date) { return "вчера" }
        if let days = cal.dateComponents([.day], from: date, to: .now).day, days < 7 {
            return date.formatted(.dateTime.weekday(.abbreviated))
        }
        return date.formatted(.dateTime.day().month(.twoDigits).year(.twoDigits))
    }

    static func time(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    static func day(_ date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "Сегодня" }
        if cal.isDateInYesterday(date) { return "Вчера" }
        if cal.isDate(date, equalTo: .now, toGranularity: .year) {
            return date.formatted(.dateTime.day().month(.wide))
        }
        return date.formatted(.dateTime.day().month(.wide).year())
    }

    static func duration(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

extension LiveStatus {
    var title: String {
        switch self {
        case .off: return "Не подключено"
        case .connecting: return "Подключение…"
        case .online: return "В сети"
        case .polling: return "Проверка каждые несколько секунд"
        case .error(let message): return message
        }
    }

    var color: Color {
        switch self {
        case .online: return .green
        case .polling: return .yellow
        case .connecting: return .orange
        case .off, .error: return .red
        }
    }
}

/// Панель внизу над вкладками: связь с ВКонтакте и сколько диалогов ждут.
struct LiveAccessory: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button {
            model.startLive()
        } label: {
            HStack(spacing: 10) {
                Circle()
                    .fill(model.live.color)
                    .frame(width: 8, height: 8)
                Text(model.live.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Spacer(minLength: 8)
                if model.unreadDialogs > 0 {
                    Text("\(model.unreadDialogs) \(RuPlural.form(model.unreadDialogs, "ждёт", "ждут", "ждут"))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                }
            }
            .padding(.horizontal, 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(.smooth, value: model.unreadDialogs)
        .accessibilityHint("Переподключиться")
    }
}
