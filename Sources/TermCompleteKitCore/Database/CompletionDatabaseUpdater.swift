import Foundation

public struct CompletionDatabaseUpdateResult: Sendable, Equatable {
    public let updated: Bool
    public let previousVersion: String
    public let currentVersion: String
    public let commandCount: Int
}

public actor CompletionDatabaseUpdater {
    public static let defaultManifestURL = URL(
        string: "https://github.com/SteveShi/TermCompleteKit/releases/download/specs-latest/completions-manifest.json"
    )!

    private let database: CompletionDatabase
    private let session: URLSession

    public init(database: CompletionDatabase, session: URLSession = .shared) {
        self.database = database
        self.session = session
    }

    /// Checks remote manifest, downloads and verifies SHA-256 of gzip + uncompressed SQLite,
    /// validates schema & SQLite integrity, and atomically installs the updated database.
    public func checkAndUpdate(
        manifestURL: URL = CompletionDatabaseUpdater.defaultManifestURL,
        force: Bool = false
    ) async throws -> CompletionDatabaseUpdateResult {
        let currentMeta = database.metadata()
        let previousVersion = currentMeta?.specVersion ?? "unknown"

        let (manifestData, response) = try await session.data(from: manifestURL)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw CompletionDatabaseError.networkError("HTTP \(http.statusCode) fetching manifest")
        }

        let manifest = try JSONDecoder().decode(CompletionDatabaseManifest.self, from: manifestData)
        guard manifest.schemaVersion == CompletionDatabase.supportedSchemaVersion else {
            throw CompletionDatabaseError.incompatibleSchema(
                expected: CompletionDatabase.supportedSchemaVersion,
                actual: manifest.schemaVersion
            )
        }

        if !force, manifest.version == previousVersion {
            return CompletionDatabaseUpdateResult(
                updated: false,
                previousVersion: previousVersion,
                currentVersion: previousVersion,
                commandCount: currentMeta?.commandCount ?? manifest.commandCount
            )
        }

        guard let assetURL = URL(string: manifest.assetURL),
              assetURL.scheme == "https" || assetURL.scheme == "file" else {
            throw CompletionDatabaseError.networkError("Invalid asset URL: \(manifest.assetURL)")
        }

        let (downloadedURL, assetResp) = try await session.download(from: assetURL)
        defer { try? FileManager.default.removeItem(at: downloadedURL) }

        if let http = assetResp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw CompletionDatabaseError.networkError("HTTP \(http.statusCode) downloading specs")
        }

        try installVerifiedArchive(
            gzipFileURL: downloadedURL,
            expectedGzipSha256: manifest.gzipSha256,
            expectedSQLiteSha256: manifest.sqliteSha256
        )

        let updatedMeta = database.metadata()
        return CompletionDatabaseUpdateResult(
            updated: true,
            previousVersion: previousVersion,
            currentVersion: updatedMeta?.specVersion ?? manifest.version,
            commandCount: updatedMeta?.commandCount ?? manifest.commandCount
        )
    }

    /// Installs a local gzipped SQLite archive after verifying both gzip and extracted SHA-256 checksums.
    public func installVerifiedArchive(
        gzipFileURL: URL,
        expectedGzipSha256: String,
        expectedSQLiteSha256: String
    ) throws {
        let actualGzipSha = try CompletionDatabase.sha256Hex(of: gzipFileURL)
        guard actualGzipSha.lowercased() == expectedGzipSha256.lowercased() else {
            throw CompletionDatabaseError.checksumMismatch(expected: expectedGzipSha256, actual: actualGzipSha)
        }

        let destinationDir = database.userUpdatedDatabaseURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: destinationDir, withIntermediateDirectories: true)

        let stagedSQLiteURL = destinationDir.appendingPathComponent(".staged-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: stagedSQLiteURL) }

        try CompletionDatabase.decompressGzip(from: gzipFileURL, to: stagedSQLiteURL)

        let actualSQLiteSha = try CompletionDatabase.sha256Hex(of: stagedSQLiteURL)
        guard actualSQLiteSha.lowercased() == expectedSQLiteSha256.lowercased() else {
            throw CompletionDatabaseError.checksumMismatch(expected: expectedSQLiteSha256, actual: actualSQLiteSha)
        }

        _ = try CompletionDatabase.validateDatabaseFile(at: stagedSQLiteURL)

        let targetURL = database.userUpdatedDatabaseURL
        if FileManager.default.fileExists(atPath: targetURL.path) {
            _ = try FileManager.default.replaceItemAt(targetURL, withItemAt: stagedSQLiteURL)
        } else {
            try FileManager.default.moveItem(at: stagedSQLiteURL, to: targetURL)
        }

        try database.reload()
    }
}
