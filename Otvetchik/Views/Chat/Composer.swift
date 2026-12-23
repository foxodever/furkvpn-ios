import SwiftUI

/// Поле ввода в стиле Liquid Glass: вложения, шаблоны, текст, отправка.
/// Над полем — карусель: когда клиент ждёт ответа, в ней черновик ИИ и подходящие шаблоны;
/// по кнопке шаблонов — все шаблоны с фильтром по разделам.
struct Composer: View {
    enum Attach { case photos, file, sticker }

    @Binding var text: String
    @Binding var showTemplates: Bool
    @Binding var files: [OutgoingFile]
    var focused: FocusState<Bool>.Binding
    /// Черновик ИИ и подходящие шаблоны (готовый текст).
    let suggestions: [CarouselItem]
    /// Все шаблоны (подходящие — первыми).
    let allItems: [CarouselItem]
    let categories: [String]
    let aiLoading: Bool
    let sending: Bool
    let canWrite: Bool
    let onInsert: (CarouselItem) -> Void
    let onSendItem: (CarouselItem) -> Void
    let onAttach: (Attach) -> Void
    let onSend: () -> Void

    @State private var filter: String?
    @Namespace private var glass

    private var canSend: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !files.isEmpty }
    private var showSuggestions: Bool {
        !showTemplates && (!suggestions.isEmpty || aiLoading) && text.isEmpty && files.isEmpty && canWrite
    }

    private var filtered: [CarouselItem] {
        guard let filter else { return allItems }
        if filter == CarouselFilter.suggested { return suggestions }
        return allItems.filter { $0.kind != .draft && $0.category == filter }
    }

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            VStack(alignment: .leading, spacing: 10) {
                if showTemplates {
                    CarouselFilter(categories: categories, hasSuggestions: !suggestions.isEmpty, selection: $filter)
                    if filtered.isEmpty {
                        Text("Добавьте шаблоны во вкладке «Шаблоны»")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .glassEffect(.regular, in: .capsule)
                    } else {
                        TemplateCarousel(items: filtered, compact: false, onInsert: onInsert, onSend: onSendItem)
                            .id(filter ?? "all")
                    }
                } else if showSuggestions {
                    if aiLoading && !suggestions.contains(where: { $0.kind == .draft }) {
                        Label("ИИ читает переписку…", systemImage: "sparkles")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.purple)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .glassEffect(.regular, in: .capsule)
                            .symbolEffect(.pulse)
                    }
                    if !suggestions.isEmpty {
                        TemplateCarousel(items: suggestions, compact: true, onInsert: onInsert, onSend: onSendItem)
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
                if !files.isEmpty {
                    PendingFilesRow(files: $files)
                }
                HStack(alignment: .bottom, spacing: 8) {
                    attachMenu
                    templatesButton
                    field
                    if canSend || sending {
                        sendButton
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 8)
        .disabled(!canWrite)
        .opacity(canWrite ? 1 : 0.5)
        .animation(.smooth(duration: 0.3), value: showTemplates)
        .animation(.smooth(duration: 0.3), value: showSuggestions)
        .animation(.smooth(duration: 0.3), value: suggestions.map(\.id))
        .animation(.smooth(duration: 0.25), value: canSend)
        .animation(.smooth(duration: 0.25), value: files.map(\.id))
        .onChange(of: showTemplates) { _, on in
            if on { filter = suggestions.isEmpty ? nil : CarouselFilter.suggested }
        }
    }

    private var attachMenu: some View {
        Menu {
            Button { onAttach(.photos) } label: { Label("Фото и видео", systemImage: "photo.on.rectangle") }
            Button { onAttach(.sticker) } label: { Label("Стикер", systemImage: "face.smiling") }
            Button { onAttach(.file) } label: { Label("Файл", systemImage: "doc") }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 18, weight: .semibold))
                .frame(width: 44, height: 44)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .glassEffectID("attach", in: glass)
        .accessibilityLabel("Прикрепить")
    }

    private var templatesButton: some View {
        Button {
            showTemplates.toggle()
        } label: {
            Image(systemName: showTemplates ? "xmark" : "text.bubble")
                .font(.system(size: 18, weight: .semibold))
                .frame(width: 44, height: 44)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .glassEffectID("templates", in: glass)
        .accessibilityLabel(showTemplates ? "Скрыть шаблоны" : "Шаблоны")
    }

    private var field: some View {
        TextField(canWrite ? (files.isEmpty ? "Сообщение" : "Подпись") : "Писать этому собеседнику нельзя", text: $text, axis: .vertical)
            .lineLimit(1...6)
            .focused(focused)
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .frame(minHeight: 44)
            .glassEffect(.regular, in: .rect(cornerRadius: 22))
            .glassEffectID("field", in: glass)
    }

    private var sendButton: some View {
        Button(action: onSend) {
            ZStack {
                if sending {
                    ProgressView().tint(.white)
                } else {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(.white)
                }
            }
            .frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.tint(.accentColor).interactive(), in: .circle)
        .glassEffectID("send", in: glass)
        .disabled(sending)
        .accessibilityLabel("Отправить")
    }
}
