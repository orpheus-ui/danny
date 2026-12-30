import Foundation

nonisolated extension AudioWorkspace {
    /// yt-dlp can mistake a truncated conversion for a finished track. Keep only
    /// resumable transfers and video inputs that audio extraction never produces.
    func prepareForResume() throws {
        let manager = FileManager.default
        let attributes = try manager.attributesOfItem(atPath: folder.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory else {
            throw YTDLPError(message: "Danny couldn't open the temporary audio folder.")
        }
        for file in try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            let type = try manager.attributesOfItem(atPath: file.path)[.type] as? FileAttributeType
            guard type == .typeRegular else {
                throw YTDLPError(message: "Danny couldn't resume the temporary audio files.")
            }
            let ext = file.pathExtension.lowercased()
            if ExistingFiles.videoExtensions.contains(ext) || ext == "part" || ext == "ytdl"
                || ext.wholeMatch(of: /part-frag[0-9]+/) != nil { continue }
            try manager.removeItem(at: file)
        }
    }
}

extension DownloadRun {
    var extractsAudio: Bool { output.contains("-x") || format.contains("-x") }

    /// Older runs stored extraction after the selector. Keep the original
    /// conversion settings while removing postprocessors from future probes.
    mutating func separateAudioArguments() {
        guard let start = format.firstIndex(of: "-x") else { return }
        output += format[start...]
        format.removeSubrange(start...)
    }

    /// Migrate on first resume so opening history never needs to touch the
    /// download folder. Keep the template, including any Keep Both number.
    mutating func stageLegacyAudio(for item: DownloadItem, shared: Bool) throws {
        separateAudioArguments()
        let workspace = AudioWorkspace(in: directory, id: item.id)
        guard let index = output.lastIndex(of: "-o"), output.indices.contains(index + 1) else {
            output += YTDLPClient.outputArguments(in: workspace.folder)
            return
        }
        let template = URL(fileURLWithPath: output[index + 1])
        guard template.deletingLastPathComponent().path != workspace.folder.path else { return }
        let files = shared ? [] : legacyAudioPartials(for: item)
        output[index + 1] = workspace.folder.appendingPathComponent(template.lastPathComponent).path
        guard !files.isEmpty else { return }
        _ = try AudioWorkspace.prepare(in: directory, arguments: &output)
        for file in files {
            let destination = workspace.folder.appendingPathComponent(file.lastPathComponent)
            guard !FileManager.default.fileExists(atPath: destination.path) else { continue }
            try FileManager.default.moveItem(at: file, to: destination)
        }
    }

    /// In a shared folder the ID alone can't identify the card's transfer.
    /// Require its original naming scheme, suffix and a media transfer extension.
    func legacyAudioPartials(for item: DownloadItem) -> [URL] {
        guard extractsAudio, let videoID = item.videoID, let index = output.lastIndex(of: "-o"),
              output.indices.contains(index + 1) else { return [] }
        let template = URL(fileURLWithPath: output[index + 1])
        let name = template.lastPathComponent
        let ext = ".%(ext)s"
        guard template.deletingLastPathComponent().path == directory.path, name.hasSuffix(ext),
              let layout = FilenameTemplate.allCases.first(where: { name.hasPrefix($0.ytdlp) }),
              item.title.utf8.count <= (layout == .title ? 120 : 100) else { return [] }
        let number = String(name.dropFirst(layout.ytdlp.count).dropLast(ext.count))
        guard number.isEmpty || number.range(of: #"^ \([0-9]+\)$"#, options: .regularExpression) != nil else {
            return []
        }
        let title = ExistingFiles.filenameID(item.title)
        let site = layout == .titleAndSite ? " - \(item.host)" : ""
        let date = layout == .dateAndTitle ? #"(?:[0-9]{4}-[0-9]{2}-[0-9]{2}|undated) - "# : ""
        let stem = "\(title)\(site) [\(ExistingFiles.filenameID(videoID))]\(number)"
        let media = ExistingFiles.videoExtensions.union(ExistingFiles.audioExtensions).joined(separator: "|")
        let pattern = "^" + date + NSRegularExpression.escapedPattern(for: stem)
            + #"\.(?i:\#(media))\.(?:part(?:-Frag[0-9]+(?:\.part)?)?|ytdl)$"#
        return ExistingFiles.partials(id: videoID, in: directory).filter { file in
            let name = file.lastPathComponent.precomposedStringWithCanonicalMapping
            guard name.range(of: pattern, options: .regularExpression) != nil else { return false }
            let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
            return attributes?[.type] as? FileAttributeType == .typeRegular
        }
    }
}
