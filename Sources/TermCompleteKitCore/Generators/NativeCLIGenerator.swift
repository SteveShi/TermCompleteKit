import Foundation

/// Fast, bounded native generators for high-frequency CLI dynamic arguments
/// (git branches/remotes/tags/status, docker containers/images, npm scripts, Makefile targets, SSH config hosts).
public enum NativeCLIGenerator {
    public static func generate(
        kind: String,
        activeToken: String,
        workingDirectory: String,
        isRemote: Bool
    ) async -> [CompletionItem] {
        switch kind {
        case "ssh_hosts":
            return sshConfigHosts(query: activeToken)
        case "npm_scripts":
            guard !isRemote else { return [] }
            return packageJSONScripts(workingDirectory: workingDirectory, query: activeToken)
        case "make_targets":
            guard !isRemote else { return [] }
            return makefileTargets(workingDirectory: workingDirectory, query: activeToken)
        case "git_branches":
            guard !isRemote else { return [] }
            return await gitBranches(workingDirectory: workingDirectory, query: activeToken)
        case "git_remotes":
            guard !isRemote else { return [] }
            return await gitRemotes(workingDirectory: workingDirectory, query: activeToken)
        case "git_tags":
            guard !isRemote else { return [] }
            return await gitTags(workingDirectory: workingDirectory, query: activeToken)
        case "git_status_files":
            guard !isRemote else { return [] }
            return await gitStatusFiles(workingDirectory: workingDirectory, query: activeToken)
        case "docker_containers":
            guard !isRemote else { return [] }
            return await dockerContainers(query: activeToken)
        case "docker_images":
            guard !isRemote else { return [] }
            return await dockerImages(query: activeToken)
        default:
            return []
        }
    }

    // MARK: - Zero-Fork File-Based Generators

    public static func sshConfigHosts(query: String, configURL: URL? = nil) -> [CompletionItem] {
        let url = configURL ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh/config")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }

        var hosts: [String] = []
        var seen = Set<String>()
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.lowercased().hasPrefix("host ") else { continue }
            let parts = trimmed.dropFirst(5).split(whereSeparator: \.isWhitespace)
            for part in parts {
                let host = String(part)
                if host.contains("*") || host.contains("?") || host.hasPrefix("!") { continue }
                if seen.insert(host).inserted {
                    hosts.append(host)
                }
            }
        }

