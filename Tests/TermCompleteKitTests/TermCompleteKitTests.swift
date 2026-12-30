import AppKit
import Foundation
import Testing
@testable import TermCompleteKit
@testable import TermCompleteKitCore
@testable import TermCompleteKitUI

@Suite("TermCompleteKit Integration Tests")
struct TermCompleteKitTests {
    @Test("CommandLineParser handles quotes, pipes, env prefixes, and mid-line cursors")
    func parsesComplexCommandLines() {
        let piped = CommandLineParser.parse(line: "cat foo.txt | grep -i")
        #expect(piped.commandName == "grep")
        #expect(piped.activeToken == "-i")
        #expect(!piped.isNewToken)

        let envAndSudo = CommandLineParser.parse(line: "NODE_ENV=prod sudo -u root git check")
        #expect(envAndSudo.commandName == "git")
        #expect(envAndSudo.effectiveTokens == ["git", "check"])
        #expect(envAndSudo.activeToken == "check")

        let trailingSpace = CommandLineParser.parse(line: "git checkout ")
        #expect(trailingSpace.commandName == "git")
        #expect(trailingSpace.effectiveTokens == ["git", "checkout"])
        #expect(trailingSpace.activeToken == "")
        #expect(trailingSpace.isNewToken)

        let midLine = CommandLineParser.parse(line: "git ch main", cursorOffset: 6)
        #expect(midLine.effectiveTokens == ["git", "ch"])
        #expect(midLine.activeToken == "ch")
    }

    @Test("OSC 7502 parser decodes prompt and executing states including semicolons")
    func parsesOSC7502Payloads() {
        let prompt = CommandLineParser.parseShellEditState(payload: "p;14;echo a; git st")
        #expect(prompt == ShellEditState(phase: .prompt, cursorOffset: 14, buffer: "echo a; git st"))

        let exec = CommandLineParser.parseShellEditState(payload: "e;0;")
        #expect(exec == ShellEditState(phase: .executing, cursorOffset: 0, buffer: ""))

        #expect(CommandLineParser.parseShellEditState(payload: "invalid") == nil)
    }

    @Test("Remote prompt extractor strips prompts and rejects password prompts")
    func extractsRemoteCommandLines() {
        let zshLine = "steve@server:~/app$ git check"
        let extracted = CommandLineParser.extractRemoteCommandLine(from: zshLine, cursorColumn: zshLine.count)
        #expect(extracted?.line == "git check")
        #expect(extracted?.cursorOffset == 9)

        let rootPrompt = "root@prod:/etc# systemctl res"
        let rootExtracted = CommandLineParser.extractRemoteCommandLine(from: rootPrompt, cursorColumn: rootPrompt.count)
        #expect(rootExtracted?.line == "systemctl res")

        #expect(CommandLineParser.extractRemoteCommandLine(from: "Password: ", cursorColumn: 10) == nil)
        #expect(CommandLineParser.extractRemoteCommandLine(from: "Enter passphrase for key: ", cursorColumn: 26) == nil)
    }

