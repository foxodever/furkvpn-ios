import SwiftUI

struct MessageBubble: View {
    let message: VKMessage
    let isRead: Bool
    var onMakeTemplate: (String) -> Void

    private var out: Bool { message.isOutgoing }
    private var stickerOnly: Bool {
        message.text.isEmpty && message.attachments.count == 1 && message.attachments[0].type == "sticker"
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 0) {
            if out { Spacer(minLength: 56) }
            VStack(alignment: out ? .trailing : .leading, spacing: 3) {
                if stickerOnly {
                    AttachmentView(attachment: message.attachments[0], outgoing: out)
                } else {
                    content
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .foregroundStyle(out ? Color.white : Color.primary)
                        .background(out ? Color.accentColor : Color(uiColor: .secondarySystemBackground),
                                    in: .rect(cornerRadius: 18))
                }
                footer
            }
            .contextMenu { menu }
            if !out { Spacer(minLength: 56) }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let reply = message.replyMessage {
                QuoteView(text: reply.preview, outgoing: out)
            }
            ForEach(Array(message.attachments.enumerated()), id: \.offset) { _, attachment in
                AttachmentView(attachment: attachment, outgoing: out)
            }
            if !message.text.isEmpty {
                Text(message.text)
                    .font(.body)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !message.fwdMessages.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Пересланные: \(message.fwdMessages.count)", systemImage: "arrowshape.turn.up.right")
                        .font(.caption.weight(.semibold))
                    ForEach(Array(message.fwdMessages.prefix(3).enumerated()), id: \.offset) { _, fwd in
                        QuoteView(text: fwd.preview, outgoing: out)
                    }
                }
            }
            if message.text.isEmpty && message.attachments.isEmpty && message.fwdMessages.isEmpty {
                Text("Сообщение без текста").italic().opacity(0.7)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 3) {
            Text(Fmt.time(message.dateValue))
            if out {
                Image(systemName: isRead ? "checkmark.circle.fill" : "checkmark")
                    .accessibilityLabel(isRead ? "Прочитано" : "Отправлено")
            }
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
    }

    @ViewBuilder
    private var menu: some View {
        if !message.text.isEmpty {
            Button {
                UIPasteboard.general.string = message.text
            } label: {
                Label("Скопировать", systemImage: "doc.on.doc")
            }
            Button {
                onMakeTemplate(message.text)
            } label: {
                Label("Сделать шаблоном", systemImage: "text.badge.plus")
            }
        }
    }
}

private struct QuoteView: View {
    let text: String
    let outgoing: Bool

    var body: some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(outgoing ? Color.white.opacity(0.8) : Color.accentColor)
                .frame(width: 3)
            Text(text)
                .font(.footnote)
                .lineLimit(3)
                .opacity(0.85)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct AttachmentView: View {
    @Environment(VoicePlayer.self) private var voice
    let attachment: VKAttachment
    let outgoing: Bool

    var body: some View {
        switch attachment.type {
        case "photo":
            if let image = attachment.photo?.image(minWidth: 600), let url = image.url.flatMap(URL.init(string:)) {
                photo(url, ratio: ratio(image))
            } else {
                label("photo", "Фото")
            }
        case "sticker":
            AsyncImage(url: attachment.sticker?.url) { image in
                image.resizable().scaledToFit()
            } placeholder: {
                Color.clear
            }
            .frame(width: 140, height: 140)
        case "audio_message":
            voiceMessage
        case "video":
            if let preview = attachment.video?.preview {
                ZStack {
                    photo(preview, ratio: 16.0 / 9.0)
                    Image(systemName: "play.fill")
                        .font(.title2)
                        .foregroundStyle(.white)
                        .padding(14)
                        .glassEffect(.regular, in: .circle)
                }
                .onTapGesture { open(attachment.video?.link) }
            } else {
                label("play.rectangle", attachment.video?.title ?? "Видео")
            }
        case "doc":
            linkLabel("doc.fill", attachment.doc?.title ?? "Файл", attachment.doc?.url)
        case "link":
            linkLabel("link", attachment.link?.title ?? attachment.link?.url ?? "Ссылка", attachment.link?.url)
        default:
            label("paperclip", attachment.summary)
        }
    }

    private func ratio(_ image: VKImage) -> CGFloat {
        guard let w = image.width, let h = image.height, w > 0, h > 0 else { return 4.0 / 3.0 }
        return CGFloat(w) / CGFloat(h)
    }

    private func photo(_ url: URL, ratio: CGFloat) -> some View {
        AsyncImage(url: url) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            Rectangle().fill(.quaternary)
        }
        .frame(width: 230, height: min(320, 230 / max(ratio, 0.4)))
        .clipShape(.rect(cornerRadius: 12))
        .onTapGesture { open(url) }
    }

    private var voiceMessage: some View {
        let audio = attachment.audioMessage
        let url = audio?.linkMp3.flatMap(URL.init(string:))
        let playing = url != nil && voice.playingURL == url
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Button {
                    if let url { voice.toggle(url) }
                } label: {
                    Image(systemName: playing ? "pause.fill" : "play.fill")
                        .font(.body.weight(.semibold))
                        .frame(width: 34, height: 34)
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                Text("Голосовое · \(Fmt.duration(audio?.duration ?? 0))")
                    .font(.subheadline)
            }
            if let transcript = audio?.transcript, !transcript.isEmpty {
                Text(transcript)
                    .font(.footnote)
                    .opacity(0.85)
            }
        }
    }

    private func label(_ icon: String, _ text: String) -> some View {
        Label(text, systemImage: icon)
            .font(.subheadline)
            .lineLimit(2)
    }

    private func linkLabel(_ icon: String, _ text: String, _ link: String?) -> some View {
        Button {
            open(link.flatMap(URL.init(string:)))
        } label: {
            Label(text, systemImage: icon)
                .font(.subheadline)
                .underline(link != nil)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
        }
        .buttonStyle(.plain)
        .disabled(link == nil)
    }

    private func open(_ url: URL?) {
        guard let url else { return }
        UIApplication.shared.open(url)
    }
}
