import AppKit
import CSLDesign

final class SettingsRootView: NSView {
    let sidebar = SettingsSidebarView()
    let contentContainer = NSView()
    let closeButton = PixelButton("X", style: .ghost)
    let glowView = GlowView(frame: .zero)

    var onClose: (() -> Void)?

    private var isDragging = false
    private var dragWindowOrigin: NSPoint = .zero
    private var dragMouseOrigin: NSPoint = .zero

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        build()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        build()
    }

    private func build() {
        wantsLayer = true
        addSubview(sidebar)
        addSubview(contentContainer)

        closeButton.target = self
        closeButton.action = #selector(closePressed)
        addSubview(closeButton)

        glowView.panelRectProvider = { bounds in
            bounds.insetBy(dx: Theme.settingsInset, dy: Theme.settingsInset)
        }
        glowView.ledRectProvider = nil
        addSubview(glowView)
    }

    @objc private func closePressed() {
        onClose?()
    }

    func startGlow() {
        glowView.startPulse()
    }

    func stopGlow() {
        glowView.stopPulse()
    }

    override func layout() {
        super.layout()
        let panel = SettingsLayout.panelRect(in: bounds)
        sidebar.frame = SettingsLayout.sidebarRect(in: bounds)
        contentContainer.frame = SettingsLayout.bodyRect(in: bounds)
        closeButton.frame = CGRect(
            x: panel.maxX - 42,
            y: panel.minY + 6,
            width: 28,
            height: 20
        )
        glowView.frame = bounds
    }

    override func draw(_ dirtyRect: NSRect) {
        let panel = SettingsLayout.panelRect(in: bounds)

        NSColor.clear.setFill()
        dirtyRect.fill(using: .copy)
        CSLChrome.panel(panel) {
            let sidebar = SettingsLayout.sidebarRect(in: bounds)
            PixelDraw.fill(sidebar, Theme.bgRaised)
            drawHeader(panel: panel)
        }
    }

    private func drawHeader(panel: CGRect) {
        let header = SettingsLayout.headerRect(in: bounds)
        PixelDraw.fill(header, Theme.bgRaised)
        PixelDraw.hLine(x: header.minX, y: header.maxY - 1, width: header.width, color: Theme.line)

        PixelDraw.fill(CGRect(x: panel.minX + 20, y: panel.minY + 14, width: 4, height: 4), Theme.accent)

        let logoAttributes: [NSAttributedString.Key: Any] = [
            .font: Theme.displayBold(15),
            .foregroundColor: Theme.accent
        ]
        let logoSize = ("CSL" as NSString).size(withAttributes: logoAttributes)
        ("CSL" as NSString).draw(
            in: CGRect(x: panel.minX + 30, y: panel.minY + 8, width: logoSize.width + 4, height: 20),
            withAttributes: logoAttributes
        )
        ("SETTINGS" as NSString).draw(
            in: CGRect(
                x: panel.minX + 30 + logoSize.width + 12,
                y: panel.minY + 12,
                width: 120,
                height: 14
            ),
            withAttributes: [
                .font: Theme.display(7.5),
                .foregroundColor: Theme.textFaint
            ]
        )

        let hintAttributes: [NSAttributedString.Key: Any] = [
            .font: Theme.display(8),
            .foregroundColor: Theme.textFaint
        ]
        let hintSize = ("ESC" as NSString).size(withAttributes: hintAttributes)
        ("ESC" as NSString).draw(
            in: CGRect(
                x: panel.maxX - 54 - hintSize.width,
                y: panel.minY + 11,
                width: hintSize.width + 2,
                height: 12
            ),
            withAttributes: hintAttributes
        )
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if SettingsLayout.headerRect(in: bounds).contains(point) {
            guard let window else { return }
            isDragging = true
            dragWindowOrigin = window.frame.origin
            dragMouseOrigin = NSEvent.mouseLocation
            return
        }
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging, let window else { return }
        let current = NSEvent.mouseLocation
        window.setFrameOrigin(NSPoint(
            x: dragWindowOrigin.x + (current.x - dragMouseOrigin.x),
            y: dragWindowOrigin.y + (current.y - dragMouseOrigin.y)
        ))
    }

    override func mouseUp(with event: NSEvent) {
        isDragging = false
    }
}
