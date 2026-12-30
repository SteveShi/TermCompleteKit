import Foundation

public struct ParsedCommandSegment: Sendable, Equatable {
    public let tokens: [String]
    public let activeToken: String
    public let activeTokenStartOffset: Int
    public let activeTokenLength: Int
    public let isNewToken: Bool

    public init(
        tokens: [String],
        activeToken: String,
        activeTokenStartOffset: Int,
        activeTokenLength: Int,
        isNewToken: Bool
    ) {
        self.tokens = tokens
        self.activeToken = activeToken
        self.activeTokenStartOffset = activeTokenStartOffset
        self.activeTokenLength = activeTokenLength
        self.isNewToken = isNewToken
    }

    /// Leading command name (skipping env assignments like `FOO=1` and wrappers like `sudo`).
    public var commandName: String? {
        effectiveTokens.first
    }

    /// Tokens after stripping leading `KEY=VALUE` environment assignments and `sudo`.
    public var effectiveTokens: [String] {
        var idx = 0
        while idx < tokens.count {
            let tok = tokens[idx]
            if isEnvAssignment(tok) {
                idx += 1
                continue
            }
            if tok == "sudo" || tok == "env" || tok == "command" || tok == "noglob" || tok == "time" {
                let isSudo = (tok == "sudo")
                let sudoValueFlags: Set<String> = ["-u", "-g", "-C", "-p", "-r", "-t", "-h", "-U", "-D", "-R", "-T", "--user", "--group"]
                idx += 1
                while idx < tokens.count && tokens[idx].hasPrefix("-") {
                    let flag = tokens[idx]
                    idx += 1
                    if isSudo && sudoValueFlags.contains(flag) && idx < tokens.count {
                        idx += 1
                    }
                }
                continue
            }
            break
        }
        return Array(tokens[idx...])
    }

    private func isEnvAssignment(_ token: String) -> Bool {
        guard let eq = token.firstIndex(of: "="), eq > token.startIndex else { return false }
        let name = token[..<eq]
        guard let first = name.first, first.isLetter || first == "_" else { return false }
        return name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    }
}

public struct CompletionRequest: Sendable, Equatable {
    public let rawLine: String
    public let cursorOffset: Int
    public let workingDirectory: String
    public let isRemote: Bool
    public let maxResults: Int

    public init(
        rawLine: String,
        cursorOffset: Int? = nil,
        workingDirectory: String,
        isRemote: Bool = false,
        maxResults: Int = 24
    ) {
        self.rawLine = rawLine
        self.cursorOffset = min(max(0, cursorOffset ?? rawLine.count), rawLine.count)
        self.workingDirectory = workingDirectory
        self.isRemote = isRemote
        self.maxResults = max(1, maxResults)
    }
}

public struct ShellEditState: Sendable, Equatable {
    public enum Phase: String, Sendable, Equatable {
        case prompt = "p"
        case executing = "e"
    }

    public let phase: Phase
    public let cursorOffset: Int
    public let buffer: String

    public init(phase: Phase, cursorOffset: Int, buffer: String) {
        self.phase = phase
        self.cursorOffset = cursorOffset
        self.buffer = buffer
    }
}
