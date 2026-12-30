import AppKit
import Foundation
import TermCompleteKitCore

@MainActor
public final class CompletionSessionController {
    public var isEnabled: Bool = true {
        didSet {
            if !isEnabled {
                dismiss()
            }
        }
    }

    private weak var host: TerminalCompletionHost?
    private let engine: CompletionEngine
    private let model = CompletionPopupModel()
    private var panel: CompletionPopupPanel?

    private var hasReceivedShellHook = false
    private var lastPromptLine: String = ""
    private var lastCursorOffset: Int = 0
    private var dismissedForLine: String? = nil
    private var userExplicitlyNavigated = false
    private var queryTask: Task<Void, Never>?
    private var suppressUntil: Date = .distantPast
    private weak var observedWindow: NSWindow?
    private var windowObservers: [NSObjectProtocol] = []

    public init(host: TerminalCompletionHost, engine: CompletionEngine) {
        self.host = host
        self.engine = engine
    }

    public var isPopupVisible: Bool {
        panel?.isVisible == true && !model.items.isEmpty
    }

    /// Processes a raw OSC 7502 payload delivered by the local (or opt-in remote) shell hook.
    public func handleShellEditState(payload: String) {
        guard isEnabled else {
            dismiss()
            return
        }
        guard let state = CommandLineParser.parseShellEditState(payload: payload) else {
            return
        }
        hasReceivedShellHook = true

        switch state.phase {
        case .executing:
            let executed = lastPromptLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if !executed.isEmpty && !lastPromptLine.hasPrefix(" ") {
                let engineRef = engine
                Task {
                    await engineRef.historyGenerator.recordCommand(executed)
                }
            }
            lastPromptLine = ""
            lastCursorOffset = 0
            dismissedForLine = nil
            dismiss()

        case .prompt:
            guard canDisplayPopup() else {
                dismiss()
                return
            }
            if Date() < suppressUntil {
                return
            }
            lastPromptLine = state.buffer
            lastCursorOffset = state.cursorOffset
            if state.buffer.trimmingCharacters(in: .whitespaces).isEmpty {
                dismissedForLine = nil
                dismiss()
                return
            }
            if dismissedForLine == state.buffer {
                return
            }
            dismissedForLine = nil
            // Allow zsh/Starship/P10k ZLE prompt redraws to settle before querying cursor coordinates.
            scheduleQuery(line: state.buffer, cursorOffset: state.cursorOffset, debounceNanoseconds: 35_000_000)
        }
    }

    /// Intercepts keyDown events before the terminal processes them.
    /// Returns `true` when the event is consumed by the completion popup.
    public func handleKeyDown(_ event: NSEvent) -> Bool {
        guard isEnabled, isPopupVisible else { return false }
        guard canDisplayPopup() else {
            dismiss()
            return false
        }

        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let hasCtrl = mods.contains(.control)
        let hasCmd = mods.contains(.command)
        if hasCmd {
            dismiss()
            return false
        }

        switch event.keyCode {
        case 125: // Down arrow
            moveSelection(delta: 1)
            return true
        case 126: // Up arrow
            moveSelection(delta: -1)
            return true
        case 53: // Escape
            dismissedForLine = lastPromptLine
            dismiss()
            return true
        case 48: // Tab
            if let item = model.selectedItem {
                commit(item)
                return true
            }
            return false
        case 36, 76: // Return / Keypad Enter
            if userExplicitlyNavigated, let item = model.selectedItem {
                let parsed = CommandLineParser.parse(line: lastPromptLine, cursorOffset: lastCursorOffset)
                if item.insertText != parsed.activeToken {
                    commit(item)
                    return true
                }
            }
            dismiss()
            return false
        default:
            if hasCtrl, let chars = event.charactersIgnoringModifiers?.lowercased() {
                if chars == "n" {
                    moveSelection(delta: 1)
                    return true
                }
                if chars == "p" {
                    moveSelection(delta: -1)
                    return true
                }
                if chars == "c" || chars == "u" || chars == "d" || chars == "r" {
                    dismiss()
                    return false
                }
            }
            return false
        }
    }

