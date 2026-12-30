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
        arguments[index + 1] = folder.appendingPathComponent(template.lastPathComponent).path
        return workspace
    }

    func publish(_ path: String?) throws -> String {
        guard let path else { throw YTDLPError(message: "Danny couldn't locate the extracted audio.") }
        let input = URL(fileURLWithPath: path)
        let destination = folder.deletingLastPathComponent().appendingPathComponent(input.lastPathComponent)
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        guard input.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path,
              attributes[.type] as? FileAttributeType == .typeRegular
        else {
            throw YTDLPError(message: "Danny couldn't locate the extracted audio.")
        }
        // A file can appear after the preflight check. Never replace it.
        try FileManager.default.moveItem(at: input, to: destination)
        return destination.path
    }

    func clean(keepingPartials: Bool = false) {
        let manager = FileManager.default
        if keepingPartials {
            let files = (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for file in files
                where ["webp", "jpg", "jpeg", "png", "avif", "gif"].contains(file.pathExtension.lowercased())
            {
                try? manager.removeItem(at: file)
            }
        } else {
            try? manager.removeItem(at: folder)
        }
    }
}
