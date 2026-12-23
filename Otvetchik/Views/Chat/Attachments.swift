import AVFoundation
import CoreTransferable
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Видео из фотопленки: файл копируется во временную папку.
struct PickedMovie: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { SentTransferredFile($0.url) } importing: { received in
            let copy = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension)
            try FileManager.default.copyItem(at: received.file, to: copy)
            return PickedMovie(url: copy)
        }
    }
}

enum AttachmentLoader {
    static let maxPhoto = 50 * 1024 * 1024
    static let maxFile = 200 * 1024 * 1024

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Фото → JPEG (не больше 2560 px по длинной стороне), видео → файл .mp4/.mov.
    static func load(_ item: PhotosPickerItem) async throws -> OutgoingFile {
        if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
            guard let movie = try await item.loadTransferable(type: PickedMovie.self) else { throw Failure(message: "Видео не загрузилось") }
            defer { try? FileManager.default.removeItem(at: movie.url) }
            let data = try Data(contentsOf: movie.url)
            guard data.count <= maxFile else { throw Failure(message: "Видео больше 200 МБ — ВК его не примет") }
            let ext = movie.url.pathExtension.lowercased()
            var file = OutgoingFile(kind: .file, data: data, name: "video.\(ext.isEmpty ? "mov" : ext)",
                                    mime: UTType(filenameExtension: ext)?.preferredMIMEType ?? "video/quicktime")
            file.isVideo = true
            file.thumbnail = await videoThumbnail(movie.url)
            return file
        }
        guard let data = try await item.loadTransferable(type: Data.self), let image = UIImage(data: data) else {
            throw Failure(message: "Фото не загрузилось")
        }
        let jpeg = scaled(image, maxSide: 2560).jpegData(compressionQuality: 0.85) ?? data
        guard jpeg.count <= maxPhoto else { throw Failure(message: "Фото больше 50 МБ") }
        return OutgoingFile(kind: .photo, data: jpeg, name: "photo.jpg", mime: "image/jpeg",
                            thumbnail: scaled(image, maxSide: 200).jpegData(compressionQuality: 0.7))
    }

    /// Файл из «Файлов» — уходит документом.
    static func load(file url: URL) throws -> OutgoingFile {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        guard data.count <= maxFile else { throw Failure(message: "Файл больше 200 МБ — ВК его не примет") }
        let type = UTType(filenameExtension: url.pathExtension)
        var file = OutgoingFile(kind: .file, data: data, name: url.lastPathComponent,
                                mime: type?.preferredMIMEType ?? "application/octet-stream")
        if type?.conforms(to: .image) == true, let image = UIImage(data: data) {
            file.thumbnail = scaled(image, maxSide: 200).jpegData(compressionQuality: 0.7)
        }
        return file
    }

    private static func scaled(_ image: UIImage, maxSide: CGFloat) -> UIImage {
        let size = image.size
        let k = min(1, maxSide / max(size.width, size.height))
        guard k < 1 else { return image }
        let target = CGSize(width: (size.width * k).rounded(), height: (size.height * k).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: target)) }
    }

    private static func videoThumbnail(_ url: URL) async -> Data? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 200, height: 200)
        guard let frame = try? await generator.image(at: .zero) else { return nil }
        return UIImage(cgImage: frame.image).jpegData(compressionQuality: 0.7)
    }
}

/// Полоса выбранных вложений над полем ввода.
struct PendingFilesRow: View {
    @Binding var files: [OutgoingFile]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(files) { f in
                    ZStack(alignment: .topTrailing) {
                        preview(f)
                            .frame(width: 64, height: 64)
                            .clipShape(.rect(cornerRadius: 14))
                        Button {
                            withAnimation(.smooth) { files.removeAll { $0.id == f.id } }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .black.opacity(0.55))
                                .font(.system(size: 20))
                        }
                        .buttonStyle(.plain)
                        .offset(x: 6, y: -6)
                        .accessibilityLabel("Убрать вложение")
                    }
                }
            }
            .padding(.top, 6)
            .padding(.horizontal, 2)
        }
        .scrollClipDisabled()
    }

    @ViewBuilder
    private func preview(_ f: OutgoingFile) -> some View {
        if let data = f.thumbnail, let image = UIImage(data: data) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .overlay(alignment: .bottomLeading) {
                    if f.isVideo {
                        Image(systemName: "video.fill")
                            .font(.caption2)
                            .foregroundStyle(.white)
                            .padding(5)
                    }
                }
        } else {
            VStack(spacing: 4) {
                Image(systemName: f.isVideo ? "video" : "doc")
                    .font(.title3)
                Text(f.sizeText)
                    .font(.system(size: 9))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .glassEffect(.regular, in: .rect(cornerRadius: 14))
        }
    }
}

/// Выбор стикера: недавние, присланные клиентами и базовые наборы.
struct StickerPicker: View {
    let seen: [Int]
    let onPick: (Int) -> Void
    @Environment(\.dismiss) private var dismiss

    private let columns = [GridItem(.adaptive(minimum: 76), spacing: 10)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    section("Недавние", StickerShelf.recent)
                    section("Из диалогов", seen.filter { !StickerShelf.recent.contains($0) })
                    section("Базовые", StickerShelf.basic)
                    Text("Сообщество может отправить не любой стикер: платные наборы ВКонтакте не пропустит.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding()
            }
            .navigationTitle("Стикеры")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть", systemImage: "xmark") { dismiss() }
                }
            }
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ ids: [Int]) -> some View {
        if !ids.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(title)
                    .font(.headline)
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(ids, id: \.self) { id in
                        Button {
                            onPick(id)
                            dismiss()
                        } label: {
                            AsyncImage(url: StickerShelf.url(id)) { image in
                                image.resizable().scaledToFit()
                            } placeholder: {
                                ProgressView()
                            }
                            .frame(width: 72, height: 72)
                            .padding(4)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Стикер \(id)")
                    }
                }
            }
        }
    }
}
