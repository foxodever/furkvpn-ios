import SwiftUI

/// Поле ввода в стиле Liquid Glass: кнопка шаблонов, текст, отправка.
/// Полоса шаблонов вытекает из кнопки и обратно (общий GlassEffectContainer и glassEffectID).
struct Composer: View {
    @Binding var text: String
    @Binding var showTemplates: Bool
    var focused: FocusState<Bool>.Binding
    let templates: [MessageTemplate]
    let sending: Bool
    let canWrite: Bool
    let onTemplate: (MessageTemplate, Bool) -> Void
    let onSend: () -> Void

    @Environment(AppModel.self) private var model
    @Namespace private var glass

    private var canSend: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            VStack(alignment: .leading, spacing: 10) {
                if showTemplates {
                    templateStrip
                }
                HStack(alignment: .bottom, spacing: 8) {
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
        .animation(.smooth(duration: 0.25), value: canSend)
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
        TextField(canWrite ? "Сообщение" : "Писать этому собеседнику нельзя", text: $text, axis: .vertical)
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

    private var templateStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if templates.isEmpty {
                    Text("Добавьте шаблоны во вкладке «Шаблоны»")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .glassEffect(.regular, in: .capsule)
                }
                ForEach(templates) { t in
                    Button {
                        onTemplate(t, false)
                    } label: {
                        Text(t.title)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .glassEffectID(t.id, in: glass)
                    .contextMenu {
                        Button {
                            onTemplate(t, true)
                        } label: {
                            Label("Отправить сразу", systemImage: "paperplane")
                        }
                        Text(t.rendered(firstName: nil, groupName: model.group?.name))
                    }
                }
            }
            .padding(.horizontal, 2)
            .padding(.vertical, 2)
        }
        .scrollClipDisabled()
    }
}
