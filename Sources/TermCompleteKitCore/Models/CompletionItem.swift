import Foundation

public enum CompletionItemKind: String, Sendable, Hashable, Codable {
    case command
    case subcommand
    case option
    case argument
    case file
    case folder
    case branch
    case remote
    case container
    case script
    case host
    case snippet
    case history

    public var sfSymbolName: String {
        switch self {
        case .command: "terminal"
        case .subcommand: "chevron.right.square"
        case .option: "slider.horizontal.3"
        case .argument: "text.word.spacing"
        case .file: "doc"
        case .folder: "folder"
        case .branch: "arrow.triangle.branch"
        case .remote: "network"
        case .container: "shippingbox"
        case .script: "play.square"
        case .host: "server.rack"
        case .snippet: "text.badge.star"
        case .history: "clock.arrow.circlepath"
        }
    }
}

public struct CompletionItem: Identifiable, Sendable, Hashable {
    public let id: String
    public let title: String
    public let insertText: String
    public let description: String
    public let kind: CompletionItemKind
    public let appendSpace: Bool
    public let score: Int

    public init(
        id: String? = nil,
        title: String,
        insertText: String? = nil,
        description: String = "",
        kind: CompletionItemKind,
        appendSpace: Bool = true,
        score: Int = 0
    ) {
        self.id = id ?? "\(kind.rawValue):\(title)"
        self.title = title
        self.insertText = insertText ?? title
        self.description = description
        self.kind = kind
        self.appendSpace = appendSpace
        self.score = score
    }

    public func withScore(_ newScore: Int) -> CompletionItem {
        CompletionItem(
            id: id,
            title: title,
            insertText: insertText,
            description: description,
            kind: kind,
            appendSpace: appendSpace,
            score: newScore
        )
    }
}
