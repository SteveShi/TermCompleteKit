import CryptoKit
import Foundation
import SQLite3
import zlib

public enum CompletionDatabaseError: Error, LocalizedError, Sendable {
    case bundledResourceMissing
    case decompressionFailed
    case openFailed(String)
    case corruptDatabase(String)
    case incompatibleSchema(expected: Int, actual: Int)
    case checksumMismatch(expected: String, actual: String)
    case networkError(String)

    public var errorDescription: String? {
        switch self {
        case .bundledResourceMissing:
            "Bundled completion database resource is missing."
        case .decompressionFailed:
            "Failed to decompress gzipped completion database."
        case .openFailed(let msg):
            "Failed to open SQLite completion database: \(msg)"
        case .corruptDatabase(let msg):
            "Completion database failed integrity validation: \(msg)"
        case .incompatibleSchema(let expected, let actual):
            "Incompatible completion database schema (expected \(expected), got \(actual))."
        case .checksumMismatch(let expected, let actual):
            "SHA-256 checksum mismatch (expected \(expected), got \(actual))."
        case .networkError(let msg):
            "Failed to download completion database update: \(msg)"
        }
    }
}

/// Thread-safe read-only wrapper around the compiled SQLite completion database.
/// Loads user-updated databases first and falls back transparently to the bundled baseline.
public final class CompletionDatabase: @unchecked Sendable {
    public static let supportedSchemaVersion = 1

    private let lock = NSLock()
    private var db: OpaquePointer?
    private var activePath: URL?
    private var isUserUpdatedDB: Bool = false
    private var hasAttemptedOpen: Bool = false
    private let storageDirectory: URL
    private let decoder = JSONDecoder()

    public init(storageDirectory: URL? = nil, deferOpening: Bool = false) {
        if let storageDirectory {
            self.storageDirectory = storageDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            self.storageDirectory = appSupport.appendingPathComponent("TermCompleteKit", isDirectory: true)
        }
        if !deferOpening {
            hasAttemptedOpen = true
            try? openBestAvailableDatabase()
        }
    }

    /// Ensures the database is opened lazily if initialized with `deferOpening: true`.
    public func ensureOpen() {
        lock.lock()
        let needsOpen = (db == nil && !hasAttemptedOpen)
        if needsOpen {
            hasAttemptedOpen = true
        }
        lock.unlock()
        if needsOpen {
            try? openBestAvailableDatabase()
        }
    }

    /// Convenience initializer for direct testing against a specific `.sqlite` file.
    public init(directSQLiteURL: URL) throws {
        self.storageDirectory = directSQLiteURL.deletingLastPathComponent()
        try openSQLite(at: directSQLiteURL, isUserUpdated: false)
    }

    deinit {
        lock.lock()
        if let db {
            sqlite3_close(db)
        }
        lock.unlock()
    }

    public var userUpdatedDatabaseURL: URL {
        storageDirectory.appendingPathComponent("completions-updated.sqlite")
    }

    public var bundledCacheDatabaseURL: URL {
        storageDirectory.appendingPathComponent("completions-bundled-v\(Self.supportedSchemaVersion).sqlite")
    }

    public func reload() throws {
        try openBestAvailableDatabase()
    }

