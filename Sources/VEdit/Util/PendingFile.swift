import Foundation

enum PendingFileError: LocalizedError {
    case usedByProject(String)

    var errorDescription: String? {
        switch self {
        case .usedByProject(let name):
            "“\(name)” is used in this project and can't be overwritten. Choose another name."
        }
    }
}

/// A file being written for `target`. It is written to `url`, a temporary place on the same
/// volume, and takes the target's place only with `commit()`. A failed or cancelled export so
/// leaves an existing file as it was. Call `discard()` in a `defer`.
struct PendingFile {
    let target: URL
    /// Where to write. Nothing exists there yet.
    let url: URL
    private let directory: URL

    /// Throws if `target` is one of the files in `media` (the project's sources).
    init(for target: URL, protecting media: [URL]) throws {
        if let id = Self.fileID(target), media.contains(where: { Self.fileID($0)?.isEqual(id) == true }) {
            throw PendingFileError.usedByProject(target.lastPathComponent)
        }
        self.target = target
        directory = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                appropriateFor: target, create: true)
        url = directory.appendingPathComponent(target.lastPathComponent)
    }

    /// Puts the finished file in the target's place, replacing an existing file.
    func commit() throws {
        if FileManager.default.fileExists(atPath: target.path) {
            _ = try FileManager.default.replaceItemAt(target, withItemAt: url, options: .usingNewMetadataOnly)
        } else {
            try FileManager.default.moveItem(at: url, to: target)
        }
    }

    /// Removes what is left of the temporary file.
    func discard() {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Identifies an existing file, however its path is written (links, upper and lower case).
    private static func fileID(_ url: URL) -> (any NSObjectProtocol)? {
        let resolved = URL(fileURLWithPath: url.path).resolvingSymlinksInPath()
        return try? resolved.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
    }
}
