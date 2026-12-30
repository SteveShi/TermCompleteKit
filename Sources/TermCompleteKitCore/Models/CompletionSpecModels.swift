import Foundation

public struct SpecArgSuggestion: Sendable, Codable, Equatable {
    public let name: String
    public let description: String

    public init(name: String, description: String = "") {
        self.name = name
        self.description = description
    }
}

public struct SpecArg: Sendable, Codable, Equatable {
    public let name: String
    public let description: String
    public let isOptional: Bool
    public let isVariadic: Bool
    public let generators: [String]
    public let suggestions: [SpecArgSuggestion]

    public init(
        name: String = "",
        description: String = "",
        isOptional: Bool = false,
        isVariadic: Bool = false,
        generators: [String] = [],
        suggestions: [SpecArgSuggestion] = []
    ) {
        self.name = name
        self.description = description
        self.isOptional = isOptional
        self.isVariadic = isVariadic
        self.generators = generators
        self.suggestions = suggestions
    }
}

public struct SpecCommand: Sendable, Equatable {
    public let id: Int64
    public let name: String
    public let description: String

    public init(id: Int64, name: String, description: String) {
        self.id = id
        self.name = name
        self.description = description
    }
}

public struct SpecSubcommand: Sendable, Equatable {
    public let name: String
    public let description: String
    public let args: [SpecArg]

    public init(name: String, description: String, args: [SpecArg] = []) {
        self.name = name
        self.description = description
        self.args = args
    }
}

public struct SpecOption: Sendable, Equatable {
    public let names: [String]
    public let description: String
    public let args: [SpecArg]
    public let isRepeatable: Bool
    public let isPersistent: Bool

    public init(
        names: [String],
        description: String,
        args: [SpecArg] = [],
        isRepeatable: Bool = false,
        isPersistent: Bool = false
    ) {
        self.names = names
        self.description = description
        self.args = args
        self.isRepeatable = isRepeatable
        self.isPersistent = isPersistent
    }
}

public struct CompletionDatabaseMetadata: Sendable, Equatable {
    public let schemaVersion: Int
    public let specVersion: String
    public let sourceRepo: String
    public let commandCount: Int
    public let subcommandCount: Int
    public let optionCount: Int
    public let builtAt: String
    public let isUserUpdated: Bool

    public init(
        schemaVersion: Int,
        specVersion: String,
        sourceRepo: String,
        commandCount: Int,
        subcommandCount: Int,
        optionCount: Int,
        builtAt: String,
        isUserUpdated: Bool
    ) {
        self.schemaVersion = schemaVersion
        self.specVersion = specVersion
        self.sourceRepo = sourceRepo
        self.commandCount = commandCount
        self.subcommandCount = subcommandCount
        self.optionCount = optionCount
        self.builtAt = builtAt
        self.isUserUpdated = isUserUpdated
    }
}

public struct CompletionDatabaseManifest: Sendable, Codable, Equatable {
    public let schemaVersion: Int
    public let version: String
    public let sourceRepo: String
    public let commandCount: Int
    public let subcommandCount: Int
    public let optionCount: Int
    public let builtAt: String
    public let assetURL: String
    public let gzipSha256: String
    public let sqliteSha256: String
    public let gzipBytes: Int
    public let sqliteBytes: Int
}
