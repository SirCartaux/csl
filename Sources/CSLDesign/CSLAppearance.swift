import AppKit
import QuartzCore

/// The launcher is the reference. Both executable and character picker depend
/// on this module, so their chrome cannot silently drift apart again.
public enum CSLAppearance {
    private static func color(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
    public static let bg = color(0x10121B)
    public static let raised = color(0x161925)
    public static let selected = color(0x222737)
    public static let line = color(0x282D3D)
    public static let border = color(0x3D455B)
    public static let borderBright = color(0x62628A)
    public static let text = color(0xEDE6D6)
    public static let dim = color(0xA0A9BF)
    public static let faint = color(0x76819B)
    public static let accent = color(0xFFC24B)
    public static let accentDim = color(0x9C7429)
    public static let danger = color(0xFF6B6B)
    public static let success = color(0x74E08A)
    public static let panelRadius: CGFloat = 9
    public static let selectionRadius: CGFloat = 6
    public static let controlRadius: CGFloat = 4
    public static let selectionDuration: TimeInterval = 0.20
    public static let hoverDuration: TimeInterval = 0.12
    public static let timing = CAMediaTimingFunction(controlPoints: 0.18, 0.85, 0.25, 1)
    /// Installed by CSL at launch. CEP observes app settings dynamically too.
    public static var motionProvider: () -> Bool = {
        !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion &&
        ProcessInfo.processInfo.environment["CSL_NO_PIXEL_ANIMATION"] != "1"
    }
    public static var motionEnabled: Bool { motionProvider() }
    public static func font(_ size: CGFloat, bold: Bool = false) -> NSFont {
        NSFont(name: bold ? "Silkscreen-Bold" : "Silkscreen-Regular", size: size)
            ?? NSFont.monospacedSystemFont(ofSize: size, weight: bold ? .bold : .regular)
    }
}

public enum CSLChrome {
    public static func rounded(_ rect: CGRect, radius: CGFloat = CSLAppearance.selectionRadius,
                               fill: NSColor? = nil, border: NSColor? = nil, width: CGFloat = 1) {
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        if let fill { fill.setFill(); path.fill() }
        if let border { border.setStroke(); path.lineWidth = width; path.stroke() }
    }
    public static func panel(_ rect: CGRect, scale: CGFloat = 1, content: () -> Void) {
        let shape = NSBezierPath(roundedRect: rect, xRadius: CSLAppearance.panelRadius * scale, yRadius: CSLAppearance.panelRadius * scale)
        if let context = NSGraphicsContext.current?.cgContext {
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: 5 * scale), blur: 18 * scale,
                              color: NSColor.black.withAlphaComponent(0.36).cgColor)
            CSLAppearance.bg.setFill(); shape.fill()
            context.restoreGState()
        }
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        NSGradient(starting: CSLAppearance.raised, ending: CSLAppearance.bg)?.draw(in: shape, angle: 90)
        content()
        NSGraphicsContext.restoreGraphicsState()
        rounded(rect.insetBy(dx: 0.5, dy: 0.5), radius: CSLAppearance.panelRadius * scale,
                border: CSLAppearance.border.withAlphaComponent(0.85))
    }
    public static func glow(_ rect: CGRect, scale: CGFloat = 1) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.setShadow(offset: .zero, blur: 14 * scale, color: CSLAppearance.accent.withAlphaComponent(0.10).cgColor)
        rounded(rect.insetBy(dx: -scale, dy: -scale), radius: CSLAppearance.panelRadius * scale,
                border: CSLAppearance.accent.withAlphaComponent(0.14), width: max(0.5, scale))
        context.restoreGState()
        for (distance, alpha): (CGFloat, CGFloat) in [(1, 0.12), (3, 0.035)] {
            rounded(rect.insetBy(dx: -distance * scale, dy: -distance * scale), radius: CSLAppearance.panelRadius * scale,
                    border: CSLAppearance.accent.withAlphaComponent(alpha), width: max(0.5, scale))
        }
    }
    public static func selection(_ rect: CGRect, hovered: Bool = false, scale: CGFloat = 1) {
        rounded(rect, radius: CSLAppearance.selectionRadius * scale,
                fill: CSLAppearance.selected.withAlphaComponent(hovered ? 0.45 : 1))
        if !hovered {
            rounded(CGRect(x: rect.minX + scale, y: rect.midY - 9 * scale, width: 2 * scale, height: min(18 * scale, rect.height - 6 * scale)),
                    radius: scale, fill: CSLAppearance.accent.withAlphaComponent(0.8))
        }
    }
}

/// A finite rim travels between selections with the launcher's timing. No idle
/// timers, text transforms or extra layers per interaction.
public final class CSLSelectionFeedback {
    private let rim = CAShapeLayer()
    private var previous: CGRect?
    public init() {
        rim.fillColor = NSColor.clear.cgColor
        rim.strokeColor = CSLAppearance.accent.withAlphaComponent(0.26).cgColor
        rim.lineWidth = 0.75
        rim.opacity = 0
    }
    public func update(in view: NSView, rect: CGRect?, animated: Bool = true) {
        view.wantsLayer = true
        if rim.superlayer == nil { view.layer?.addSublayer(rim) }
        let old = previous
        previous = rect
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if let rect {
            rim.frame = rect
            rim.path = CGPath(roundedRect: CGRect(origin: .zero, size: rect.size),
                              cornerWidth: CSLAppearance.selectionRadius, cornerHeight: CSLAppearance.selectionRadius, transform: nil)
        }
        rim.opacity = rect == nil ? 0 : 1
        CATransaction.commit()
        rim.removeAllAnimations()
        guard animated, CSLAppearance.motionEnabled, let rect else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.1; fade.toValue = 1
        fade.duration = CSLAppearance.selectionDuration
        rim.add(fade, forKey: "selectionFade")
        if let old, old != rect {
            let move = CABasicAnimation(keyPath: "position")
            move.fromValue = CGPoint(x: old.midX, y: old.midY)
            move.toValue = rim.position
            move.duration = CSLAppearance.selectionDuration
            move.timingFunction = CSLAppearance.timing
            rim.add(move, forKey: "selectionMove")
        }
    }
}
