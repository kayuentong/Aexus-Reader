import Foundation

/// User-chosen folder of PDFs and other supported files used as the default library scan source.
public enum MarginDefaultLibraryFolder {
    public static let preferenceKey = "library.default-folder"

    public struct PendingImport: Equatable, Sendable {
        public let url: URL
        /// Directory names from the configured root down to the file's parent folder.
        public let relativeDirectories: [String]

        public init(url: URL, relativeDirectories: [String]) {
            self.url = url
            self.relativeDirectories = relativeDirectories
        }
    }

    public static func normalize(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let expanded = (trimmed as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded).standardizedFileURL.resolvingSymlinksInPath().path
    }

    public static func url(from path: String) -> URL? {
        let normalized = normalize(path)
        guard !normalized.isEmpty else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: normalized, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return nil
        }
        return URL(fileURLWithPath: normalized, isDirectory: true)
    }

    /// Builds a set of already-known original source paths for scan deduplication.
    public static func knownOriginalPaths(in documents: [MarginDocument]) -> Set<String> {
        var known = Set<String>()
        known.reserveCapacity(documents.count)
        for document in documents {
            if let original = document.originalFilePath,
               !original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                known.insert(normalize(original))
            }
        }
        return known
    }

    /// Recursively enumerates supported documents under `root`, skipping files already imported.
    public static func enumeratePendingImports(
        root: URL,
        existingDocuments: [MarginDocument],
        fileManager: FileManager = .default
    ) throws -> [PendingImport] {
        let known = knownOriginalPaths(in: existingDocuments)
        var pending: [PendingImport] = []
        var stack: [(url: URL, relative: [String])] = [(root, [])]
        var visited: Set<String> = []

        while let current = stack.popLast() {
            try Task.checkCancellation()
            let resolved = current.url.standardizedFileURL.resolvingSymlinksInPath()
            let resolvedPath = resolved.path
            guard visited.insert(resolvedPath).inserted else { continue }

            let children: [URL]
            do {
                children = try fileManager.contentsOfDirectory(
                    at: current.url,
                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isHiddenKey],
                    options: [.skipsHiddenFiles]
                )
            } catch {
                continue
            }

            for child in children.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
                try Task.checkCancellation()
                let ext = child.pathExtension.lowercased()
                var values = try child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isHiddenKey])
                if values.isHidden == true { continue }
                var target = child
                if values.isSymbolicLink == true {
                    target = child.resolvingSymlinksInPath()
                    values = try target.resourceValues(forKeys: [.isDirectoryKey, .isHiddenKey])
                    if values.isHidden == true { continue }
                }

                if DocumentFormat.supportedFileExtensions.contains(ext) {
                    let canonical = target.standardizedFileURL.resolvingSymlinksInPath().path
                    guard !known.contains(canonical) else { continue }
                    pending.append(PendingImport(url: target, relativeDirectories: current.relative))
                    continue
                }

                if values.isDirectory == true {
                    // Package-like directories with supported extensions are documents, not folders.
                    if DocumentFormat.documentPackageExtensions.contains(ext) {
                        let canonical = target.standardizedFileURL.resolvingSymlinksInPath().path
                        guard !known.contains(canonical) else { continue }
                        pending.append(PendingImport(url: target, relativeDirectories: current.relative))
                    } else {
                        stack.append((target, current.relative + [target.lastPathComponent]))
                    }
                }
            }
        }

        return pending
    }

    /// Resolves or creates nested CategoryFolder rows for a relative directory path.
    @discardableResult
    public static func ensureFolderID(
        for relativeDirectories: [String],
        folders: inout [CategoryFolder],
        database: MarginDatabase
    ) throws -> String? {
        guard !relativeDirectories.isEmpty else { return nil }
        var parentID: String? = nil
        for name in relativeDirectories {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if let existing = folders.first(where: { $0.parentID == parentID && $0.name == trimmed }) {
                parentID = existing.id
                continue
            }
            let folder = CategoryFolder(
                name: trimmed,
                parentID: parentID,
                sortOrder: folders.filter { $0.parentID == parentID }.count
            )
            try database.upsertFolder(folder)
            folders.append(folder)
            parentID = folder.id
        }
        return parentID
    }
}
