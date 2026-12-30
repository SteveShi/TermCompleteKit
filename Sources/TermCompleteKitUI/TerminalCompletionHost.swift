import AppKit
import Foundation

/// Minimal host bridge protocol allowing TermCompleteKitUI to attach to any macOS terminal view
/// without depending on MactermKit or SSH2Kit.
@MainActor
public protocol TerminalCompletionHost: AnyObject {
    var completionHostWindow: NSWindow? { get }
    var isCompletionHostAltScreen: Bool { get }
    var isCompletionHostSecureInput: Bool { get }
    var isCompletionHostReadOnly: Bool { get }
    var hasCompletionHostMarkedText: Bool { get }
    var currentWorkingDirectory: String { get }
    var isRemoteSession: Bool { get }

    func completionCursorRectInScreen() -> NSRect?
    func readCompletionCursorLineText() -> (line: String, cursorColumn: Int)?
    func insertCompletionText(_ text: String)
    func sendCompletionBackspaces(count: Int)
}
