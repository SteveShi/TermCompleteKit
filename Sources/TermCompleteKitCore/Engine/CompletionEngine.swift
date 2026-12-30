import Foundation

/// Combines the compiled Fig Spec SQLite database, native dynamic generators,
/// local/remote filesystem providers, shell history, and custom host providers.
public actor CompletionEngine {
    public let database: CompletionDatabase
    public let historyGenerator: ShellHistoryGenerator
    private var customProviders: [CustomCompletionProvider] = []
    private var remotePathProvider: RemotePathProvider?

    public init(
        database: CompletionDatabase = CompletionDatabase(),
        historyGenerator: ShellHistoryGenerator = ShellHistoryGenerator()
    ) {
        self.database = database
        self.historyGenerator = historyGenerator
    }

    public func setCustomProviders(_ providers: [CustomCompletionProvider]) {
        self.customProviders = providers
    }

    public func setRemotePathProvider(_ provider: RemotePathProvider?) {
        self.remotePathProvider = provider
    }

    public func complete(_ request: CompletionRequest) async -> [CompletionItem] {
        let segment = CommandLineParser.parse(line: request.rawLine, cursorOffset: request.cursorOffset)
        let effective = segment.effectiveTokens
        let activeToken = segment.activeToken

        // Empty line: do not spam completions unless user typed at least 1 character
        if effective.isEmpty && activeToken.isEmpty {
            return []
        }

        var collected: [CompletionItem] = []

        // 1. Completing the command name itself (first token, no trailing space yet)
        if effective.count == 1 && !segment.isNewToken {
            // If typing a relative/absolute path executable (`./script`, `/usr/bin/...`), complete paths
            if activeToken.contains("/") || activeToken.hasPrefix(".") || activeToken.hasPrefix("~") {
                collected.append(contentsOf: await pathCompletions(
                    activeToken: activeToken,
                    request: request,
                    foldersOnly: false
                ))
            } else {
                let specCommands = database.searchCommands(prefix: activeToken, limit: 80)
                for cmd in specCommands {
                    if let score = FuzzyMatcher.score(query: activeToken, candidate: cmd.name) {
                        collected.append(
                            CompletionItem(
                                id: "cmd:\(cmd.name)",
                                title: cmd.name,
                                insertText: cmd.name,
                                description: cmd.description,
                                kind: .command,
                                appendSpace: true,
                                score: score + 60
                            )
                        )
                    }
                }
                let historyMatches = await historyGenerator.match(prefix: activeToken, limit: 6)
                collected.append(contentsOf: historyMatches)
            }
        } else if let commandName = segment.commandName {
            // 2. Completing subcommands, options, or arguments for a known (or unknown) command
            let completedTokens = segment.isNewToken
                ? Array(effective.dropFirst())
                : Array(effective.dropFirst().dropLast())

            let specItems = await completeCommandArguments(
                commandName: commandName,
                precedingTokens: completedTokens,
                activeToken: activeToken,
                request: request
            )
            collected.append(contentsOf: specItems)

            // Fallback: if spec produced nothing or user is explicitly typing a path, complete files
            if collected.isEmpty || activeToken.contains("/") || activeToken.hasPrefix(".") || activeToken.hasPrefix("~") {
                let foldersOnly = commandName == "cd" || commandName == "pushd" || commandName == "rmdir"
                let paths = await pathCompletions(
                    activeToken: activeToken,
                    request: request,
                    foldersOnly: foldersOnly
                )
                collected.append(contentsOf: paths)
            }

            // Include strong full-line prefix history matches alongside subcommand/arg completions
            let trimmedLine = request.rawLine.trimmingCharacters(in: .whitespaces)
            if trimmedLine.count >= 3 {
                let historyMatches = await historyGenerator.match(prefix: trimmedLine, limit: 3)
                let prefixOnly = historyMatches.filter {
                    $0.insertText.lowercased().hasPrefix(trimmedLine.lowercased())
                }
                collected.append(contentsOf: prefixOnly)
            }
        }

        // 3. Custom app-injected providers (e.g. MacSSH Snippets & Saved SSH Connections)
        for provider in customProviders {
            let extra = await provider.completions(for: segment, request: request)
            collected.append(contentsOf: extra)
        }

        return deduplicateAndRank(collected, limit: request.maxResults)
    }

    private func completeCommandArguments(
        commandName: String,
        precedingTokens: [String],
        activeToken: String,
        request: CompletionRequest
    ) async -> [CompletionItem] {
        guard let command = database.lookupCommand(named: commandName) else {
            return []
        }

        // Walk down the subcommand tree using non-flag preceding tokens
        var currentSubPath = ""
        var activeSubcommand: SpecSubcommand? = nil
        var usedOptions = Set<String>()
        var pendingOptionExpectingArg: SpecOption? = nil
        var positionalArgCount = 0

        let rootOptions = database.options(for: command.id, subcommandPath: "")
        var currentOptions = rootOptions

        for token in precedingTokens {
            if pendingOptionExpectingArg != nil {
                pendingOptionExpectingArg = nil
                continue
            }
            if token.hasPrefix("-") {
                usedOptions.insert(token)
                if let matchedOpt = currentOptions.first(where: { $0.names.contains(token) }),
                   !matchedOpt.args.isEmpty {
                    pendingOptionExpectingArg = matchedOpt
                }
                continue
            }
            if let sub = database.lookupSubcommand(commandID: command.id, parentPath: currentSubPath, name: token) {
                currentSubPath = currentSubPath.isEmpty ? sub.name : "\(currentSubPath)/\(sub.name)"
                activeSubcommand = sub
                currentOptions = database.options(for: command.id, subcommandPath: currentSubPath)
                positionalArgCount = 0
            } else {
                positionalArgCount += 1
            }
        }

        var items: [CompletionItem] = []

        // A. Option argument completion (e.g. `git commit -m <msg>`, `ssh -i <file>`)
        if let opt = pendingOptionExpectingArg {
            items.append(contentsOf: await completeSpecArgs(
                opt.args,
                argIndex: 0,
                activeToken: activeToken,
                request: request
            ))
            if !items.isEmpty {
                return items
            }
        }

        // B. Option flag completion when typing `-...`
        let typingFlag = activeToken.hasPrefix("-")
        if typingFlag {
            for opt in currentOptions {
                if !opt.isRepeatable && opt.names.contains(where: { usedOptions.contains($0) }) {
                    continue
                }
                for name in opt.names {
                    guard let score = FuzzyMatcher.score(query: activeToken, candidate: name) else { continue }
                    let displayTitle = opt.names.count > 1 ? opt.names.joined(separator: ", ") : name
                    items.append(
                        CompletionItem(
                            id: "opt:\(currentSubPath):\(name)",
                            title: displayTitle,
                            insertText: name,
                            description: opt.description,
                            kind: .option,
                            appendSpace: true,
                            score: score + (name.hasPrefix("--") ? 10 : 5)
                        )
                    )
                }
            }
            return items
        }

        // C. Subcommands at current path
        let subcommands = database.subcommands(for: command.id, parentPath: currentSubPath)
        for sub in subcommands {
            if let score = FuzzyMatcher.score(query: activeToken, candidate: sub.name) {
                items.append(
                    CompletionItem(
                        id: "sub:\(currentSubPath):\(sub.name)",
                        title: sub.name,
                        insertText: sub.name,
                        description: sub.description,
                        kind: .subcommand,
                        appendSpace: true,
                        score: score + 70
                    )
                )
            }
        }

        // D. Positional arguments for current subcommand or root command
        let activeArgs = activeSubcommand?.args ?? database.commandArgs(for: command.id)
        if !activeArgs.isEmpty {
            items.append(contentsOf: await completeSpecArgs(
                activeArgs,
                argIndex: positionalArgCount,
                activeToken: activeToken,
                request: request
            ))
        }

        // E. Also offer top options when subcommands are empty and user hasn't typed `-` yet
        if subcommands.isEmpty && items.isEmpty && activeToken.isEmpty {
            for opt in currentOptions.prefix(16) {
                guard let primary = opt.names.last else { continue }
                if !opt.isRepeatable && opt.names.contains(where: { usedOptions.contains($0) }) { continue }
                let displayTitle = opt.names.count > 1 ? opt.names.joined(separator: ", ") : primary
                items.append(
                    CompletionItem(
                        id: "opt:\(currentSubPath):\(primary)",
                        title: displayTitle,
                        insertText: primary,
                        description: opt.description,
                        kind: .option,
                        appendSpace: true,
                        score: 90
                    )
                )
            }
        }

        return items
    }

    private func completeSpecArgs(
        _ args: [SpecArg],
        argIndex: Int,
        activeToken: String,
        request: CompletionRequest
    ) async -> [CompletionItem] {
        guard !args.isEmpty else { return [] }
        let specArg: SpecArg
        if argIndex < args.count {
            specArg = args[argIndex]
        } else if let last = args.last, last.isVariadic {
            specArg = last
        } else {
            return []
        }

        var items: [CompletionItem] = []

        for suggestion in specArg.suggestions {
            if let score = FuzzyMatcher.score(query: activeToken, candidate: suggestion.name) {
                items.append(
                    CompletionItem(
                        id: "arg:\(suggestion.name)",
                        title: suggestion.name,
                        insertText: suggestion.name,
                        description: suggestion.description.isEmpty ? specArg.description : suggestion.description,
                        kind: .argument,
                        appendSpace: true,
                        score: score + 50
                    )
                )
            }
        }

        for gen in specArg.generators {
            if gen == "filepaths" {
                items.append(contentsOf: await pathCompletions(
                    activeToken: activeToken,
                    request: request,
                    foldersOnly: false
                ))
            } else if gen == "folders" {
                items.append(contentsOf: await pathCompletions(
                    activeToken: activeToken,
                    request: request,
                    foldersOnly: true
                ))
            } else if gen == "history" {
                items.append(contentsOf: await historyGenerator.match(prefix: activeToken, limit: 8))
            } else {
                items.append(contentsOf: await NativeCLIGenerator.generate(
                    kind: gen,
                    activeToken: activeToken,
                    workingDirectory: request.workingDirectory,
                    isRemote: request.isRemote
                ))
            }
        }

        return items
    }

    private func pathCompletions(
        activeToken: String,
        request: CompletionRequest,
        foldersOnly: Bool
    ) async -> [CompletionItem] {
        if request.isRemote {
            guard let remotePathProvider else { return [] }
            return await LocalFileGenerator.completeRemote(
                activeToken: activeToken,
                workingDirectory: request.workingDirectory,
                foldersOnly: foldersOnly,
                provider: remotePathProvider,
                limit: request.maxResults
            )
        } else {
            return LocalFileGenerator.complete(
                activeToken: activeToken,
                workingDirectory: request.workingDirectory,
                foldersOnly: foldersOnly,
                limit: request.maxResults
            )
        }
    }

    private func deduplicateAndRank(_ items: [CompletionItem], limit: Int) -> [CompletionItem] {
        var bestByInsert: [String: CompletionItem] = [:]
        for item in items {
            let key = "\(item.kind == .history ? "h:" : "c:")\(item.insertText)"
            if let existing = bestByInsert[key] {
                if item.score > existing.score {
                    bestByInsert[key] = item
                }
            } else {
                bestByInsert[key] = item
            }
        }
        return bestByInsert.values
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
            .prefix(limit)
            .map { $0 }
    }
}
