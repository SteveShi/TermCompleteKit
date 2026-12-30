import Foundation

public enum CommandLineParser {
    /// Parses the segment of a command line up to `cursorOffset`, isolating the active
    /// pipeline/chain command after the last unquoted `|`, `&&`, `||`, or `;`.
    public static func parse(line: String, cursorOffset: Int? = nil) -> ParsedCommandSegment {
        let clampedOffset = min(max(0, cursorOffset ?? line.count), line.count)
        let prefixEndIndex = line.index(line.startIndex, offsetBy: clampedOffset)
        let prefix = String(line[..<prefixEndIndex])

        let segmentStart = findLastCommandSeparatorEnd(in: prefix)
        let segment = String(prefix[segmentStart...])

        var tokens: [String] = []
        var current = ""
        var inSingleQuote = false
        var inDoubleQuote = false
        var escaped = false
        var tokenStart = 0
        var hasStartedToken = false
        var lastTokenStart = segment.count
        var lastTokenLength = 0

        let chars = Array(segment)
        for (idx, ch) in chars.enumerated() {
            if escaped {
                if !hasStartedToken {
                    tokenStart = idx - 1
                    hasStartedToken = true
                }
                current.append(ch)
                escaped = false
                continue
            }
            if ch == "\\" && !inSingleQuote {
                if !hasStartedToken {
                    tokenStart = idx
                    hasStartedToken = true
                }
                escaped = true
                continue
            }
            if ch == "'" && !inDoubleQuote {
                if !hasStartedToken {
                    tokenStart = idx
                    hasStartedToken = true
                }
                inSingleQuote.toggle()
                continue
            }
            if ch == "\"" && !inSingleQuote {
                if !hasStartedToken {
                    tokenStart = idx
                    hasStartedToken = true
                }
                inDoubleQuote.toggle()
                continue
            }
            if (ch == " " || ch == "\t") && !inSingleQuote && !inDoubleQuote {
                if hasStartedToken {
                    tokens.append(current)
                    lastTokenStart = tokenStart
                    lastTokenLength = idx - tokenStart
                    current = ""
                    hasStartedToken = false
                }
                continue
            }
            if !hasStartedToken {
                tokenStart = idx
                hasStartedToken = true
            }
            current.append(ch)
        }

        if hasStartedToken {
            tokens.append(current)
            lastTokenStart = tokenStart
            lastTokenLength = chars.count - tokenStart
            return ParsedCommandSegment(
                tokens: tokens,
                activeToken: current,
                activeTokenStartOffset: lastTokenStart,
                activeTokenLength: lastTokenLength,
                isNewToken: false
            )
        }

        return ParsedCommandSegment(
            tokens: tokens,
            activeToken: "",
            activeTokenStartOffset: chars.count,
            activeTokenLength: 0,
            isNewToken: true
        )
    }

    /// Parses an OSC 7502 payload formatted as `<phase>;<cursor>;<buffer>`.
    public static func parseShellEditState(payload: String) -> ShellEditState? {
        guard let firstSemi = payload.firstIndex(of: ";") else { return nil }
        let phaseRaw = String(payload[..<firstSemi])
        guard let phase = ShellEditState.Phase(rawValue: phaseRaw) else { return nil }

        let afterFirst = payload.index(after: firstSemi)
        guard let secondSemi = payload[afterFirst...].firstIndex(of: ";") else { return nil }
        let cursorStr = String(payload[afterFirst..<secondSemi])
        guard let cursor = Int(cursorStr), cursor >= 0 else { return nil }

        let afterSecond = payload.index(after: secondSemi)
        let rawBuffer = String(payload[afterSecond...])
        let decodedBuffer = rawBuffer
            .replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\r", with: "")
        return ShellEditState(
            phase: phase,
            cursorOffset: min(cursor, decodedBuffer.count),
            buffer: decodedBuffer
        )
    }