    /// Called after a keystroke is sent to the terminal. Drives zero-intrusion remote SSH
    /// completion (and fallback local completion when shell hooks are not active).
    public func handleKeyInputCommitted(_ event: NSEvent) {
        guard isEnabled else {
            dismiss()
            return
        }
        guard !hasReceivedShellHook else { return }

        // Return/Enter, Escape, Ctrl+C/D/R immediately dismiss
        if event.keyCode == 36 || event.keyCode == 76 || event.keyCode == 53 {
            dismiss()
            return
        }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if mods.contains(.command) || mods.contains(.control) {
            dismiss()
            return
        }

        guard canDisplayPopup() else {
            dismiss()
            return
        }

        queryTask?.cancel()
        queryTask = Task { @MainActor [weak self] in
            // Wait briefly for remote echo or local shell redraw to update the active line
            try? await Task.sleep(nanoseconds: 45_000_000)
            guard !Task.isCancelled, let self, self.canDisplayPopup() else { return }
            guard let host = self.host,
                  let snapshot = host.readCompletionCursorLineText(),
                  let extracted = CommandLineParser.extractRemoteCommandLine(
                      from: snapshot.line,
                      cursorColumn: snapshot.cursorColumn
                  ) else {
                self.dismiss()
                return
            }
            self.lastPromptLine = extracted.line
            self.lastCursorOffset = extracted.cursorOffset
            if extracted.line.trimmingCharacters(in: .whitespaces).isEmpty {
                self.dismiss()
                return
            }
            if self.dismissedForLine == extracted.line {
                return
            }
            self.dismissedForLine = nil
            await self.runQuery(line: extracted.line, cursorOffset: extracted.cursorOffset)
        }
    }

    public func dismiss() {
        queryTask?.cancel()
        queryTask = nil
        userExplicitlyNavigated = false
        model.items = []
        model.selectedIndex = 0
        panel?.hide()
    }

    public func tearDown() {
        removeWindowObservers()
        dismiss()
        panel = nil
    }

    // MARK: - Private

    private func canDisplayPopup() -> Bool {
        guard let host else { return false }
        guard host.completionHostWindow != nil else { return false }
        guard !host.isCompletionHostReadOnly,
              !host.isCompletionHostAltScreen,
              !host.isCompletionHostSecureInput,
              !host.hasCompletionHostMarkedText else {
            return false
        }
        return true
    }

