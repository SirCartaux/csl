import AppKit
import CSLDesign

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }
}

/// Shared launcher palette, soft surfaces and compact pixel typography.
enum Theme {
    // Surfaces
    static let bg = CSLAppearance.bg
    static let bgRaised = CSLAppearance.raised
    static let bgSelected = CSLAppearance.selected
    static let shadow = NSColor.black.withAlphaComponent(0.45)

    // Lines
    static let line = CSLAppearance.line
    static let border = CSLAppearance.border
    static let borderBright = CSLAppearance.borderBright

    // Type
    static let text = CSLAppearance.text
    static let textDim = CSLAppearance.dim
    static let textFaint = CSLAppearance.faint
    static let accent = CSLAppearance.accent
    static let accentDim = CSLAppearance.accentDim
    static let danger = CSLAppearance.danger
    static let success = CSLAppearance.success

    // Panel geometry. The glow lives in the 32 pt transparent inset around
    // the panel; everything visible is drawn inside `panelWidth` × `panelHeight`.
    static let panelInset: CGFloat = 32
    static let panelWidth: CGFloat = 700
    static let panelHeight: CGFloat = 420

    static var windowWidth: CGFloat { panelWidth + 2 * panelInset }
    static var windowHeight: CGFloat { panelHeight + 2 * panelInset }

    static let headerHeight: CGFloat = 32
    static let fieldHeight: CGFloat = 54
    static let footerHeight: CGFloat = 28
    static var bodyHeight: CGFloat { panelHeight - headerHeight - fieldHeight - footerHeight }

    static let sidebarWidth: CGFloat = 144
    static let sidebarRowHeight: CGFloat = 22
    static let sidebarPadding: CGFloat = 12

    static let gridHeaderHeight: CGFloat = 26
    static let gridPadding: CGFloat = 22
    static let gridVerticalPadding: CGFloat = 5
    static let cellWidth: CGFloat = 42
    static let cellHeight: CGFloat = 42
    static let gridColumns: CGFloat = 12

    // Drawing helpers
    static func display(_ size: CGFloat) -> NSFont { PixelFont.regular(size) }
    static func displayBold(_ size: CGFloat) -> NSFont { PixelFont.bold(size) }

    static let emojiFont = NSFont(name: "Apple Color Emoji", size: 27)
        ?? NSFont.systemFont(ofSize: 27)
    static let symbolFont = NSFont(name: "Apple Symbols", size: 21) ?? NSFont.systemFont(ofSize: 21, weight: .regular)
    static let kaomojiFont = NSFont(name: "Menlo", size: 12)
        ?? NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    static let sidebarEmojiFont = NSFont(name: "Apple Color Emoji", size: 12)
        ?? NSFont.systemFont(ofSize: 12)
}