    /// Heuristically strips a remote shell prompt (e.g. `user@host:~/dir$ git st`)
    /// from the visible cursor line for zero-intrusion SSH completion.
    /// Returns `nil` when the line looks like a password prompt or contains no prompt marker.
    public static func extractRemoteCommandLine(
        from visibleLine: String,
        cursorColumn: Int
    ) -> (line: String, cursorOffset: Int)? {
        let lower = visibleLine.lowercased()
        let passwordMarkers = ["password:", "passphrase", "pin:", "otp:", "verification code:", "enter pin"]
        if passwordMarkers.contains(where: { lower.contains($0) }) {
            return nil
        }

        let trimmedRight = visibleLine.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        let clampedCol = min(max(0, cursorColumn), visibleLine.count)
        let linePrefix = String(visibleLine.prefix(clampedCol))

        // Look for standard prompt endings followed by a space: `$ `, `# `, `% `, `❯ `, `➜ `, `› `, `> `
        let promptDelimiters = ["$ ", "# ", "% ", "❯ ", "➜ ", "› ", "λ "]
        var bestRange: Range<String.Index>? = nil
        for delim in promptDelimiters {
            if let range = linePrefix.range(of: delim, options: .backwards) {
                if let existing = bestRange {
                    if range.upperBound > existing.upperBound {
                        bestRange = range
                    }
                } else {
                    bestRange = range
                }
            }
        }

        guard let promptEnd = bestRange?.upperBound else {
            return nil
        }

        let promptPrefixLength = visibleLine.distance(from: visibleLine.startIndex, to: promptEnd)
        guard promptPrefixLength <= trimmedRight.count || promptPrefixLength <= clampedCol else {
            return nil
        }

        let commandSlice: String
        if promptEnd <= trimmedRight.endIndex {
            commandSlice = String(trimmedRight[promptEnd...])
        } else {
            commandSlice = ""
        }
        let relativeCursor = max(0, clampedCol - promptPrefixLength)
        let paddedCommand: String
        if relativeCursor > commandSlice.count {
            paddedCommand = commandSlice + String(repeating: " ", count: relativeCursor - commandSlice.count)
        } else {
            paddedCommand = commandSlice
        }
        return (paddedCommand, min(relativeCursor, paddedCommand.count))
    }

    /// Escapes a token safely for POSIX shells when it contains whitespace or metacharacters.
    public static func shellEscapeIfNeeded(_ value: String) -> String {
        guard !value.isEmpty else { return value }
        let safeScalars = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "/._-:@+=,~"))
        if value.unicodeScalars.allSatisfy({ safeScalars.contains($0) }) {
            return value
        }
        let escaped = value.replacingOccurrences(of: "'", with: "'\\''")
        return "'\(escaped)'"
    }

    private static func findLastCommandSeparatorEnd(in text: String) -> String.Index {
        var inSingle = false
        var inDouble = false
        var escaped = false
        var lastBoundary = text.startIndex
        var idx = text.startIndex

        while idx < text.endIndex {
            let ch = text[idx]
            let nextIdx = text.index(after: idx)
            if escaped {
                escaped = false
                idx = nextIdx
                continue
            }
            if ch == "\\" && !inSingle {
                escaped = true
                idx = nextIdx
                continue
            }
            if ch == "'" && !inDouble {
                inSingle.toggle()
                idx = nextIdx
                continue
            }
            if ch == "\"" && !inSingle {
                inDouble.toggle()
                idx = nextIdx
                continue
            }
            if !inSingle && !inDouble {
                if ch == ";" || ch == "|" {
                    lastBoundary = nextIdx
                } else if ch == "&", nextIdx < text.endIndex, text[nextIdx] == "&" {
                    let afterDouble = text.index(after: nextIdx)
                    lastBoundary = afterDouble
                    idx = afterDouble
                    continue
                }
            }
            idx = nextIdx
        }
        return lastBoundary
    }
}