    @Test("Bundled Fig Spec SQLite database loads 600+ commands and serves git/docker/ls specs")
    func queriesBundledFigDatabase() async throws {
        let tempStorage = FileManager.default.temporaryDirectory
            .appendingPathComponent("tck-db-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempStorage) }

        let db = CompletionDatabase(storageDirectory: tempStorage)
        let meta = try #require(db.metadata())
        #expect(meta.schemaVersion == 1)
        #expect(meta.commandCount >= 600)
        #expect(meta.subcommandCount >= 10_000)
        #expect(!meta.isUserUpdated)

        let engine = CompletionEngine(database: db)

        let gitSubs = await engine.complete(CompletionRequest(rawLine: "git che", workingDirectory: tempStorage.path))
        #expect(gitSubs.contains { $0.insertText == "checkout" && $0.kind == .subcommand })

        let lsFlags = await engine.complete(CompletionRequest(rawLine: "ls -", workingDirectory: tempStorage.path))
        #expect(lsFlags.contains { $0.insertText == "-a" && $0.kind == .option })

        let dockerSubs = await engine.complete(CompletionRequest(rawLine: "docker ", workingDirectory: tempStorage.path))
        #expect(dockerSubs.contains { $0.insertText == "compose" || $0.insertText == "build" || $0.insertText == "exec" })

        let dockerRun = await engine.complete(CompletionRequest(rawLine: "docker r", workingDirectory: tempStorage.path))
        #expect(dockerRun.contains { $0.insertText == "run" && $0.kind == .subcommand })
    }

    @Test("LocalFileGenerator and NativeCLIGenerator work on real files")
    func generatesLocalFilesAndProjectTargets() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tck-gen-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        try FileManager.default.createDirectory(
            at: tempDir.appendingPathComponent("My Folder", isDirectory: true),
            withIntermediateDirectories: true
        )
        try Data("{}".utf8).write(to: tempDir.appendingPathComponent("alpha.txt"))
        try Data("{}".utf8).write(to: tempDir.appendingPathComponent(".secret"))
        try Data(#"{"scripts":{"build":"vite build","test":"vitest"}}"#.utf8)
            .write(to: tempDir.appendingPathComponent("package.json"))
        try Data("build:\n\techo hi\nclean:\n\trm -rf out\n".utf8)
            .write(to: tempDir.appendingPathComponent("Makefile"))
        try Data("Host prod-web\n  HostName 10.0.0.1\nHost *\n  User root\n".utf8)
            .write(to: tempDir.appendingPathComponent("ssh_config"))

        let files = LocalFileGenerator.complete(activeToken: "", workingDirectory: tempDir.path, foldersOnly: false)
        #expect(files.contains { $0.title == "My Folder/" && $0.insertText == "'My Folder/'" })
        #expect(files.contains { $0.title == "alpha.txt" })
        #expect(!files.contains { $0.title == ".secret" })

        let hidden = LocalFileGenerator.complete(activeToken: ".", workingDirectory: tempDir.path, foldersOnly: false)
        #expect(hidden.contains { $0.title == ".secret" })

        let foldersOnly = LocalFileGenerator.complete(activeToken: "", workingDirectory: tempDir.path, foldersOnly: true)
        #expect(foldersOnly.allSatisfy { $0.kind == .folder })

        let npmScripts = NativeCLIGenerator.packageJSONScripts(workingDirectory: tempDir.path, query: "b")
        #expect(npmScripts.contains { $0.insertText == "build" })

        let makeTargets = NativeCLIGenerator.makefileTargets(workingDirectory: tempDir.path, query: "c")
        #expect(makeTargets.contains { $0.insertText == "clean" })

        let sshHosts = NativeCLIGenerator.sshConfigHosts(
            query: "prod",
            configURL: tempDir.appendingPathComponent("ssh_config")
        )
        #expect(sshHosts.map(\.insertText) == ["prod-web"])
    }

    @Test("Database updater enforces SHA-256 checksums and corrupt user DB falls back to baseline")
    func enforcesChecksumsAndFallback() async throws {
        let tempStorage = FileManager.default.temporaryDirectory
            .appendingPathComponent("tck-upd-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempStorage, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempStorage) }

        // Plant a corrupt user-updated database before initialization
        let corruptUserDB = tempStorage.appendingPathComponent("completions-updated.sqlite")
        try Data("not a valid sqlite file".utf8).write(to: corruptUserDB)

        let db = CompletionDatabase(storageDirectory: tempStorage)
        let meta = try #require(db.metadata())
        #expect(!meta.isUserUpdated)
        #expect(meta.commandCount >= 600)

        // Verify SHA-256 mismatch rejection
        let updater = CompletionDatabaseUpdater(database: db)
        let bundledGz = try #require(Bundle.module.url(forResource: "completions.sqlite", withExtension: "gz"))
        do {
            try await updater.installVerifiedArchive(
                gzipFileURL: bundledGz,
                expectedGzipSha256: "0000000000000000000000000000000000000000000000000000000000000000",
                expectedSQLiteSha256: "0000000000000000000000000000000000000000000000000000000000000000"
            )
            Issue.record("Expected checksum mismatch error")
        } catch let error as CompletionDatabaseError {
            if case .checksumMismatch = error {
                // expected
            } else {
                Issue.record("Unexpected error: \(error)")
            }
        }
    }

    @Test("ShellIntegrationScripts materializes zsh/bash/fish hooks and preserves ORIG_ZDOTDIR")
    func materializesShellIntegrationScripts() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tck-hook-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let overrides = ShellIntegrationScripts.prepareEnvironmentOverrides(
            baseEnvironment: ["SHELL": "/bin/zsh", "ZDOTDIR": "/Users/test/.config/zsh"],
            directory: tempDir
        )

        #expect(overrides["TERMCOMPLETEKIT_ORIG_ZDOTDIR"] == "/Users/test/.config/zsh")
        #expect(overrides["ZDOTDIR"] == tempDir.appendingPathComponent("zsh").path)
        #expect(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("hook.zsh").path))
        #expect(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("zsh/.zshrc").path))
        #expect(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("hook.bash").path))
        #expect(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("hook.fish").path))
    }

    @Test("CompletionPopupLayout stays above near-bottom cursor without flipping or clipping behind Dock")
    func popupLayoutPreventsJumpingAndOffScreenClipping() {
        let screen = NSRect(x: 0, y: 76, width: 1440, height: 800) // Dock occupies y=0..76
        let window = NSRect(x: 100, y: 90, width: 1200, height: 740)
        // Cursor near bottom of terminal window (only ~70pt above Dock)
        let cursor = NSRect(x: 340, y: 150, width: 8, height: 18)

        // Even with 1 item initially, layout chooses .above using maxPanelHeight so growing to 8 items never flips
        let (frame1, anchor1) = CompletionPopupLayout.computeFrame(
            cursorScreenRect: cursor,
            itemCount: 1,
            tokenCharacterOffset: 1,
            tokenAnchorKey: "brew|5",
            screenFrame: screen,
            parentWindowFrame: window,
            previousAnchor: nil
        )
        #expect(anchor1.placementSide == .above)
        #expect(frame1.minY >= cursor.maxY)
        #expect(frame1.minY >= screen.minY + 8)
        #expect(frame1.maxY <= screen.maxY - 8)

        // Growing to 8 items on the same token keeps bottom edge pinned above cursor & X rock solid
        let cursorAfterTyping = NSRect(x: 356, y: 150, width: 8, height: 18)
        let (frame8, anchor8) = CompletionPopupLayout.computeFrame(
            cursorScreenRect: cursorAfterTyping,
            itemCount: 8,
            tokenCharacterOffset: 3,
            tokenAnchorKey: "brew|5",
            screenFrame: screen,
            parentWindowFrame: window,
            previousAnchor: anchor1
        )
        #expect(anchor8.placementSide == .above)
        #expect(frame8.minY == frame1.minY)
        #expect(frame8.minX == frame1.minX)
        #expect(frame8.maxY <= screen.maxY - 8)

        // Shrinking back to 2 items keeps .above (no flip back below!)
        let (frame2, anchor2) = CompletionPopupLayout.computeFrame(
            cursorScreenRect: cursorAfterTyping,
            itemCount: 2,
            tokenCharacterOffset: 3,
            tokenAnchorKey: "brew|5",
            screenFrame: screen,
            parentWindowFrame: window,
            previousAnchor: anchor8
        )
        #expect(anchor2.placementSide == .above)
        #expect(frame2.minY == frame1.minY)
        #expect(frame2.minX == frame1.minX)
    }

    @Test("CompletionDatabase supports deferred opening and ShellHistoryGenerator tail-reads cleanly")
    func deferredDatabaseAndTailHistory() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tck-defer-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let db = CompletionDatabase(storageDirectory: tempDir, deferOpening: true)
        let meta = try #require(db.metadata())
        #expect(meta.commandCount >= 600)

        let histFile = tempDir.appendingPathComponent(".zsh_history")
        let content = """
        : 1700000001:0;brew cleanup
        : 1700000002:0;git status -sb
        """
        try Data(content.utf8).write(to: histFile)
        let gen = ShellHistoryGenerator(historyFiles: [histFile])
        await gen.prewarm()
        let hits = await gen.match(prefix: "brew c", limit: 5)
        #expect(hits.contains { $0.insertText == "brew cleanup" })
    }
}
