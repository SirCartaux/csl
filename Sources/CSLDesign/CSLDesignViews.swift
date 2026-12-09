import SwiftUI

public struct CSLPixelIcon: View {
    let glyph: CSLGlyph
    let size: CGFloat
    public init(_ glyph: CSLGlyph, size: CGFloat = 14) { self.glyph = glyph; self.size = size }
    public var body: some View {
        PixelGlyphShape(glyph: glyph).fill(style: FillStyle(antialiased: false))
            .frame(width: size, height: size).accessibilityHidden(true)
    }
}
private struct PixelGlyphShape: Shape {
    let glyph: CSLGlyph
    func path(in rect: CGRect) -> Path {
        let rows = glyph.bitmap
        let columns = rows.first?.count ?? 10
        let unit = max(1, floor(min(rect.width / CGFloat(columns), rect.height / CGFloat(rows.count))))
        let x = floor(rect.midX - CGFloat(columns) * unit / 2)
        let y = floor(rect.midY - CGFloat(rows.count) * unit / 2)
        var path = Path()
        for (row, pixels) in rows.enumerated() {
            for (column, pixel) in pixels.enumerated() where pixel == "#" {
                path.addRect(CGRect(x: x + CGFloat(column) * unit, y: y + CGFloat(row) * unit, width: unit, height: unit))
            }
        }
        return path
    }
}
public struct CSLPixelLabel: View {
    let title: String
    let glyph: CSLGlyph
    public init(_ title: String, glyph: CSLGlyph) { self.title = title; self.glyph = glyph }
    public var body: some View { HStack(spacing: 7) { CSLPixelIcon(glyph); Text(title) } }
}

public struct CSLButtonStyle: ButtonStyle {
    let accent: Bool
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    public init(accent: Bool = false) { self.accent = accent }
    public func makeBody(configuration: Configuration) -> some View {
        let tint = Color(nsColor: accent ? CSLAppearance.bg : CSLAppearance.dim)
        configuration.label.font(Font(CSLAppearance.font(9)))
            .foregroundStyle(enabled ? tint : Color(nsColor: CSLAppearance.faint))
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: CSLAppearance.controlRadius)
                .fill(Color(nsColor: accent ? (configuration.isPressed ? CSLAppearance.accentDim : CSLAppearance.accent) : (hovered || configuration.isPressed ? CSLAppearance.selected : CSLAppearance.raised))))
            .overlay(RoundedRectangle(cornerRadius: CSLAppearance.controlRadius)
                .stroke(Color(nsColor: hovered || accent ? CSLAppearance.accentDim : CSLAppearance.border), lineWidth: 1))
            .shadow(color: hovered ? Color(nsColor: CSLAppearance.accent).opacity(0.08) : .clear, radius: 7)
            .scaleEffect(configuration.isPressed && CSLAppearance.motionEnabled ? 0.98 : 1)
            .onHover { hovered = $0 }
            .animation(CSLAppearance.motionEnabled ? .timingCurve(0.18, 0.85, 0.25, 1, duration: CSLAppearance.hoverDuration) : nil,
                       value: configuration.isPressed || hovered)
    }
}
public struct CSLSelectionButtonStyle: ButtonStyle {
    let selected: Bool
    @State private var hovered = false
    public init(selected: Bool) { self.selected = selected }
    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(RoundedRectangle(cornerRadius: CSLAppearance.selectionRadius)
                .fill(Color(nsColor: CSLAppearance.selected).opacity(selected ? 1 : (hovered ? 0.45 : 0))))
            .overlay(alignment: .leading) {
                if selected {
                    RoundedRectangle(cornerRadius: 1).fill(Color(nsColor: CSLAppearance.accent).opacity(0.8))
                        .frame(width: 2, height: 18).padding(.leading, 1)
                }
            }
            .overlay(RoundedRectangle(cornerRadius: CSLAppearance.selectionRadius)
                .stroke(Color(nsColor: CSLAppearance.accent).opacity(configuration.isPressed ? 0.3 : 0), lineWidth: 0.75))
            .onHover { hovered = $0 }
            .animation(CSLAppearance.motionEnabled ? .timingCurve(0.18, 0.85, 0.25, 1, duration: CSLAppearance.selectionDuration) : nil,
                       value: selected || hovered || configuration.isPressed)
    }
}

public struct CSLPixelProgress: View {
    let fraction: Double
    let tint: Color
    public init(_ fraction: Double, tint: Color = Color(nsColor: CSLAppearance.accent)) { self.fraction = fraction; self.tint = tint }
    public var body: some View {
        GeometryReader { geometry in
            let count = max(1, min(48, Int(geometry.size.width / 5)))
            let gap: CGFloat = 2
            let width = max(1, (geometry.size.width - CGFloat(count - 1) * gap) / CGFloat(count))
            HStack(spacing: gap) {
                ForEach(0..<count, id: \.self) { index in
                    Rectangle().fill(Double(index) < min(1, max(0, fraction)) * Double(count) ? tint : Color(nsColor: CSLAppearance.line))
                        .frame(width: width)
                }
            }
        }.accessibilityLabel("Fortschritt").accessibilityValue("\(Int(min(1, max(0, fraction)) * 100)) Prozent")
    }
}
public struct CSLPixelSpinner: View {
    public init() {}
    public var body: some View {
        TimelineView(.animation(minimumInterval: 0.125, paused: !CSLAppearance.motionEnabled)) { context in
            let index = CSLAppearance.motionEnabled ? Int(context.date.timeIntervalSinceReferenceDate * 8) % 8 : 0
            ZStack {
                ForEach(0..<8) { step in
                    Rectangle().fill(Color(nsColor: CSLAppearance.accent).opacity(step == index ? 1 : 0.2))
                        .frame(width: 2, height: 2)
                        .offset(x: CGFloat([0, 3, 4, 3, 0, -3, -4, -3][step]),
                                y: CGFloat([-4, -3, 0, 3, 4, 3, 0, -3][step]))
                }
            }
        }.frame(width: 12, height: 12).accessibilityLabel("In Bearbeitung")
    }
}
