import AppKit

/// One result row: icon, title with match highlighting, dim path, selection bar.
/// Launch feedback uses one continuous surface and a spinner. The row keeps
/// its exact geometry when detached from the result list.
final class ResultRowView: NSView {
    private var result: SearchResult?
    private var isSelected = false
    private var isLaunching = false

    private let launchSpinner = LaunchSpinnerView(frame: .zero)

    var rowIndex: Int = 0
    var menuProvider: ((Int) -> NSMenu?)?

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false

        addSubview(launchSpinner)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        let size = Theme.ls(16)
        launchSpinner.frame = CGRect(
            x: bounds.width - Theme.ls(24) - size,
            y: (bounds.height - size) / 2,
            width: size,
            height: size
        )

    }

    func configure(with result: SearchResult, selected: Bool, launching: Bool = false) {
        self.result = result
        self.isSelected = selected
        if isLaunching != launching {
            isLaunching = launching
            if launching { launchSpinner.start() } else { launchSpinner.stop() }
        }
        needsLayout = true
        needsDisplay = true
    }

    // MARK: - Drawing

    override func menu(for event: NSEvent) -> NSMenu? {
        menuProvider?(rowIndex)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let result else { return }

        if isLaunching {
            drawLaunchSurface()
        } else if isSelected {
            let selection = NSBezierPath(roundedRect: bounds.insetBy(dx: Theme.ls(6), dy: Theme.ls(2)),
                                         xRadius: Theme.ls(6), yRadius: Theme.ls(6))
            Theme.bgSelected.setFill()
            selection.fill()
            let accent = result.shortcut?.tint ?? Theme.accent
            accent.withAlphaComponent(0.8).setFill()
            NSBezierPath(roundedRect: CGRect(x: Theme.ls(7), y: Theme.ls(12), width: Theme.ls(2), height: Theme.ls(18)),
                         xRadius: Theme.ls(1), yRadius: Theme.ls(1)).fill()
        } else {
            PixelDraw.hLine(x: Theme.ls(52), y: bounds.maxY - Theme.ls(1), width: bounds.width - Theme.ls(52), color: Theme.line, thickness: max(1, Theme.ls(1)))
        }

        drawIcon(result)
        if let shortcut = result.shortcut {
            let iconBox = CGRect(x: Theme.ls(18), y: Theme.ls(10), width: Theme.ls(22), height: Theme.ls(22))
            let outline = NSBezierPath(roundedRect: iconBox.insetBy(dx: -Theme.ls(3), dy: -Theme.ls(3)),
                                       xRadius: Theme.ls(6), yRadius: Theme.ls(6))
            outline.lineWidth = max(0.5, Theme.ls(0.75))
            shortcut.tint.withAlphaComponent(isSelected ? 0.5 : 0.25).setStroke()
            outline.stroke()
        }

        var titleRect = Layout.rowLabelRect(in: bounds)
        var subtitleRect = Layout.rowSubtitleRect(in: bounds)
        var launchLabelRect: CGRect?
        if isLaunching {
            let spinnerSize = Theme.ls(16)
            let spinnerX = bounds.width - Theme.ls(24) - spinnerSize
            let labelWidth = Theme.ls(88)
            let label = CGRect(
                x: spinnerX - Theme.ls(8) - labelWidth,
                y: bounds.midY - Theme.ls(12) / 2,
                width: labelWidth,
                height: Theme.ls(12)
            )
            launchLabelRect = label
            let contentRight = label.minX - Theme.ls(8)
            titleRect.size.width = max(10, contentRight - titleRect.minX)
            subtitleRect.size.width = max(10, contentRight - subtitleRect.minX)
        }

        if let shortcut = result.shortcut {
            let badgeWidth = drawShortcutBadge(shortcut, x: titleRect.minX, y: titleRect.minY)
            titleRect.origin.x += badgeWidth + Theme.ls(8)
            titleRect.size.width = max(10, titleRect.width - badgeWidth - Theme.ls(8))
        }

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail

        let title = NSMutableAttributedString(
            string: result.title,
            attributes: [
                .font: Theme.launcherDisplay(15),
                .foregroundColor: isLaunching ? Theme.success : Theme.text,
                .paragraphStyle: paragraph
            ]
        )
        if !isLaunching {
            for range in result.titleMatch where range.location + range.length <= title.length {
                title.addAttribute(.foregroundColor, value: Theme.accent, range: range)
            }
        }
        title.draw(in: titleRect)

        let subtitle = NSAttributedString(
            string: result.subtitle,
            attributes: [
                .font: Theme.launcherDisplay(9),
                .foregroundColor: isLaunching
                    ? Theme.success.withAlphaComponent(0.66)
                    : (isSelected ? Theme.textDim : Theme.textFaint),
                .paragraphStyle: paragraph
            ]
        )
        subtitle.draw(in: subtitleRect)

        if isLaunching, let launchLabelRect {
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .right
            let actionLabel: String
            if case .manage(let command, _) = result.action {
                actionLabel = command == .stop ? "STOPPING" : "RESTARTING"
            } else {
                actionLabel = "LAUNCHING"
            }
            (actionLabel as NSString).draw(
                in: launchLabelRect,
                withAttributes: [
                    .font: Theme.launcherDisplay(7.5),
                    .foregroundColor: Theme.success,
                    .paragraphStyle: paragraph
                ]
            )
        } else if isSelected {
            PixelDraw.chevron(x: bounds.width - Theme.ls(21), y: Theme.ls(16), unit: Theme.ls(2), color: Theme.accent)
        }
    }

    @discardableResult
    private func drawShortcutBadge(_ shortcut: ShortcutPresentation, x: CGFloat, y: CGFloat) -> CGFloat {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: Theme.launcherDisplayBold(8),
            .foregroundColor: shortcut.tint
        ]
        let text = shortcut.prefix.uppercased() as NSString
        let textSize = text.size(withAttributes: attributes)
        let width = max(Theme.ls(24), ceil(textSize.width) + Theme.ls(13))
        let rect = CGRect(x: x, y: y + Theme.ls(1), width: width, height: Theme.ls(18))

        let badge = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5),
                                 xRadius: Theme.ls(4), yRadius: Theme.ls(4))
        shortcut.tint.withAlphaComponent(0.1).setFill()
        badge.fill()
        badge.lineWidth = max(0.5, Theme.ls(0.75))
        shortcut.tint.withAlphaComponent(0.5).setStroke()
        badge.stroke()
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        text.draw(
            in: CGRect(
                x: rect.minX + Theme.ls(3),
                y: floor(rect.midY - textSize.height / 2),
                width: rect.width - Theme.ls(6),
                height: textSize.height
            ),
            withAttributes: [
                .font: Theme.launcherDisplayBold(8),
                .foregroundColor: shortcut.tint,
                .paragraphStyle: paragraph
            ]
        )
        return width
    }

    /// Fill and border share a path: no transparent gap, wash outside the
    /// border, or whole-row transform that shrinks the background at its edges.
    private func drawLaunchSurface() {
        let stroke = 1 / (window?.backingScaleFactor ?? 2)
        let surface = NSBezierPath(roundedRect: bounds.insetBy(dx: stroke / 2, dy: stroke / 2),
                                   xRadius: Theme.ls(6), yRadius: Theme.ls(6))
        Theme.bgRaised.setFill()
        surface.fill()
        Theme.success.withAlphaComponent(0.10).setFill()
        surface.fill()
        surface.lineWidth = stroke
        Theme.success.withAlphaComponent(0.78).setStroke()
        surface.stroke()
    }

    private func drawIcon(_ result: SearchResult) {
        let box = CGRect(x: Theme.ls(18), y: Theme.ls(10), width: Theme.ls(22), height: Theme.ls(22))

        switch result.icon {
        case .file(let url):
            IconCache.shared.icon(for: url).draw(
                in: box,
                from: .zero,
                operation: .sourceOver,
                fraction: 1,
                respectFlipped: true,
                hints: [.interpolation: NSImageInterpolation.high]
            )

        case .image(let url):
            if let image = IconCache.shared.image(at: url) {
                image.draw(
                    in: box,
                    from: .zero,
                    operation: .sourceOver,
                    fraction: 1,
                    respectFlipped: true,
                    hints: [.interpolation: NSImageInterpolation.high]
                )
            } else {
                PixelGlyph.globe.image(size: Theme.ls(16), color: Theme.textDim).draw(
                    in: CGRect(x: box.minX + Theme.ls(3), y: box.minY + Theme.ls(3), width: Theme.ls(16), height: Theme.ls(16))
                )
            }

        case .glyph(let glyph):
            PixelDraw.fill(box, Theme.bgRaised)
            PixelDraw.frame(
                box,
                thickness: max(1, Theme.ls(1)),
                color: isLaunching ? Theme.success : (isSelected ? Theme.accentDim : Theme.border),
                notch: Theme.ls(2)
            )
            glyph.image(size: Theme.ls(16), color: isLaunching ? Theme.success : (isSelected ? Theme.accent : Theme.textDim)).draw(
                in: CGRect(x: box.minX + Theme.ls(3), y: box.minY + Theme.ls(3), width: Theme.ls(16), height: Theme.ls(16)),
                from: .zero,
                operation: .sourceOver,
                fraction: 1,
                respectFlipped: true,
                hints: nil
            )
        }

        if isLaunching {
            PixelDraw.frame(
                box.insetBy(dx: -Theme.ls(2), dy: -Theme.ls(2)),
                thickness: max(1, Theme.ls(1)),
                color: Theme.success.withAlphaComponent(0.55),
                notch: Theme.ls(2)
            )
        }
    }
}
