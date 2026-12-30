import AppKit
import SwiftUI
import TermCompleteKitCore

/// Deterministic, hysteresis-preserving geometry solver for the floating completion panel.
/// Prevents vertical flipping when candidate counts change and prevents horizontal jitter
/// while typing within the same token.
public enum CompletionPopupLayout {
    public enum PlacementSide: Equatable, Sendable {
        case below
        case above
    }

    public struct AnchorState: Equatable, Sendable {
        public let placementSide: PlacementSide
        public let anchorX: CGFloat
        public let cursorBaselineY: CGFloat
        public let tokenAnchorKey: String

        public init(
            placementSide: PlacementSide,
            anchorX: CGFloat,
            cursorBaselineY: CGFloat,
            tokenAnchorKey: String
        ) {
            self.placementSide = placementSide
            self.anchorX = anchorX
            self.cursorBaselineY = cursorBaselineY
            self.tokenAnchorKey = tokenAnchorKey
        }
    }

    public static func computeFrame(
        cursorScreenRect: NSRect,
        itemCount: Int,
        tokenCharacterOffset: Int,
        tokenAnchorKey: String,
        screenFrame: NSRect,
        parentWindowFrame: NSRect? = nil,
        previousAnchor: AnchorState? = nil
    ) -> (frame: NSRect, anchor: AnchorState) {
        let margin = CompletionPopupMetrics.screenMargin
        let gap = CompletionPopupMetrics.gap
        let maxAvailableWidth = max(240, screenFrame.width - margin * 2)
        let panelWidth = min(CompletionPopupMetrics.panelWidth, maxAvailableWidth)
        let desiredHeight = CompletionPopupMetrics.panelHeight(forItemCount: itemCount)
        let maxHeight = CompletionPopupMetrics.maxPanelHeight

        let rowTolerance = max(cursorScreenRect.height * 0.75, 10)
        let sameRow: Bool
        if let prev = previousAnchor {
            sameRow = abs(cursorScreenRect.minY - prev.cursorBaselineY) <= rowTolerance
        } else {
            sameRow = false
        }

        let availableBelow = cursorScreenRect.minY - gap - (screenFrame.minY + margin)
        let availableAbove = (screenFrame.maxY - margin) - (cursorScreenRect.maxY + gap)

        let placementSide: PlacementSide
        if sameRow, let prev = previousAnchor {
            placementSide = prev.placementSide
        } else if availableBelow >= maxHeight {
            placementSide = .below
        } else if availableAbove >= maxHeight {
            placementSide = .above
        } else {
            placementSide = availableAbove >= availableBelow ? .above : .below
        }

        let minPanelHeight = CompletionPopupMetrics.panelHeight(forItemCount: 1)
        let panelHeight: CGFloat
        let rawOriginY: CGFloat
        switch placementSide {
        case .below:
            let cappedAvailable = max(minPanelHeight, floor(availableBelow))
            panelHeight = min(desiredHeight, cappedAvailable)
            rawOriginY = cursorScreenRect.minY - gap - panelHeight
        case .above:
            let cappedAvailable = max(minPanelHeight, floor(availableAbove))
            panelHeight = min(desiredHeight, cappedAvailable)
            rawOriginY = cursorScreenRect.maxY + gap
        }

        let minOriginY = screenFrame.minY + margin
        let maxOriginY = max(minOriginY, screenFrame.maxY - margin - panelHeight)
        let originY = min(max(rawOriginY, minOriginY), maxOriginY)

        let minOriginX = screenFrame.minX + margin
        let maxOriginX = max(minOriginX, screenFrame.maxX - margin - panelWidth)

        let originX: CGFloat
        if sameRow, let prev = previousAnchor, prev.tokenAnchorKey == tokenAnchorKey {
            originX = min(max(prev.anchorX, minOriginX), maxOriginX)
        } else {
            let cellWidth = cursorScreenRect.width > 1 ? cursorScreenRect.width : 8.0
            var candidateX = cursorScreenRect.minX - CGFloat(max(0, tokenCharacterOffset)) * cellWidth
            if let parentWindowFrame {
                let windowFloorX = parentWindowFrame.minX + margin
                candidateX = max(candidateX, windowFloorX)
            }
            originX = min(max(candidateX, minOriginX), maxOriginX)
        }

        let frame = NSRect(
            x: originX.rounded(),
            y: originY.rounded(),
            width: panelWidth,
            height: panelHeight
        )
        let nextAnchor = AnchorState(
            placementSide: placementSide,
            anchorX: frame.minX,
            cursorBaselineY: cursorScreenRect.minY,
            tokenAnchorKey: tokenAnchorKey
        )
        return (frame, nextAnchor)
    }
}

/// Non-activating floating panel anchored to the terminal cursor.
/// Never steals focus or overrides application appearance.
@MainActor
final class CompletionPopupPanel: NSPanel {
    private let model: CompletionPopupModel
    private let hostingView: NSHostingView<CompletionPopupView>
    private weak var attachedParentWindow: NSWindow?
    private var currentAnchor: CompletionPopupLayout.AnchorState?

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
        let hostView = NSHostingView(rootView: rootView)
        // Prevent NSHostingView from asynchronously auto-resizing the NSPanel
        // downward from its top-left edge when SwiftUI content changes.
        hostView.sizingOptions = []
        hostView.translatesAutoresizingMaskIntoConstraints = true
        hostView.autoresizingMask = [.width, .height]
        self.hostingView = hostView
        super.init(
            contentRect: NSRect(
                x: 0,
                y: 0,
                width: CompletionPopupMetrics.panelWidth,
                height: CompletionPopupMetrics.panelHeight(forItemCount: 1)
            ),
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

    func show(
        anchoredTo cursorScreenRect: NSRect,
        itemCount: Int,
        tokenCharacterOffset: Int,
        tokenAnchorKey: String,
        in parentWindow: NSWindow
    ) {
        let screenFrame = (parentWindow.screen ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let previousAnchor = isVisible ? currentAnchor : nil
        let (targetFrame, nextAnchor) = CompletionPopupLayout.computeFrame(
            cursorScreenRect: cursorScreenRect,
            itemCount: itemCount,
            tokenCharacterOffset: tokenCharacterOffset,
            tokenAnchorKey: tokenAnchorKey,
            screenFrame: screenFrame,
            parentWindowFrame: parentWindow.frame,
            previousAnchor: previousAnchor
        )
        currentAnchor = nextAnchor

        hostingView.frame = NSRect(origin: .zero, size: targetFrame.size)
        setFrame(targetFrame, display: true, animate: false)

        if attachedParentWindow !== parentWindow {
            detachFromParent()
            parentWindow.addChildWindow(self, ordered: .above)
            attachedParentWindow = parentWindow
        }
        orderFront(nil)
    }

    func hide() {
        currentAnchor = nil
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
