import SwiftUI

/// Карточка в карусели над полем ввода: черновик ИИ, шаблон, который выбрал ИИ,
/// подсказка по ключевым словам или просто шаблон.
struct CarouselItem: Identifiable, Equatable {
    enum Kind { case draft, ai, hint, plain }

    let id: String
    let kind: Kind
    let title: String
    /// Готовый текст: имя и сообщество уже подставлены.
    let text: String
    let category: String

    static func template(_ t: MessageTemplate, kind: Kind, text: String) -> CarouselItem {
        CarouselItem(id: t.id.uuidString, kind: kind, title: t.title, text: text, category: t.categoryTitle)
    }
}

/// Горизонтальная карусель стеклянных карточек: листается по одной, соседние чуть уменьшены.
struct TemplateCarousel: View {
    let items: [CarouselItem]
    let compact: Bool
    let onInsert: (CarouselItem) -> Void
    let onSend: (CarouselItem) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 10) {
                ForEach(items) { item in
                    TemplateCard(item: item, compact: compact, onInsert: { onInsert(item) }, onSend: { onSend(item) })
                        .containerRelativeFrame(.horizontal) { width, _ in min(width * (compact ? 0.74 : 0.82), 340) }
                        .scrollTransition(.interactive, axis: .horizontal) { content, phase in
                            content
                                .scaleEffect(phase.isIdentity ? 1 : 0.93)
                                .opacity(phase.isIdentity ? 1 : 0.7)
                        }
                }
            }
            .scrollTargetLayout()
            .padding(.vertical, 2)
        }
        .scrollIndicators(.hidden)
        .scrollTargetBehavior(.viewAligned)
        .scrollClipDisabled()
    }
}

private struct TemplateCard: View {
    let item: CarouselItem
    let compact: Bool
    let onInsert: () -> Void
    let onSend: () -> Void

    private var tint: Color? {
        switch item.kind {
        case .draft: Color.purple.opacity(0.22)
        case .ai: Color.purple.opacity(0.12)
        case .hint: Color.yellow.opacity(0.16)
        case .plain: nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                badge
                Text(item.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            Text(item.text)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(compact ? 2 : 4)
                .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0)
            HStack {
                Label("Вставить", systemImage: "text.insert")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(action: onSend) {
                    Image(systemName: "paperplane.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.tint(.accentColor).interactive(), in: .circle)
                .accessibilityLabel("Отправить «\(item.title)» сразу")
            }
        }
        .padding(14)
        .frame(height: compact ? 118 : 162)
        .contentShape(.rect(cornerRadius: 24))
        .onTapGesture(perform: onInsert)
        .glassEffect(tint.map { Glass.regular.tint($0).interactive() } ?? Glass.regular.interactive(), in: .rect(cornerRadius: 24))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Вставить в поле ввода")
    }

    @ViewBuilder
    private var badge: some View {
        switch item.kind {
        case .draft:
            Label("ИИ", systemImage: "sparkles")
                .labelStyle(.iconOnly)
                .foregroundStyle(.purple)
        case .ai:
            Image(systemName: "sparkles")
                .foregroundStyle(.purple)
        case .hint:
            Image(systemName: "lightbulb.max.fill")
                .foregroundStyle(.yellow)
        case .plain:
            Text(item.category)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(.quaternary, in: .capsule)
        }
    }
}

/// Фильтр карусели: «Все», «Подходит» и разделы шаблонов.
struct CarouselFilter: View {
    let categories: [String]
    let hasSuggestions: Bool
    @Binding var selection: String?

    static let suggested = "\u{1}suggested"

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                chip("Все", nil)
                if hasSuggestions { chip("✨ Подходит", Self.suggested) }
                ForEach(categories, id: \.self) { chip($0, $0) }
            }
            .padding(.horizontal, 2)
        }
        .scrollClipDisabled()
    }

    private func chip(_ title: String, _ value: String?) -> some View {
        let on = selection == value
        return Button {
            withAnimation(.smooth) { selection = value }
        } label: {
            Text(title)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .foregroundStyle(on ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
        .glassEffect(on ? Glass.regular.tint(.accentColor).interactive() : Glass.regular.interactive(), in: .capsule)
    }
}