    private func scheduleQuery(line: String, cursorOffset: Int, debounceNanoseconds: UInt64) {
        queryTask?.cancel()
        queryTask = Task { @MainActor [weak self] in
            if debounceNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: debounceNanoseconds)
            }
            guard !Task.isCancelled, let self else { return }
            await self.runQuery(line: line, cursorOffset: cursorOffset)
        }
    }

    private func runQuery(line: String, cursorOffset: Int) async {
        guard canDisplayPopup(), let host else {
            dismiss()
            return
        }

        let request = CompletionRequest(
            rawLine: line,
            cursorOffset: cursorOffset,
            workingDirectory: host.currentWorkingDirectory,
            isRemote: host.isRemoteSession,
            maxResults: 24
        )
        let items = await engine.complete(request)
        guard !Task.isCancelled, canDisplayPopup() else {
            dismiss()
            return
        }

        // Hide if the only result is an exact match to what is already typed
        let segment = CommandLineParser.parse(line: line, cursorOffset: cursorOffset)
        let filtered = items.filter { item in
            !(items.count == 1 && item.insertText == segment.activeToken && !segment.isNewToken)
        }

        guard !filtered.isEmpty else {
            dismiss()
            return
        }

        model.items = filtered
        model.selectedIndex = 0
        model.activeQuery = segment.activeToken
        userExplicitlyNavigated = false

        guard let cursorRect = host.completionCursorRectInScreen(),
              let window = host.completionHostWindow,
              isCursorRectValid(cursorRect, in: window) else {
            dismiss()
            return
        }

        observeParentWindowIfNeeded(window)

        let prefixTokens = segment.isNewToken
            ? segment.effectiveTokens
            : Array(segment.effectiveTokens.dropLast())
        let tokenAnchorKey = "\(prefixTokens.joined(separator: "\u{1f}"))|\(segment.activeTokenStartOffset)"
        let tokenCharOffset = segment.isNewToken ? 0 : segment.activeTokenLength

        let activePanel = ensurePanel()
        activePanel.show(
            anchoredTo: cursorRect,
            itemCount: filtered.count,
            tokenCharacterOffset: tokenCharOffset,
            tokenAnchorKey: tokenAnchorKey,
            in: window
        )
    }

    private func isCursorRectValid(_ rect: NSRect, in window: NSWindow) -> Bool {
        guard rect.origin.x.isFinite, rect.origin.y.isFinite,
              rect.size.width.isFinite, rect.size.height.isFinite,
              rect.size.height > 0 else {
            return false
        }
        let expandedWindow = window.frame.insetBy(dx: -40, dy: -40)
        return expandedWindow.contains(NSPoint(x: rect.minX, y: rect.midY))
    }

    private func observeParentWindowIfNeeded(_ window: NSWindow) {
        if observedWindow === window { return }
        removeWindowObservers()
        observedWindow = window
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            NSWindow.didResignKeyNotification,
            NSWindow.willStartLiveResizeNotification,
            NSWindow.didResizeNotification,
            NSWindow.willCloseNotification
        ]
        windowObservers = names.map { name in
            center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.dismiss()
                }
            }
        }
    }

    private func removeWindowObservers() {
        for observer in windowObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        windowObservers.removeAll()
        observedWindow = nil
    }

    private func ensurePanel() -> CompletionPopupPanel {
        if let existing = panel {
            return existing
        }
        let created = CompletionPopupPanel(
            model: model,
            onSelect: { [weak self] index in
                self?.model.selectedIndex = index
                self?.userExplicitlyNavigated = true
            },
            onCommit: { [weak self] item in
                self?.commit(item)
            }
        )
        panel = created
        return created
    }

    private func moveSelection(delta: Int) {
        guard !model.items.isEmpty else { return }
        userExplicitlyNavigated = true
        let count = model.items.count
        model.selectedIndex = (model.selectedIndex + delta + count) % count
    }

    private func commit(_ item: CompletionItem) {
        guard let host else { return }
        let segment = CommandLineParser.parse(line: lastPromptLine, cursorOffset: lastCursorOffset)
        let suffixSpace = item.appendSpace ? " " : ""

        if item.kind == .history || item.kind == .snippet {
            // Full command replacement
            let existingLength = lastCursorOffset
            if item.insertText.hasPrefix(lastPromptLine) && lastCursorOffset == lastPromptLine.count {
                let tail = String(item.insertText.dropFirst(lastPromptLine.count))
                host.insertCompletionText(tail)
            } else {
                if existingLength > 0 {
                    host.sendCompletionBackspaces(count: existingLength)
                }
                host.insertCompletionText(item.insertText)
            }
        } else {
            let active = segment.activeToken
            if !active.isEmpty && item.insertText.hasPrefix(active) {
                let tail = String(item.insertText.dropFirst(active.count))
                host.insertCompletionText(tail + suffixSpace)
            } else {
                if segment.activeTokenLength > 0 {
                    host.sendCompletionBackspaces(count: segment.activeTokenLength)
                }
                host.insertCompletionText(item.insertText + suffixSpace)
            }
        }

        // Briefly suppress immediate re-pop for the committed folder/token unless user continues typing
        if !item.insertText.hasSuffix("/") {
            suppressUntil = Date().addingTimeInterval(0.08)
        }
        dismiss()
    }
}
