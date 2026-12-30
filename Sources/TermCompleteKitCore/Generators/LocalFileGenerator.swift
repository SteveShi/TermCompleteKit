import Foundation

public enum LocalFileGenerator {
    public static func complete(
        activeToken: String,
        workingDirectory: String,
        foldersOnly: Bool,
        limit: Int = 80
    ) -> [CompletionItem] {
        let fm = FileManager.default
        let (dirPrefix, namePrefix, resolvedDir) = splitPathPrefix(
            activeToken: activeToken,
            workingDirectory: workingDirectory
        )

        guard let contents = try? fm.contentsOfDirectory(
            at: resolvedDir,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        ) else {
            return []
        }

        let showHidden = namePrefix.hasPrefix(".")
        var items: [CompletionItem] = []

        for entryURL in contents {
            let name = entryURL.lastPathComponent
            if !showHidden && name.hasPrefix(".") {
                continue
            }
            let values = try? entryURL.resourceValues(forKeys: [.isDirectoryKey])
            var isDir = values?.isDirectory ?? false
            if !isDir {
                var objDir: ObjCBool = false
                if fm.fileExists(atPath: entryURL.path, isDirectory: &objDir) {
                    isDir = objDir.boolValue
                }
            }
            if foldersOnly && !isDir {
                continue
            }

            guard let score = FuzzyMatcher.score(query: namePrefix, candidate: name) else {
                continue
            }

            let rawInsert = dirPrefix + name + (isDir ? "/" : "")
            let escapedInsert = CommandLineParser.shellEscapeIfNeeded(rawInsert)
            items.append(
                CompletionItem(
                    id: "\(isDir ? "folder" : "file"):\(rawInsert)",
                    title: isDir ? "\(name)/" : name,
                    insertText: escapedInsert,
                    description: isDir ? "Directory" : "File",
                    kind: isDir ? .folder : .file,
                    appendSpace: !isDir,
                    score: score + (isDir ? 15 : 0)
                )
            )
            if items.count >= limit * 2 {
                break
            }
        }

        return items
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
            .prefix(limit)
            .map { $0 }
    }

    public static func splitPathPrefix(
        activeToken: String,
        workingDirectory: String
    ) -> (dirPrefix: String, namePrefix: String, resolvedDir: URL) {
        let baseDir = workingDirectory.isEmpty ? NSHomeDirectory() : workingDirectory

        if activeToken.isEmpty {
            return ("", "", URL(fileURLWithPath: baseDir, isDirectory: true))
        }

        let dirPrefix: String
        let namePrefix: String
        if let lastSlash = activeToken.lastIndex(of: "/") {
            let nextIdx = activeToken.index(after: lastSlash)
            dirPrefix = String(activeToken[..<nextIdx])
            namePrefix = String(activeToken[nextIdx...])
        } else {
            dirPrefix = ""
            namePrefix = activeToken
        }

        let resolvedDir: URL
        if dirPrefix.isEmpty {
            resolvedDir = URL(fileURLWithPath: baseDir, isDirectory: true)
        } else if dirPrefix.hasPrefix("~") {
            let expanded = (dirPrefix as NSString).expandingTildeInPath
            resolvedDir = URL(fileURLWithPath: expanded, isDirectory: true)
        } else if dirPrefix.hasPrefix("/") {
            resolvedDir = URL(fileURLWithPath: dirPrefix, isDirectory: true)
        } else {
            resolvedDir = URL(fileURLWithPath: baseDir, isDirectory: true)
                .appendingPathComponent(dirPrefix, isDirectory: true)
                .standardizedFileURL
        }

        return (dirPrefix, namePrefix, resolvedDir)
    }

    public static func completeRemote(
        activeToken: String,
        workingDirectory: String,
        foldersOnly: Bool,
        provider: RemotePathProvider,
        limit: Int = 80
    ) async -> [CompletionItem] {
        let dirPrefix: String
        let namePrefix: String
        if let lastSlash = activeToken.lastIndex(of: "/") {
            let nextIdx = activeToken.index(after: lastSlash)
            dirPrefix = String(activeToken[..<nextIdx])
            namePrefix = String(activeToken[nextIdx...])
        } else {
            dirPrefix = ""
            namePrefix = activeToken
        }

        let targetRemoteDir: String
        if dirPrefix.isEmpty {
            targetRemoteDir = workingDirectory.isEmpty ? "." : workingDirectory
        } else if dirPrefix.hasPrefix("/") || dirPrefix.hasPrefix("~") {
            targetRemoteDir = dirPrefix
        } else {
            let base = workingDirectory.hasSuffix("/") ? workingDirectory : "\(workingDirectory)/"
            targetRemoteDir = "\(base)\(dirPrefix)"
        }

        guard let entries = try? await provider.listDirectory(at: targetRemoteDir) else {
            return []
        }

        let showHidden = namePrefix.hasPrefix(".")
        var items: [CompletionItem] = []

        for entry in entries {
            if entry.name == "." || entry.name == ".." { continue }
            if !showHidden && entry.name.hasPrefix(".") { continue }
            if foldersOnly && !entry.isDirectory { continue }
            guard let score = FuzzyMatcher.score(query: namePrefix, candidate: entry.name) else {
                continue
            }

            let rawInsert = dirPrefix + entry.name + (entry.isDirectory ? "/" : "")
            let escapedInsert = CommandLineParser.shellEscapeIfNeeded(rawInsert)
            items.append(
                CompletionItem(
                    id: "remote-\(entry.isDirectory ? "folder" : "file"):\(rawInsert)",
                    title: entry.isDirectory ? "\(entry.name)/" : entry.name,
                    insertText: escapedInsert,
                    description: entry.isDirectory ? "Remote directory" : "Remote file",
                    kind: entry.isDirectory ? .folder : .file,
                    appendSpace: !entry.isDirectory,
                    score: score + (entry.isDirectory ? 15 : 0)
                )
            )
        }

        return items
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
            .prefix(limit)
            .map { $0 }
    }
}
