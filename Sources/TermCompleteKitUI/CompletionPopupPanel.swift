import AppKit
import SwiftUI
import TermCompleteKitCore

/// Non-activating floating panel anchored to the terminal cursor.
/// Never steals focus or overrides application appearance.
@MainActor
final class CompletionPopupPanel: NSPanel {
    private let model: CompletionPopupModel
    private let hostingView: NSHostingView<CompletionPopupView>
    private weak var attachedParentWindow: NSWindow?

    init(
        model: CompletionPopupModel,
        onSelect: @escaping @MainActor (Int) -> Void,
        onCommit: @escaping @MainActor (CompletionItem) -> Void
    ) {
        self.model = model
        let rootView = CompletionPopupView(
            model: model,
            onSelect: onSelect,
            onCommit: onCommit
        )
        self.hostingView = NSHostingView(rootView: rootView)
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 180),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        isFloatingPanel = true
        level = .popUpMenu
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = true
        ignoresMouseEvents = false
        collectionBehavior = [.moveToActiveSpace, .transient, .ignoresCycle]
        contentView = hostingView
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func show(anchoredTo cursorScreenRect: NSRect, in parentWindow: NSWindow) {
        let fittingSize = hostingView.fittingSize
        let panelWidth: CGFloat = max(420, fittingSize.width)
        let panelHeight: CGFloat = max(62, min(286, fittingSize.height))

        let screenFrame = (parentWindow.screen ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        var originX = cursorScreenRect.minX
        let maxX = screenFrame.maxX - panelWidth - 8
        let minX = screenFrame.minX + 8
        originX = min(max(originX, minX), max(minX, maxX))

        let gap: CGFloat = 5
        let belowY = cursorScreenRect.minY - panelHeight - gap
        let aboveY = cursorScreenRect.maxY + gap

        let originY: CGFloat
        if belowY >= screenFrame.minY + 8 {
            originY = belowY
        } else if aboveY + panelHeight <= screenFrame.maxY - 8 {
            originY = aboveY
        } else {
            originY = max(screenFrame.minY + 8, min(belowY, screenFrame.maxY - panelHeight - 8))
        }

        setFrame(NSRect(x: originX, y: originY, width: panelWidth, height: panelHeight), display: true)

        if attachedParentWindow !== parentWindow {
            detachFromParent()
            parentWindow.addChildWindow(self, ordered: .above)
            attachedParentWindow = parentWindow
        }
        orderFront(nil)
    }

    func hide() {
        orderOut(nil)
        detachFromParent()
    }

    private func detachFromParent() {
        if let parent = attachedParentWindow {
            parent.removeChildWindow(self)
            attachedParentWindow = nil
        }
    }
}
