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

/// All colours, fonts and metrics in one place.
/// Pixel lettering, warm cream and amber on calm, layered dark surfaces.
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

    // Launcher metrics. `launcherScale` is driven by the resize handles;
    // everything visible in the launcher (layout, fonts, borders) multiplies
    // through this value, while the Settings window keeps its own fixed size.
    static let minLauncherScale: CGFloat = 0.7
    static let maxLauncherScale: CGFloat = 2.2
    static var launcherScale: CGFloat = 1

    static func ls(_ value: CGFloat) -> CGFloat { value * launcherScale }

    static var panelInset: CGFloat { ls(32) }
    static var panelWidth: CGFloat { ls(700) }
    static var headerHeight: CGFloat { ls(32) }
    static var fieldHeight: CGFloat { ls(54) }
    static var rowHeight: CGFloat { ls(42) }
    static var footerHeight: CGFloat { ls(28) }
    static var emptyListHeight: CGFloat { ls(66) }
    static let maxRows = 7

    // Settings window
    static let settingsInset: CGFloat = 32
    static let settingsWidth: CGFloat = 780
    static let settingsHeight: CGFloat = 600
    static let settingsHeaderHeight: CGFloat = 32
    static let settingsSidebarWidth: CGFloat = 200

    static func display(_ size: CGFloat) -> NSFont { PixelFont.regular(size) }
    static func displayBold(_ size: CGFloat) -> NSFont { PixelFont.bold(size) }

    static func launcherDisplay(_ size: CGFloat) -> NSFont {
        PixelFont.regular(size * launcherScale)
    }

    static func launcherDisplayBold(_ size: CGFloat) -> NSFont {
        PixelFont.bold(size * launcherScale)
    }
}
