import Foundation

/// yt-dlp can delete both its input video and the cover after extraction.
/// Stage those files together, then publish just the finished audio track.
nonisolated struct AudioWorkspace {
    private static let prefix = ".danny-audio-"
    let folder: URL

    init(in directory: URL, id: UUID) {
        folder = directory.appendingPathComponent(Self.prefix + id.uuidString, isDirectory: true)
    }

    /// A run keeps its output template across pause and relaunch. Older runs
    /// may still point at the final folder, so stage those on first use too.
    static func prepare(in directory: URL, arguments: inout [String]) throws -> Self? {
        guard arguments.contains("-x"), let index = arguments.lastIndex(of: "-o"),
              arguments.indices.contains(index + 1) else { return nil }
        let template = URL(fileURLWithPath: arguments[index + 1])
        let parent = template.deletingLastPathComponent().lastPathComponent
        let id = parent.hasPrefix(prefix) ? UUID(uuidString: String(parent.dropFirst(prefix.count))) : nil
        let workspace = Self(in: directory, id: id ?? UUID())
        let manager = FileManager.default
        let folder = workspace.folder
        if manager.fileExists(atPath: folder.path) {
            let attributes = try manager.attributesOfItem(atPath: folder.path)
            guard attributes[.type] as? FileAttributeType == .typeDirectory else {
                throw YTDLPError(message: "Danny couldn't open the temporary audio folder.")
            }
        } else {
            try manager.createDirectory(
                at: folder,
                withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700],
            )
        }
        try workspace.prepareForResume()
        arguments[index + 1] = folder.appendingPathComponent(template.lastPathComponent).path
        return workspace
    }

    /// A multi-video post can return more than one file even with --no-playlist.
    /// Keep every distinct track, with the last file as the card's destination.
    func publish(_ paths: [String], keepBoth: Bool) throws -> DownloadEvent {
        var seen = Set<String>()
        let tracks = paths.filter { seen.insert($0).inserted }
        var last: DownloadEvent?
        for track in tracks {
            last = try move(track, keepBoth: keepBoth || tracks.count > 1)
        }
        guard let last else { throw YTDLPError(message: "Danny couldn't locate the extracted audio.") }
        return last
    }

    private func move(_ path: String, keepBoth: Bool) throws -> DownloadEvent {
        let input = URL(fileURLWithPath: path)
        let directory = folder.deletingLastPathComponent()
        var destination = directory.appendingPathComponent(input.lastPathComponent)
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        guard input.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path,
              attributes[.type] as? FileAttributeType == .typeRegular
        else {
            throw YTDLPError(message: "Danny couldn't locate the extracted audio.")
        }
        // Another card may have finished after preflight. A failed exclusive
        // move lets us retry the next suffix without touching its file.
        let stem = input.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: #" \(\d+\)$"#, with: "", options: .regularExpression)
        var next = 2
        while true {
            do {
                try FileManager.default.moveItem(at: input, to: destination)
                return .outputFile(destination.path)
            } catch CocoaError.fileWriteFileExists {
                guard keepBoth else { return .alreadyDownloaded(destination.path) }
                destination = directory.appendingPathComponent("\(stem) (\(next)).\(input.pathExtension)")
                next += 1
            }
        }
    }

    func clean(keepingPartials: Bool = false) {
        let manager = FileManager.default
        if keepingPartials {
            try? prepareForResume()
        } else {
            try? manager.removeItem(at: folder)
        }
    }
}
