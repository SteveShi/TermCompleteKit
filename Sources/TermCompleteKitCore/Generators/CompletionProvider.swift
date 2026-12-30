import Foundation

public struct RemoteDirectoryEntry: Sendable, Hashable {
    public let name: String
    public let isDirectory: Bool

    public init(name: String, isDirectory: Bool) {
        self.name = name
        self.isDirectory = isDirectory
    }
}

/// Bridge protocol implemented by SSH clients (e.g. MacSSH + SSH2Kit SFTP)
/// to supply remote directory entries for path completion without coupling TermCompleteKit to SSH2Kit.
public protocol RemotePathProvider: Sendable {
    func listDirectory(at remotePath: String) async throws -> [RemoteDirectoryEntry]
}

/// Bridge protocol for injecting application-specific candidates (e.g. saved snippets, SSH hosts).
public protocol CustomCompletionProvider: Sendable {
    func completions(
        for segment: ParsedCommandSegment,
        request: CompletionRequest
    ) async -> [CompletionItem]
}
