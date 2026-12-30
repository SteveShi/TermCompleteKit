import Foundation

/// Reads and caches recent shell history from zsh, bash, and fish history files.
public actor ShellHistoryGenerator {
    private var cachedCommands: [String] = []
    private var lastLoadedAt: Date = .distantPast
    private let historyFiles: [URL]

    public init(historyFiles: [URL]? = nil) {
        if let historyFiles {
            self.historyFiles = historyFiles
        } else {
            let home = FileManager.default.homeDirectoryForCurrentUser
            self.historyFiles = [
                home.appendingPathComponent(".zsh_history"),
                home.appendingPathComponent(".bash_history"),
                home.appendingPathComponent(".local/share/fish/fish_history")
            ]
        }
    }

    public func match(prefix: String, limit: Int = 8) -> [CompletionItem] {
        let trimmed = prefix.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return [] }
        refreshIfNeeded()

        var results: [CompletionItem] = []
        var seen = Set<String>()

        for (index, cmd) in cachedCommands.enumerated() {
            guard cmd != trimmed, !seen.contains(cmd) else { continue }
            guard let score = FuzzyMatcher.score(query: trimmed, candidate: cmd) else { continue }
            // Only keep high-relevance prefix or strong matches for full-line history
            guard cmd.lowercased().hasPrefix(trimmed.lowercased()) || score >= 600 else { continue }
            seen.insert(cmd)
            let recencyBonus = max(0, 60 - min(index, 60))
            results.append(
                CompletionItem(
                    id: "history:\(cmd)",
                    title: cmd,
                    insertText: cmd,
                    description: "History",
                    kind: .history,
                    appendSpace: false,
                    score: score + recencyBonus
                )
            )
            if results.count >= limit * 3 {
                break
            }
        }

        return results
            .sorted { $0.score > $1.score }
            .prefix(limit)
            .map { $0 }
    }

    public func recordCommand(_ command: String) {
        let cleaned = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned.count <= 512 else { return }
        cachedCommands.removeAll { $0 == cleaned }
        cachedCommands.insert(cleaned, at: 0)
        if cachedCommands.count > 1000 {
            cachedCommands.removeLast(cachedCommands.count - 1000)
        }
    }

    private func refreshIfNeeded() {
        guard Date().timeIntervalSince(lastLoadedAt) > 10 else { return }
        lastLoadedAt = Date()

        var loaded: [String] = []
        var seen = Set<String>()

        for url in historyFiles {
            guard let rawData = try? Data(contentsOf: url) else { continue }
            // Read only the trailing 256 KiB to keep startup and refresh sub-millisecond
            let slice = rawData.count > 262_144 ? rawData.suffix(262_144) : rawData
            let text = String(decoding: slice, as: UTF8.self)
            let isFish = url.lastPathComponent == "fish_history"

            let lines = text.split(whereSeparator: \.isNewline).reversed()
            for rawLine in lines {
                let cmd: String
                if isFish {
                    let s = String(rawLine).trimmingCharacters(in: .whitespaces)
                    guard s.hasPrefix("- cmd: ") else { continue }
                    cmd = String(s.dropFirst(7)).trimmingCharacters(in: .whitespaces)
                } else {
                    cmd = Self.parseZshOrBashHistoryLine(String(rawLine))
                }
                guard !cmd.isEmpty, cmd.count <= 512, !seen.contains(cmd) else { continue }
                seen.insert(cmd)
                loaded.append(cmd)
                if loaded.count >= 800 { break }
            }
            if loaded.count >= 800 { break }
        }

        if !loaded.isEmpty {
            cachedCommands = loaded
        }
    }

    public static func parseZshOrBashHistoryLine(_ line: String) -> String {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        // zsh extended_history format: `: 1700000000:0;git status`
        if trimmed.hasPrefix(":"), let semi = trimmed.firstIndex(of: ";") {
            return String(trimmed[trimmed.index(after: semi)...]).trimmingCharacters(in: .whitespaces)
        }
        return trimmed
    }
}
