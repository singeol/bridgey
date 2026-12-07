import AppKit
import BridgeyShareCore
import UniformTypeIdentifiers

struct ExtractedShareItem {
    let payload: ShareItemPayload
    /// A readable copy or user-selected URL read inside the sandboxed extension and streamed over IPC.
    let localFileURL: URL?
    /// The extension created `localFileURL` and must delete it when done.
    let ownsTemporaryFile: Bool
}

struct ShareExtractionResult {
    let items: [ExtractedShareItem]
    let skippedFoldersCount: Int
}

enum ShareItemExtractor {
    private static let stageRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("bridgey-ext-stage", isDirectory: true)

    static func extract(from inputItems: [Any]) async -> ShareExtractionResult {
        var result: [ExtractedShareItem] = []
        var skippedFolders = 0
        var seen = Set<String>()
        for case let extensionItem as NSExtensionItem in inputItems {
            var produced = false
            for provider in extensionItem.attachments ?? [] {
                if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
                   let url = await loadURL(provider, .fileURL), url.isFileURL {
                    produced = true
                    let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                    if isDir {
                        skippedFolders += 1
                        continue
                    }
                    if result.count < ShareIPC.maxItemsPerShare, seen.insert(url.standardizedFileURL.path).inserted,
                       let item = fileItem(url) {
                        result.append(item)
                    }
                    continue
                }
                guard let item = await extractNonFile(provider) else { continue }
                produced = true
                let key = item.payload.url ?? item.payload.text ?? UUID().uuidString
                if result.count >= ShareIPC.maxItemsPerShare || (!item.ownsTemporaryFile && !seen.insert(key).inserted) {
                    cleanup([item])
                } else {
                    result.append(item)
                }
            }
            if !produced,
               let text = extensionItem.attributedContentText?.string.trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty, result.count < ShareIPC.maxItemsPerShare {
                result.append(textItem(text))
            }
        }
        return ShareExtractionResult(items: result, skippedFoldersCount: skippedFolders)
    }

    static func cleanup(_ items: [ExtractedShareItem]) {
        for item in items where item.ownsTemporaryFile {
            if let url = item.localFileURL { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        }
    }

    private static func extractNonFile(_ provider: NSItemProvider) async -> ExtractedShareItem? {
        if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
           let url = await loadURL(provider, .url), !url.isFileURL,
           let valid = SharePathClassifier.validatedWebURL(url.absoluteString) {
            return ExtractedShareItem(payload: ShareItemPayload(kind: .webURL, url: valid), localFileURL: nil, ownsTemporaryFile: false)
        }
        for type in [UTType.image, .movie, .pdf, .data] where provider.hasItemConformingToTypeIdentifier(type.identifier) {
            if let item = await copyRepresentation(provider, type) { return item }
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
           let loaded = await loadItem(provider, .plainText) {
            let text = (loaded as? String) ?? (loaded as? Data).flatMap { String(data: $0, encoding: .utf8) }
            if let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty { return textItem(text) }
        }
        return nil
    }

    private static func textItem(_ text: String) -> ExtractedShareItem {
        if let link = SharePathClassifier.validatedWebURL(text) {
            return ExtractedShareItem(payload: ShareItemPayload(kind: .webURL, url: link), localFileURL: nil, ownsTemporaryFile: false)
        }
        return ExtractedShareItem(payload: ShareItemPayload(kind: .text, text: text), localFileURL: nil, ownsTemporaryFile: false)
    }

    private static func fileItem(_ url: URL) -> ExtractedShareItem? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values?.isRegularFile == true, let rawSize = values?.fileSize, rawSize >= 0 else { return nil }
        let size = Int64(rawSize)
        return ExtractedShareItem(
            payload: ShareItemPayload(
                kind: .streamedFile,
                displayName: SharePathClassifier.sanitizeFileName(url.lastPathComponent),
                size: size
            ),
            localFileURL: url,
            ownsTemporaryFile: false
        )
    }

    private static func loadItem(_ provider: NSItemProvider, _ type: UTType) async -> Any? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Any?, Never>) in
            provider.loadItem(forTypeIdentifier: type.identifier, options: nil) { item, _ in
                continuation.resume(returning: item)
            }
        }
    }

    private static func loadURL(_ provider: NSItemProvider, _ type: UTType) async -> URL? {
        guard let item = await loadItem(provider, type) else { return nil }
        if let url = item as? URL { return url }
        if let data = item as? Data { return URL(dataRepresentation: data, relativeTo: nil) }
        if let text = item as? String { return URL(string: text) }
        return nil
    }

    private static func copyRepresentation(_ provider: NSItemProvider, _ type: UTType) async -> ExtractedShareItem? {
        let suggested = provider.suggestedName
        let stage = stageRoot
        let copied: URL? = await withCheckedContinuation { (continuation: CheckedContinuation<URL?, Never>) in
            provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                guard let url else {
                    continuation.resume(returning: nil)
                    return
                }
                // The system deletes `url` when this closure returns, so copy it now.
                var name = suggested ?? url.lastPathComponent
                if (name as NSString).pathExtension.isEmpty, !url.pathExtension.isEmpty {
                    name += "." + url.pathExtension
                }
                let directory = stage.appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: true)
                let destination = directory.appendingPathComponent(SharePathClassifier.sanitizeFileName(name))
                do {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try FileManager.default.copyItem(at: url, to: destination)
                    continuation.resume(returning: destination)
                } catch {
                    try? FileManager.default.removeItem(at: directory)
                    continuation.resume(returning: nil)
                }
            }
        }
        guard let copied else { return nil }
        guard let rawSize = (try? copied.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap({ $0 }),
              rawSize >= 0 else {
            try? FileManager.default.removeItem(at: copied.deletingLastPathComponent())
            return nil
        }
        let size = Int64(rawSize)
        return ExtractedShareItem(
            payload: ShareItemPayload(kind: .streamedFile, displayName: copied.lastPathComponent, size: size),
            localFileURL: copied,
            ownsTemporaryFile: true
        )
    }
}

extension Array where Element == ExtractedShareItem {
    var summaryTitle: String {
        guard count == 1, let payload = first?.payload else { return "\(count) items" }
        switch payload.kind {
        case .streamedFile: return payload.displayName ?? "File"
        case .webURL: return URL(string: payload.url ?? "")?.host ?? "Link"
        case .text: return String((payload.text ?? "").prefix(60))
        }
    }

    var summarySymbol: String {
        guard count == 1, let kind = first?.payload.kind else { return "square.stack.3d.up" }
        switch kind {
        case .streamedFile: return "doc"
        case .webURL: return "link"
        case .text: return "text.alignleft"
        }
    }

    func contains(_ kinds: ShareItemKind...) -> Bool { contains { kinds.contains($0.payload.kind) } }
}
