import AVFoundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// The media bin: every file imported into the project, with a thumbnail. Double-click a movie
/// or image to append it, drag it onto the timeline to insert it there, or use the context menu.
struct MediaBinView: View {
    static let visibleKey = "showMediaBin"

    @Environment(EditorProject.self) private var project
    @Environment(PlayerController.self) private var player
    @State private var selection: URL?
    @State private var isDropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if project.mediaBin.isEmpty {
                ContentUnavailableView("No Media", systemImage: "photo.on.rectangle",
                                       description: Text("Import files or drop them here."))
            } else {
                list
            }
        }
        .background(.background.secondary)
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor, lineWidth: 2).padding(2)
                    .allowsHitTesting(false)
            }
        }
        // Files from Finder go into the bin only.
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard !files.isEmpty else { return false }
            project.addToBin(files)
            return true
        } isTargeted: { isDropTargeted = $0 }
    }

    private var header: some View {
        HStack {
            Text("Media").font(.headline)
            Spacer()
            Button { project.requestImport(.bin) } label: {
                Image(systemName: "plus")
            }
            .buttonStyle(.borderless)
            .help("Import media into the bin (⇧⌘I)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private var list: some View {
        List(project.mediaBin, id: \.self, selection: $selection) { url in
            MediaBinRow(url: url, isInUse: project.isInUse(url))
                .draggable(url) {
                    Label(url.lastPathComponent, systemImage: "film")
                        .padding(6)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                }
                .contextMenu { menu(for: url) }
        }
        .listStyle(.sidebar)
        .contextMenu(forSelectionType: URL.self) { _ in
        } primaryAction: { urls in
            guard let url = urls.first else { return }
            if Clip.isSupported(url) {
                Task { await project.add(urls: [url]) }
            } else {
                Task { await project.setMusic(url: url) }
            }
        }
    }

    @ViewBuilder
    private func menu(for url: URL) -> some View {
        let visual = Clip.isSupported(url)
        let audible = MediaBinInfo.isAudible(url)
        Button("Append to Timeline") { Task { await project.add(urls: [url]) } }
            .disabled(!visual)
        Button("Insert at Playhead") { Task { await project.insert(urls: [url], near: player.currentTime) } }
            .disabled(!visual)
        Button("Add as Overlay at Playhead") {
            Task { await project.addOverlay(url: url, at: player.currentTime.seconds) }
        }
        .disabled(!visual || project.isEmpty)
        Divider()
        Button(project.music == nil ? "Use as Music" : "Replace Music") { Task { await project.setMusic(url: url) } }
            .disabled(!audible || project.isEmpty)
        Button("Add as Voice-over at Playhead") {
            Task { await project.addVoiceOver(url: url, at: player.currentTime.seconds) }
        }
        .disabled(!audible || project.isEmpty)
        Divider()
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        Button("Remove from Bin") { project.removeFromBin(url) }
            .disabled(project.isInUse(url))
    }
}

private struct MediaBinRow: View {
    let url: URL
    let isInUse: Bool
    @State private var info: MediaBinInfo?

    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 4).fill(.black.opacity(0.8))
                if let image = info?.thumbnail {
                    Image(decorative: image, scale: 1).resizable().scaledToFit()
                } else {
                    Image(systemName: info?.symbol ?? "film").foregroundStyle(.secondary)
                }
            }
            .frame(width: 64, height: 36)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            VStack(alignment: .leading, spacing: 2) {
                Text(url.lastPathComponent)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(info?.details ?? " ")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if isInUse {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.secondary)
                    .help("Used in the project")
            }
        }
        .padding(.vertical, 2)
        .help(url.path)
        .task(id: url) { info = await MediaBinInfo.load(url) }
    }
}

/// What a bin row shows about a file: kind, length and a small picture.
struct MediaBinInfo: Sendable {
    enum Kind: Sendable { case movie, image, audio }
    let kind: Kind
    let duration: Double?
    let size: CGSize?
    let thumbnail: CGImage?

    var symbol: String {
        switch kind {
        case .movie: "film"
        case .image: "photo"
        case .audio: "waveform"
        }
    }

    var details: String {
        var parts: [String] = []
        switch kind {
        case .movie: parts.append("Movie")
        case .image: parts.append("Image")
        case .audio: parts.append("Audio")
        }
        if let size { parts.append("\(Int(size.width))×\(Int(size.height))") }
        if let duration, kind != .image { parts.append(Duration.seconds(duration.rounded()).formatted(.time(pattern: duration >= 3600 ? .hourMinuteSecond : .minuteSecond))) }
        return parts.joined(separator: " · ")
    }

    static func isAudible(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return MusicTrack.supportedTypes.contains { type.conforms(to: $0) }
    }

    @MainActor private static var cache: [URL: MediaBinInfo] = [:]

    @MainActor
    static func load(_ url: URL) async -> MediaBinInfo? {
        if let cached = cache[url] { return cached }
        let info = await read(url)
        if let info { cache[url] = info }
        return info
    }

    private static func read(_ url: URL) async -> MediaBinInfo? {
        if StillImage.isImage(url) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            let width = properties?[kCGImagePropertyPixelWidth] as? Int, height = properties?[kCGImagePropertyPixelHeight] as? Int
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                            kCGImageSourceCreateThumbnailWithTransform: true,
                                            kCGImageSourceThumbnailMaxPixelSize: 160]
            let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            return MediaBinInfo(kind: .image, duration: nil,
                                size: width.flatMap { w in height.map { CGSize(width: w, height: $0) } },
                                thumbnail: thumbnail)
        }
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration) else { return nil }
        guard let track = try? await asset.loadTracks(withMediaType: .video).first else {
            return MediaBinInfo(kind: .audio, duration: duration.seconds, size: nil, thumbnail: nil)
        }
        var size: CGSize?
        if let (natural, transform) = try? await track.load(.naturalSize, .preferredTransform) {
            let rotated = CGRect(origin: .zero, size: natural).applying(transform).size
            size = CGSize(width: abs(rotated.width), height: abs(rotated.height))
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 160, height: 160)
        let time = CMTime(seconds: min(1, duration.seconds / 2), preferredTimescale: 600)
        var thumbnail: CGImage?
        for await result in generator.images(for: [time]) {
            thumbnail = try? result.image
        }
        return MediaBinInfo(kind: .movie, duration: duration.seconds, size: size, thumbnail: thumbnail)
    }
}
