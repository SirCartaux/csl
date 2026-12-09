import AppKit

/// Borderless, always-on-top panel that can become key without a title bar.
final class SearchPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    /// Fired whenever the panel becomes key, so the search field can take the
    /// keyboard even if focus was requested before the window was ready.
    var onBecomeKey: (() -> Void)?

    override func becomeKey() {
        super.becomeKey()
        onBecomeKey?()
    }

    init() {
        super.init(
            contentRect: NSRect(
                x: 0,
                y: 0,
                width: Theme.panelWidth + 2 * Theme.panelInset,
                height: 360
            ),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        animationBehavior = .none
        isMovable = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isFloatingPanel = true
        worksWhenModal = true
        becomesKeyOnlyIfNeeded = false
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}