        return hosts.compactMap { host in
            guard let score = FuzzyMatcher.score(query: query, candidate: host) else { return nil }
            return CompletionItem(
                id: "ssh-host:\(host)",
                title: host,
                insertText: host,
                description: "SSH Config Host",
                kind: .host,
                appendSpace: true,
                score: score + 40
            )
        }
    }

    public static func packageJSONScripts(workingDirectory: String, query: String) -> [CompletionItem] {
        let url = URL(fileURLWithPath: workingDirectory, isDirectory: true).appendingPathComponent("package.json")
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let scripts = json["scripts"] as? [String: String] else {
            return []
        }

        return scripts.compactMap { name, cmd in
            guard let score = FuzzyMatcher.score(query: query, candidate: name) else { return nil }
            return CompletionItem(
                id: "npm-script:\(name)",
                title: name,
                insertText: name,
                description: cmd,
                kind: .script,
                appendSpace: true,
                score: score + 50
            )
        }
    }

    public static func makefileTargets(workingDirectory: String, query: String) -> [CompletionItem] {
        let dir = URL(fileURLWithPath: workingDirectory, isDirectory: true)
        let candidates = ["Makefile", "makefile", "GNUmakefile"]
        guard let text = candidates.compactMap({ try? String(contentsOf: dir.appendingPathComponent($0), encoding: .utf8) }).first else {
            return []
        }

        var targets: [String] = []
        var seen = Set<String>()
        let regex = try? NSRegularExpression(pattern: #"^([A-Za-z0-9_.-]+)\s*:(?!=)"#)

        for line in text.split(whereSeparator: \.isNewline) {
            let s = String(line)
            if s.hasPrefix(".") || s.hasPrefix("#") || s.hasPrefix("\t") { continue }
            guard let match = regex?.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
                  let range = Range(match.range(at: 1), in: s) else { continue }
            let target = String(s[range])
            if seen.insert(target).inserted {
                targets.append(target)
            }
        }

        return targets.compactMap { target in
            guard let score = FuzzyMatcher.score(query: query, candidate: target) else { return nil }
            return CompletionItem(
                id: "make-target:\(target)",
                title: target,
                insertText: target,
                description: "Makefile target",
                kind: .script,
                appendSpace: true,
                score: score + 50
            )
        }
    }

    // MARK: - Bounded Fast Subprocess Generators

    private static func gitBranches(workingDirectory: String, query: String) async -> [CompletionItem] {
        guard let out = await runCommand(
            "/usr/bin/git",
            args: ["for-each-ref", "--format=%(refname:short)", "refs/heads", "refs/remotes"],
            cwd: workingDirectory,
            timeoutSeconds: 0.4
        ) else {
            return []
        }
        return out.split(whereSeparator: \.isNewline).compactMap { raw in
            let name = String(raw).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !name.hasSuffix("/HEAD"),
                  let score = FuzzyMatcher.score(query: query, candidate: name) else { return nil }
            return CompletionItem(
                id: "git-branch:\(name)",
                title: name,
                insertText: name,
                description: "Git branch",
                kind: .branch,
                appendSpace: true,
                score: score + 55
            )
        }
    }

    private static func gitRemotes(workingDirectory: String, query: String) async -> [CompletionItem] {
        guard let out = await runCommand("/usr/bin/git", args: ["remote"], cwd: workingDirectory, timeoutSeconds: 0.3) else {
            return []
        }
        return out.split(whereSeparator: \.isNewline).compactMap { raw in
            let name = String(raw).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, let score = FuzzyMatcher.score(query: query, candidate: name) else { return nil }
            return CompletionItem(
                id: "git-remote:\(name)",
                title: name,
                insertText: name,
                description: "Git remote",
                kind: .remote,
                appendSpace: true,
                score: score + 55
            )
        }
    }

    private static func gitTags(workingDirectory: String, query: String) async -> [CompletionItem] {
        guard let out = await runCommand("/usr/bin/git", args: ["tag", "--sort=-creatordate"], cwd: workingDirectory, timeoutSeconds: 0.3) else {
            return []
        }
        return out.split(whereSeparator: \.isNewline).prefix(50).compactMap { raw in
            let name = String(raw).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, let score = FuzzyMatcher.score(query: query, candidate: name) else { return nil }
            return CompletionItem(
                id: "git-tag:\(name)",
                title: name,
                insertText: name,
                description: "Git tag",
                kind: .branch,
                appendSpace: true,
                score: score + 45
            )
        }
    }

    private static func gitStatusFiles(workingDirectory: String, query: String) async -> [CompletionItem] {
        guard let out = await runCommand("/usr/bin/git", args: ["status", "--short"], cwd: workingDirectory, timeoutSeconds: 0.4) else {
            return []
        }
        return out.split(whereSeparator: \.isNewline).prefix(80).compactMap { raw in
            let line = String(raw)
            guard line.count > 3 else { return nil }
            let status = String(line.prefix(2)).trimmingCharacters(in: .whitespaces)
            let file = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            guard !file.isEmpty, let score = FuzzyMatcher.score(query: query, candidate: file) else { return nil }
            return CompletionItem(
                id: "git-file:\(file)",
                title: file,
                insertText: CommandLineParser.shellEscapeIfNeeded(file),
                description: "Git (\(status))",
                kind: .file,
                appendSpace: true,
                score: score + 65
            )
        }
    }

    private static func dockerContainers(query: String) async -> [CompletionItem] {
        guard let dockerPath = findExecutable("docker"),
              let out = await runCommand(dockerPath, args: ["ps", "-a", "--format", "{{.Names}}\t{{.Image}} ({{.Status}})"], cwd: nil, timeoutSeconds: 0.5) else {
            return []
        }
        return out.split(whereSeparator: \.isNewline).compactMap { raw in
            let parts = raw.split(separator: "\t", maxSplits: 1)
            guard let first = parts.first else { return nil }
            let name = String(first)
            let desc = parts.count > 1 ? String(parts[1]) : "Docker container"
            guard let score = FuzzyMatcher.score(query: query, candidate: name) else { return nil }
            return CompletionItem(
                id: "docker-container:\(name)",
                title: name,
                insertText: name,
                description: desc,
                kind: .container,
                appendSpace: true,
                score: score + 55
            )
        }
    }

    private static func dockerImages(query: String) async -> [CompletionItem] {
        guard let dockerPath = findExecutable("docker"),
              let out = await runCommand(dockerPath, args: ["images", "--format", "{{.Repository}}:{{.Tag}}"], cwd: nil, timeoutSeconds: 0.5) else {
            return []
        }
        return out.split(whereSeparator: \.isNewline).prefix(60).compactMap { raw in
            let img = String(raw).trimmingCharacters(in: .whitespaces)
            guard !img.isEmpty, !img.contains("<none>"),
                  let score = FuzzyMatcher.score(query: query, candidate: img) else { return nil }
            return CompletionItem(
                id: "docker-image:\(img)",
                title: img,
                insertText: img,
                description: "Docker image",
                kind: .container,
                appendSpace: true,
                score: score + 45
            )
        }
    }

    private static func findExecutable(_ name: String) -> String? {
        for dir in ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"] {
            let candidate = "\(dir)/\(name)"
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    private static func runCommand(
        _ executablePath: String,
        args: [String],
        cwd: String?,
        timeoutSeconds: TimeInterval
    ) async -> String? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executablePath)
                process.arguments = args
                if let cwd {
                    process.currentDirectoryURL = URL(fileURLWithPath: cwd, isDirectory: true)
                }
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = Pipe()

                let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
                timer.schedule(deadline: .now() + timeoutSeconds)
                timer.setEventHandler {
                    if process.isRunning {
                        process.terminate()
                    }
                }

                do {
                    try process.run()
                    timer.resume()
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    timer.cancel()
                    guard process.terminationStatus == 0 else {
                        continuation.resume(returning: nil)
                        return
                    }
                    continuation.resume(returning: String(data: data, encoding: .utf8))
                } catch {
                    timer.cancel()
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}