    public func openBestAvailableDatabase() throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: userUpdatedDatabaseURL.path) {
            do {
                try openSQLite(at: userUpdatedDatabaseURL, isUserUpdated: true, requireFullValidation: true)
                return
            } catch {
                // Corrupt or incompatible user DB: remove it and fall back cleanly to bundled baseline.
                try? fm.removeItem(at: userUpdatedDatabaseURL)
            }
        }

        let (bundledURL, alreadyValidated) = try materializeBundledDatabase()
        try openSQLite(at: bundledURL, isUserUpdated: false, requireFullValidation: !alreadyValidated)
    }

    public func metadata() -> CompletionDatabaseMetadata? {
        ensureOpen()
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return nil }

        var dict: [String: String] = [:]
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT key, value FROM metadata", -1, &stmt, nil) == SQLITE_OK else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let kPtr = sqlite3_column_text(stmt, 0), let vPtr = sqlite3_column_text(stmt, 1) {
                dict[String(cString: kPtr)] = String(cString: vPtr)
            }
        }
        return CompletionDatabaseMetadata(
            schemaVersion: Int(dict["schema_version"] ?? "") ?? Self.supportedSchemaVersion,
            specVersion: dict["spec_version"] ?? "unknown",
            sourceRepo: dict["source_repo"] ?? "withfig/autocomplete",
            commandCount: Int(dict["command_count"] ?? "") ?? 0,
            subcommandCount: Int(dict["subcommand_count"] ?? "") ?? 0,
            optionCount: Int(dict["option_count"] ?? "") ?? 0,
            builtAt: dict["built_at"] ?? "",
            isUserUpdated: isUserUpdatedDB
        )
    }

    public func lookupCommand(named name: String) -> SpecCommand? {
        ensureOpen()
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return nil }

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT id, name, description FROM commands WHERE name = ? LIMIT 1", -1, &stmt, nil) == SQLITE_OK else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, name, -1, Self.sqliteTransient)

        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        let id = sqlite3_column_int64(stmt, 0)
        let cmdName = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? name
        let desc = sqlite3_column_text(stmt, 2).map { String(cString: $0) } ?? ""
        return SpecCommand(id: id, name: cmdName, description: desc)
    }

    public func searchCommands(prefix: String, limit: Int = 80) -> [SpecCommand] {
        ensureOpen()
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [] }

        let sql: String
        let queryParam: String
        if prefix.isEmpty {
            sql = "SELECT id, name, description FROM commands ORDER BY name ASC LIMIT ?"
            queryParam = ""
        } else {
            sql = "SELECT id, name, description FROM commands WHERE name LIKE ? ORDER BY CASE WHEN name LIKE ? THEN 0 ELSE 1 END, length(name), name ASC LIMIT ?"
            queryParam = prefix
        }

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }

        if prefix.isEmpty {
            sqlite3_bind_int(stmt, 1, Int32(limit))
        } else {
            let escaped = escapeLike(queryParam)
            sqlite3_bind_text(stmt, 1, "%\(escaped)%", -1, Self.sqliteTransient)
            sqlite3_bind_text(stmt, 2, "\(escaped)%", -1, Self.sqliteTransient)
            sqlite3_bind_int(stmt, 3, Int32(limit))
        }

        var results: [SpecCommand] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = sqlite3_column_int64(stmt, 0)
            let name = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
            let desc = sqlite3_column_text(stmt, 2).map { String(cString: $0) } ?? ""
            results.append(SpecCommand(id: id, name: name, description: desc))
        }
        return results
    }

    public func commandArgs(for commandID: Int64) -> [SpecArg] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [] }

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT args_json FROM command_args WHERE command_id = ? LIMIT 1", -1, &stmt, nil) == SQLITE_OK else {
            return []
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, commandID)

        guard sqlite3_step(stmt) == SQLITE_ROW,
              let ptr = sqlite3_column_text(stmt, 0) else {
            return []
        }
        return decodeArgs(String(cString: ptr))
    }

    public func subcommands(for commandID: Int64, parentPath: String) -> [SpecSubcommand] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [] }

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(
            db,
            "SELECT name, description, args_json FROM subcommands WHERE command_id = ? AND parent_path = ? ORDER BY name ASC",
            -1,
            &stmt,
            nil
        ) == SQLITE_OK else {
            return []
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, commandID)
        sqlite3_bind_text(stmt, 2, parentPath, -1, Self.sqliteTransient)

        var results: [SpecSubcommand] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let name = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? ""
            let desc = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
            let argsJson = sqlite3_column_text(stmt, 2).map { String(cString: $0) }
            results.append(SpecSubcommand(name: name, description: desc, args: decodeArgs(argsJson)))
        }
        return results
    }

    public func lookupSubcommand(commandID: Int64, parentPath: String, name: String) -> SpecSubcommand? {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return nil }

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(
            db,
            "SELECT name, description, args_json FROM subcommands WHERE command_id = ? AND parent_path = ? AND name = ? LIMIT 1",
            -1,
            &stmt,
            nil
        ) == SQLITE_OK else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, commandID)
        sqlite3_bind_text(stmt, 2, parentPath, -1, Self.sqliteTransient)
        sqlite3_bind_text(stmt, 3, name, -1, Self.sqliteTransient)

        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        let subName = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? name
        let desc = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
        let argsJson = sqlite3_column_text(stmt, 2).map { String(cString: $0) }
        return SpecSubcommand(name: subName, description: desc, args: decodeArgs(argsJson))
    }

    public func options(for commandID: Int64, subcommandPath: String) -> [SpecOption] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [] }

        var ancestorPaths: [String] = []
        if !subcommandPath.isEmpty {
            ancestorPaths.append("")
            let parts = subcommandPath.split(separator: "/")
            if parts.count > 1 {
                var running = ""
                for part in parts.dropLast() {
                    running = running.isEmpty ? String(part) : "\(running)/\(part)"
                    ancestorPaths.append(running)
                }
            }
        }

        let sql: String
        if ancestorPaths.isEmpty {
            sql = "SELECT names_json, description, args_json, is_repeatable, is_persistent FROM options WHERE command_id = ? AND subcommand_path = ?"
        } else {
            let placeholders = ancestorPaths.map { _ in "?" }.joined(separator: ", ")
            sql = "SELECT names_json, description, args_json, is_repeatable, is_persistent FROM options WHERE command_id = ? AND (subcommand_path = ? OR (is_persistent = 1 AND subcommand_path IN (\(placeholders))))"
        }

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_int64(stmt, 1, commandID)
        sqlite3_bind_text(stmt, 2, subcommandPath, -1, Self.sqliteTransient)
        for (idx, ancestor) in ancestorPaths.enumerated() {
            sqlite3_bind_text(stmt, Int32(3 + idx), ancestor, -1, Self.sqliteTransient)
        }

        var results: [SpecOption] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let namesPtr = sqlite3_column_text(stmt, 0) else { continue }
            let namesStr = String(cString: namesPtr)
            let names = (try? decoder.decode([String].self, from: Data(namesStr.utf8))) ?? []
            if names.isEmpty { continue }
            let desc = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
            let argsJson = sqlite3_column_text(stmt, 2).map { String(cString: $0) }
            let repeatable = sqlite3_column_int(stmt, 3) != 0
            let persistent = sqlite3_column_int(stmt, 4) != 0
            results.append(SpecOption(
                names: names,
                description: desc,
                args: decodeArgs(argsJson),
                isRepeatable: repeatable,
                isPersistent: persistent
            ))
        }
        return results
    }

    // MARK: - Internal Helpers

    public static func validateDatabaseFile(at url: URL) throws -> CompletionDatabaseMetadata {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db = handle else {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            if let handle { sqlite3_close(handle) }
            throw CompletionDatabaseError.openFailed(msg)
        }
        defer { sqlite3_close(db) }

        var checkStmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA quick_check(1)", -1, &checkStmt, nil) == SQLITE_OK else {
            throw CompletionDatabaseError.corruptDatabase("unable to prepare quick_check")
        }
        defer { sqlite3_finalize(checkStmt) }
        guard sqlite3_step(checkStmt) == SQLITE_ROW,
              let resultPtr = sqlite3_column_text(checkStmt, 0),
              String(cString: resultPtr) == "ok" else {
            throw CompletionDatabaseError.corruptDatabase("PRAGMA quick_check failed")
        }

        var metaStmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT key, value FROM metadata", -1, &metaStmt, nil) == SQLITE_OK else {
            throw CompletionDatabaseError.corruptDatabase("missing metadata table")
        }
        defer { sqlite3_finalize(metaStmt) }

        var dict: [String: String] = [:]
        while sqlite3_step(metaStmt) == SQLITE_ROW {
            if let k = sqlite3_column_text(metaStmt, 0), let v = sqlite3_column_text(metaStmt, 1) {
                dict[String(cString: k)] = String(cString: v)
            }
        }

        let schema = Int(dict["schema_version"] ?? "") ?? 0
        guard schema == supportedSchemaVersion else {
            throw CompletionDatabaseError.incompatibleSchema(expected: supportedSchemaVersion, actual: schema)
        }

        return CompletionDatabaseMetadata(
            schemaVersion: schema,
            specVersion: dict["spec_version"] ?? "unknown",
            sourceRepo: dict["source_repo"] ?? "withfig/autocomplete",
            commandCount: Int(dict["command_count"] ?? "") ?? 0,
            subcommandCount: Int(dict["subcommand_count"] ?? "") ?? 0,
            optionCount: Int(dict["option_count"] ?? "") ?? 0,
            builtAt: dict["built_at"] ?? "",
            isUserUpdated: false
        )
    }

    public static func decompressGzip(from sourceURL: URL, to destinationURL: URL) throws {
        guard let gzFile = gzopen(sourceURL.path, "rb") else {
            throw CompletionDatabaseError.decompressionFailed
        }
        defer { gzclose(gzFile) }

        let tempURL = destinationURL.deletingLastPathComponent()
            .appendingPathComponent(".tmp-\(UUID().uuidString).sqlite")
        FileManager.default.createFile(atPath: tempURL.path, contents: nil)
        guard let outHandle = try? FileHandle(forWritingTo: tempURL) else {
            try? FileManager.default.removeItem(at: tempURL)
            throw CompletionDatabaseError.decompressionFailed
        }

        let chunkSize = 64 * 1024
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        var succeeded = true

        while true {
            let bytesRead = buffer.withUnsafeMutableBytes { rawBuf -> Int32 in
                guard let base = rawBuf.baseAddress else { return -1 }
                return gzread(gzFile, base, UInt32(chunkSize))
            }
            if bytesRead > 0 {
                outHandle.write(Data(buffer[0..<Int(bytesRead)]))
            } else if bytesRead == 0 {
                break
            } else {
                succeeded = false
                break
            }
        }
        try? outHandle.close()

        guard succeeded else {
            try? FileManager.default.removeItem(at: tempURL)
            throw CompletionDatabaseError.decompressionFailed
        }

        if FileManager.default.fileExists(atPath: destinationURL.path) {
            _ = try FileManager.default.replaceItemAt(destinationURL, withItemAt: tempURL)
        } else {
            try FileManager.default.moveItem(at: tempURL, to: destinationURL)
        }
    }

    public static func sha256Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while autoreleasepool(invoking: {
            let chunk = handle.readData(ofLength: 64 * 1024)
            guard !chunk.isEmpty else { return false }
            hasher.update(data: chunk)
            return true
        }) {}
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func materializeBundledDatabase() throws -> (url: URL, alreadyValidated: Bool) {
        guard let gzURL = Bundle.module.url(forResource: "completions.sqlite", withExtension: "gz") else {
            throw CompletionDatabaseError.bundledResourceMissing
        }
        try FileManager.default.createDirectory(at: storageDirectory, withIntermediateDirectories: true)

        let bundledHash = (try? Self.sha256Hex(of: gzURL)) ?? "baseline"
        let stampURL = storageDirectory.appendingPathComponent(".bundled-sha256")
        let cachedStamp = (try? String(contentsOf: stampURL, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)

        if FileManager.default.fileExists(atPath: bundledCacheDatabaseURL.path),
           cachedStamp == bundledHash {
            if Self.quickVerifySchema(at: bundledCacheDatabaseURL) {
                return (bundledCacheDatabaseURL, true)
            }
        }

        try Self.decompressGzip(from: gzURL, to: bundledCacheDatabaseURL)
        _ = try Self.validateDatabaseFile(at: bundledCacheDatabaseURL)
        try? bundledHash.write(to: stampURL, atomically: true, encoding: .utf8)
        return (bundledCacheDatabaseURL, true)
    }

    private static func quickVerifySchema(at url: URL) -> Bool {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db = handle else {
            if let handle { sqlite3_close(handle) }
            return false
        }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT value FROM metadata WHERE key = 'schema_version' LIMIT 1", -1, &stmt, nil) == SQLITE_OK else {
            return false
        }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW,
              let ptr = sqlite3_column_text(stmt, 0),
              Int(String(cString: ptr)) == supportedSchemaVersion else {
            return false
        }
        return true
    }

    private func openSQLite(at url: URL, isUserUpdated: Bool, requireFullValidation: Bool = true) throws {
        if requireFullValidation {
            _ = try Self.validateDatabaseFile(at: url)
        }
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(url.path, &handle, flags, nil) == SQLITE_OK, let opened = handle else {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            if let handle { sqlite3_close(handle) }
            throw CompletionDatabaseError.openFailed(msg)
        }

        lock.lock()
        if let existing = db {
            sqlite3_close(existing)
        }
        db = opened
        activePath = url
        isUserUpdatedDB = isUserUpdated
        hasAttemptedOpen = true
        lock.unlock()
    }

    private func decodeArgs(_ json: String?) -> [SpecArg] {
        guard let json, !json.isEmpty else { return [] }
        return (try? decoder.decode([SpecArg].self, from: Data(json.utf8))) ?? []
    }

    private func escapeLike(_ input: String) -> String {
        input.replacingOccurrences(of: "%", with: "").replacingOccurrences(of: "_", with: "")
    }

    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
}
