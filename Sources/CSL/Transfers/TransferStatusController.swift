import AppKit
import SwiftUI
import CSLDesign

/// Automatic transfers use this nonactivating HUD. The menu window remains the
/// explicit entry point for starting jobs and inspecting their history.
@MainActor
final class TransferStatusController {
    private final class State: ObservableObject {
        @Published var snapshot: TransferSnapshot?
        @Published var collapsed = false
    }

    private final class StatusHost: NSHostingView<StatusView> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    private static let expandedSize = CGSize(width: 510, height: 156)

    private let state = State()
    let panel: NSPanel
    private var closeWork: DispatchWorkItem?

    private var expandedFrame: CGRect?
    var isCollapsed: Bool { state.collapsed }

    init() {
        panel = NSPanel(contentRect: CGRect(origin: .zero, size: Self.expandedSize),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        panel.animationBehavior = .none
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.acceptsMouseMovedEvents = true
        panel.title = "CSL Transferstatus"
        let view = StatusHost(rootView: StatusView(state: state) { [weak self] in self?.toggleCollapsed() })
        view.sizingOptions = []
        view.wantsLayer = true
        panel.contentView = view
    }

    private var pointerScreen: NSScreen? {
        NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
    }

    func toggleCollapsed() {
        guard panel.isVisible, let phase = state.snapshot?.journal.phase, !phase.finished else { return }
        resize(collapsed: !isCollapsed)
    }

    private func resize(collapsed: Bool, fresh: Bool = false) {
        // Shrink the actual window too, so no transparent part of the old
        // card can swallow clicks in the app underneath.
        let screen = fresh ? pointerScreen : (panel.screen ?? pointerScreen)
        let size = collapsed ? TransferBubble.panelSize : Self.expandedSize
        var frame = CGRect(origin: panel.frame.origin, size: size)
        if let area = screen?.visibleFrame {
            frame.origin = CGPoint(x: area.maxX - size.width - 12, y: area.maxY - size.height - 12)
            if !fresh, !collapsed, let previous = expandedFrame, area.contains(previous) {
                frame = previous
            }
        }
        expandedFrame = collapsed ? panel.frame : nil
        state.collapsed = collapsed
        panel.isMovableByWindowBackground = !collapsed
        panel.setFrame(frame, display: true)
        if !fresh, let layer = panel.contentView?.layer {
            InteractionMotion.appear(on: layer, duration: InteractionMotion.openDuration)
        }
    }

    func display(_ snapshot: TransferSnapshot) {
        let reopening = closeWork != nil
        closeWork?.cancel()
        closeWork = nil
        let previousPhase = state.snapshot?.journal.phase
        state.snapshot = snapshot
        let layer = panel.contentView?.layer
        layer?.removeAnimation(forKey: "launcherDisappear")
        if snapshot.journal.phase.finished {
            guard panel.isVisible else { return }
            guard InteractionMotion.enabled, let layer else { panel.orderOut(nil); return }
            layer.removeAnimation(forKey: "launcherAppear")
            InteractionMotion.disappear(on: layer, duration: InteractionMotion.closeDuration)
            let work = DispatchWorkItem { [weak self] in
                self?.panel.orderOut(nil)
                self?.closeWork = nil
            }
            closeWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + InteractionMotion.closeDuration, execute: work)
            return
        }
        if !panel.isVisible || reopening {
            resize(collapsed: false, fresh: true)
            if let layer { InteractionMotion.appear(on: layer, duration: InteractionMotion.openDuration) }
            panel.orderFrontRegardless()
        } else if isCollapsed, snapshot.journal.phase.needsAttention, previousPhase != snapshot.journal.phase {
            resize(collapsed: false)
        }
    }

    private struct StatusView: View {
        @ObservedObject var state: State
        let toggle: () -> Void
        var body: some View {
            if let snapshot = state.snapshot {
                if state.collapsed {
                    TransferBubble(snapshot: snapshot, expand: toggle)
                } else {
                    TransferStatusCard(snapshot: snapshot, collapse: toggle)
                        .padding(12)
                }
            }
        }
    }
}

private extension TransferPhase {
    var needsAttention: Bool {
        self == .failed || self == .waitingForSpace || self == .paused || self == .cleanupRequired
    }
}

private extension TransferMode {
    var glyph: CSLGlyph {
        switch self {
        case .copy: return .copy
        case .move: return .move
        case .extract: return .folder
        }
    }
}

/// The ring advances from twelve o'clock using only transfer snapshots.
/// No timer, polling or second panel is needed for the compact view.
struct TransferBubble: View {
    static let panelSize = CGSize(width: 132, height: 64)
    let snapshot: TransferSnapshot
    let expand: () -> Void
    @State private var hovered = false
    private var job: TransferJournal { snapshot.journal }
    private var tint: Color { TransferStyle.phase(job.phase) }

    private var glyph: CSLGlyph {
        switch job.phase {
        case .verifying: return .shield
        case .completed: return .check
        case .failed, .cleanupRequired, .waitingForSpace: return .warning
        case .paused: return .pause
        case .cancelling, .cancelled: return .close
        default: return job.mode.glyph
        }
    }

    private var caption: String {
        switch job.phase {
        case .preparing: return "Start"
        case .copying:
            if let time = snapshot.remaining { return TransferStyle.time(time) }
            return job.mode == .extract ? "ZIP" : (job.mode == .move ? "Move" : "Kopie")
        case .verifying: return "Prüfen"
        case .completed: return "Fertig"
        case .paused: return "Pause"
        case .waitingForSpace: return "Platz"
        case .failed: return "Fehler"
        case .cleanupRequired: return "Reste"
        case .cancelling, .cancelled: return "Stopp"
        }
    }

