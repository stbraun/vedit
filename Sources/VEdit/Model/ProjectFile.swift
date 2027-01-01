import CoreMedia
import Foundation
import UniformTypeIdentifiers

/// A saved project: the edit decisions and references to the media files (never the media
/// itself). JSON, so it is readable and diffable.
struct ProjectFile: Codable {
    static let fileExtension = "veditproj"
    static let contentType: UTType = UTType("local.vedit.project")
        ?? UTType(filenameExtension: fileExtension, conformingTo: .json) ?? .json
    /// Raise it with every change to what is stored, also for a new optional field or enum case: a
    /// VEdit that doesn't know a setting would drop it on saving, so it must refuse the file.
    /// `ProjectFormatTests` fails when the format changes without it. Older files must still open.
    static let currentVersion = 1

    var format = "VEdit project"
    var version = currentVersion
    var clips: [ClipEntry]
    var music: MusicEntry?
    var normalization: Normalization
    var titles: [TitleOverlay]
    var overlays: [OverlayEntry]
    var outputSize: OutputSize?
    var outputFrameRate: Double?
    /// Subtitles and chapters (added in 0.2; missing in older files).
    var captions: Captions?
    /// Voice-overs and ducking (added in 0.2).
    var voiceOvers: [VoiceOverEntry]?
    var ducking: Ducking?
    /// Timeline markers (added in 0.4).
    var markers: [Marker]?
    /// Media bin files not used in the project (added in 0.3).
    var bin: [MediaReference]?

    /// Reads a project, refusing one in a newer format even if it could be decoded.
    static func decode(_ data: Data) throws -> ProjectFile {
        struct Header: Decodable { let format: String; let version: Int }
        guard let header = try? JSONDecoder().decode(Header.self, from: data), header.format == "VEdit project" else {
            throw ProjectFileError.notAProject
        }
        guard header.version <= currentVersion else { throw ProjectFileError.newerVersion(header.version) }
        guard let file = try? JSONDecoder().decode(ProjectFile.self, from: data) else { throw ProjectFileError.notAProject }
        return file
    }

    static func isProjectFile(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == fileExtension
    }

    /// A media file: its absolute path, and its path relative to the project file (so a project
    /// moved together with its media still finds it).
    struct MediaReference: Codable, Equatable {
        var path: String
        var relativePath: String?

        init(_ url: URL, projectDirectory: URL?) {
            path = url.standardizedFileURL.path
            relativePath = projectDirectory.flatMap { Self.relativePath(from: $0, to: url) }
        }

        /// The file, found at its saved path, relative to the project, or next to the project.
        func resolve(projectDirectory: URL?) -> URL? {
            var candidates = [URL(fileURLWithPath: path)]
            if let projectDirectory {
                if let relativePath {
                    candidates.append(URL(fileURLWithPath: relativePath, relativeTo: projectDirectory).standardizedFileURL)
                }
                candidates.append(projectDirectory.appendingPathComponent(URL(fileURLWithPath: path).lastPathComponent))
            }
            return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
        }

        var fileName: String { URL(fileURLWithPath: path).lastPathComponent }

        static func relativePath(from directory: URL, to file: URL) -> String {
            let base = directory.standardizedFileURL.pathComponents
            let target = file.standardizedFileURL.pathComponents
            var common = 0
            while common < min(base.count, target.count), base[common] == target[common] { common += 1 }
            let ups = Array(repeating: "..", count: base.count - common)
            return (ups + target[common...]).joined(separator: "/")
        }
    }

    /// An exact CMTime (value and timescale), so trims round-trip without drifting off frames.
    struct Time: Codable, Equatable {
        var value: Int64
        var timescale: Int32

        init(_ time: CMTime) {
            value = time.value
            timescale = time.timescale
        }

        var cmTime: CMTime { CMTime(value: CMTimeValue(value), timescale: CMTimeScale(timescale)) }
    }

    struct ClipEntry: Codable {
        var media: MediaReference
        var sourceStart: Time
        var sourceDuration: Time
        var audio: AudioSettings
        var video: VideoSettings
        var speed: Double
        var transition: Transition?
        /// Plays backwards; `sourceStart` is then in the reversed copy's time (0 = the source's end).
        var reversed: Bool?
        var freezeDuration: Double?
        var speedRamp: SpeedRamp?
        /// Split edit to the next clip (added in 0.4).
        var audioCutOffset: Double?

        init(_ clip: Clip, projectDirectory: URL?) {
            media = MediaReference(clip.url, projectDirectory: projectDirectory)
            sourceStart = Time(clip.sourceRange.start)
            sourceDuration = Time(clip.sourceRange.duration)
            audio = clip.audio
            video = clip.video
            speed = clip.speed
            transition = clip.transition
            reversed = clip.isReversed ? true : nil
            freezeDuration = clip.freezeDuration
            speedRamp = clip.speedRamp
            audioCutOffset = clip.audioCutOffset
        }

        /// Applies the saved edit to a freshly loaded clip, kept inside its (possibly changed) source.
        func apply(to clip: inout Clip) {
            let start = min(max(sourceStart.cmTime, .zero), clip.duration)
            let end = min(start + sourceDuration.cmTime, clip.duration)
            clip.sourceRange = end > start ? CMTimeRange(start: start, end: end) : clip.defaultRange
            clip.audio = audio
            clip.video = video
            clip.speed = min(max(speed, Speed.range.lowerBound), Speed.range.upperBound)
            clip.transition = transition
            clip.freezeDuration = freezeDuration.map { min(max($0, Clip.freezeRange.lowerBound), Clip.freezeRange.upperBound) }
            clip.speedRamp = freezeDuration == nil ? speedRamp : nil
            clip.audioCutOffset = audioCutOffset
        }
    }

    struct MusicEntry: Codable {
        var media: MediaReference
        var audio: AudioSettings
        var loops: Bool
    }

    struct VoiceOverEntry: Codable {
        var id: UUID
        var media: MediaReference
        var start: Double
        var sourceStart: Time
        var sourceDuration: Time
        var audio: AudioSettings
        /// A clip's detached sound (added in 0.4).
        var isDetachedSound: Bool?
    }

    struct OverlayEntry: Codable {
        var id: UUID
        var clip: ClipEntry
        var start: Double
        var layout: OverlayLayout
    }
}

enum ProjectFileError: LocalizedError {
    case notAProject
    case newerVersion(Int)

    var errorDescription: String? {
        switch self {
        case .notAProject: "The file is not a VEdit project."
        case .newerVersion(let version):
            "The project was saved by a newer version of VEdit (format \(version)) and can't be opened."
        }
    }
}