    var body: some View {
        let fraction = snapshot.fraction
        let percent = Int(fraction * 100)
        let accent = tint
        return Button(action: expand) {
            HStack(spacing: 6) {
                ZStack {
                    Canvas { context, size in
                        let lit = Int(fraction * 24)
                        for index in 0..<24 {
                            let angle = Double(index) * .pi / 12
                            let x = size.width / 2 + (sin(angle) * 15).rounded()
                            let y = size.height / 2 - (cos(angle) * 15).rounded()
                            let dot = CGRect(x: x - 1.5, y: y - 1.5, width: 3, height: 3)
                            let color = index < lit ? (index == lit - 1 ? TransferStyle.text : accent) : TransferStyle.line
                            context.fill(Path(dot), with: .color(color))
                        }
                    }
                    CSLPixelIcon(hovered ? .chevron : glyph, size: 12)
                        .rotationEffect(.degrees(hovered ? 90 : 0))
                        .foregroundStyle(hovered ? TransferStyle.text : accent)
                }
                .frame(width: 35, height: 35)
                VStack(spacing: 2) {
                    Text("\(percent)%").font(TransferStyle.pixel(14)).foregroundStyle(accent)
                    Text(caption).font(TransferStyle.pixel(8)).foregroundStyle(TransferStyle.dim)
                }
                .lineLimit(1).minimumScaleFactor(0.75).frame(width: 54)
            }
            .padding(.leading, 7).padding(.trailing, 14)
            .frame(width: Self.panelSize.width - 16, height: Self.panelSize.height - 16)
            .background(Capsule().fill(hovered ? TransferStyle.raised : TransferStyle.bg))
            .overlay(Capsule().strokeBorder(hovered ? accent : Color(nsColor: Theme.border), lineWidth: 1))
            .shadow(color: .black.opacity(0.32), radius: 4, y: 2)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(InteractionMotion.enabled ? .easeOut(duration: CSLAppearance.hoverDuration) : nil, value: hovered)
        .accessibilityLabel("\(job.mode.title) – Transferstatus aufklappen")
        .accessibilityValue("\(percent) Prozent, \(job.phase.title)")
        .help("\(job.mode.title) · \(job.phase.title)\nKlicken zum Aufklappen")
        .padding(8)
        .preferredColorScheme(.dark)
    }
}

struct TransferCancelButton: View {
    let job: TransferJournal
    var body: some View {
        if job.phase.canCancel {
            Button { TransferCenter.shared.cancel(job.id) } label: {
                Group {
                    if job.phase == .cleanupRequired {
                        Text("Aufräumen")
                    } else {
                        CSLPixelLabel("Abbrechen", glyph: .close)
                    }
                }
                .padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .fixedSize()
            .help("Temporäre Daten entfernen. Fertige Dateien bleiben erhalten. Fortsetzen ist danach nicht mehr möglich.")
        }
    }
}

struct TransferStatusCard: View {
    let snapshot: TransferSnapshot
    let collapse: () -> Void
    private var job: TransferJournal { snapshot.journal }
    private var tint: Color { TransferStyle.phase(job.phase) }
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                CSLPixelIcon(job.mode.glyph).foregroundStyle(tint)
                Text(job.mode.title.uppercased()).font(TransferStyle.pixel(9)).foregroundStyle(tint)
                Rectangle().fill(TransferStyle.line).frame(width: 1, height: 12)
                Text(job.phase.title).font(TransferStyle.pixel(8)).foregroundStyle(TransferStyle.dim).lineLimit(1)
                Spacer(minLength: 4)
                TransferCancelButton(job: job)
                    .buttonStyle(.plain)
                    .foregroundStyle(TransferStyle.red)
                Button(action: collapse) {
                    HStack(spacing: 3) {
                        CSLPixelIcon(.chevron, size: 10).rotationEffect(.degrees(-90))
                        Text("Mini")
                    }
                    .padding(.horizontal, 8).frame(height: 22)
                    .background(Capsule().fill(TransferStyle.selected))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain).fixedSize().padding(.leading, 6)
                .accessibilityLabel("Transferstatus einklappen")
                .help("Als kleine Fortschrittsanzeige oben rechts anzeigen")
            }
            HStack(alignment: .firstTextBaseline) {
                Text(snapshot.current.isEmpty ? (job.roots.first?.source.lastPathComponent ?? job.mode.title) : snapshot.current)
                    .font(TransferStyle.pixel(14)).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text("\(Int(snapshot.fraction * 100)) %").font(TransferStyle.pixel(14)).foregroundStyle(tint)
            }
            CSLPixelProgress(snapshot.fraction, tint: tint).frame(height: 5)
            if job.phase.needsAttention {
                HStack {
                    Text(job.message).lineLimit(2).help(job.message)
                    Spacer()
                    Button("Details") { TransferWindowController.shared.show() }
                        .buttonStyle(CSLButtonStyle(accent: true))
                }
            } else {
                HStack {
                    Text(job.destination.path).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if snapshot.speed > 0 { Text(TransferEngine.bytes(Int64(snapshot.speed)) + "/s") }
                    if let remaining = snapshot.remaining { Text(TransferStyle.time(remaining)) }
                }
            }
        }
        .font(TransferStyle.pixel(8)).foregroundStyle(TransferStyle.text)
        .padding(.horizontal, 18).padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: CSLAppearance.panelRadius).fill(TransferStyle.bg))
        .overlay(RoundedRectangle(cornerRadius: CSLAppearance.panelRadius).stroke(Color(nsColor: Theme.border)))
        .shadow(color: .black.opacity(0.32), radius: 5, y: 2)
        .preferredColorScheme(.dark)
    }
}
