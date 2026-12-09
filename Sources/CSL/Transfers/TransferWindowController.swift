import AppKit
import SwiftUI
import CSLDesign

final class TransferWindowController: NSWindowController {
    static let shared = TransferWindowController()
    private let model = TransferWindowModel()

    private init() {
        let window = TransferPanel(contentRect: NSRect(x: 0, y: 0, width: 1104, height: 804),
                              styleMask: [.borderless, .resizable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.title = "CSL Transfers"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.acceptsMouseMovedEvents = true
        window.minSize = NSSize(width: 1004, height: 684)
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("CSLTransfers")
        window.center()
        super.init(window: window)
        window.contentView = NSHostingView(rootView: TransferWindowSurface(model: model))
        TransferCenter.shared.onChange = { [weak model] in model?.refresh() }
        TransferCenter.shared.onAttention = { [weak self] in self?.show() }
        FinderTransferBridge.shared.onStatus = { [weak model] in model?.refresh() }
        model.refresh()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show() {
        model.refresh()
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    func begin(sources: [URL], mode: TransferMode, destination: URL) {
        do {
            try TransferCenter.shared.begin(sources: sources, destination: destination, mode: mode)
            show()
        } catch { showError(error.localizedDescription) }
    }

    func showError(_ message: String) {
        show()
        model.errorMessage = message
    }
}

final class TransferWindowModel: ObservableObject {
    @Published var errorMessage: String?
    @Published var snapshots: [TransferSnapshot] = []
    @Published var finderNeedsAttention = false
    @Published var finderStatus = ""
    @Published var finderReady = false
    @Published var finderEnabled = true
    func refresh() {
        snapshots = TransferCenter.shared.snapshots
        FinderTransferBridge.shared.refreshConnection()
        finderNeedsAttention = FinderTransferBridge.shared.needsAttention
        finderStatus = FinderTransferBridge.shared.statusText
        finderReady = FinderTransferBridge.shared.ready
        finderEnabled = FinderTransferBridge.shared.enabled
    }
}

private enum TransferStyle {
    static let bg = Color(nsColor: Theme.bg)
    static let raised = Color(nsColor: Theme.bgRaised)
    static let selected = Color(nsColor: Theme.bgSelected)
    static let line = Color(nsColor: Theme.line)
    static let text = Color(nsColor: Theme.text)
    static let dim = Color(nsColor: Theme.textDim)
    static let faint = Color(nsColor: Theme.textFaint)
    static let amber = Color(nsColor: Theme.accent)
    static let green = Color(nsColor: Theme.success)
    static let red = Color(nsColor: Theme.danger)
    static func pixel(_ size: CGFloat) -> Font { Font(Theme.display(size)) }
    static func phase(_ phase: TransferPhase) -> Color {
        switch phase {
        case .completed: return green
        case .failed: return red
        default: return amber
        }
    }
    static func time(_ value: TimeInterval?) -> String {
        guard let value, value.isFinite else { return "—" }
        if value < 1 { return "< 1 s" }
        if value < 60 { return "\(Int(value)) s" }
        if value < 3600 { return "\(Int(value) / 60) min \(Int(value) % 60) s" }
        return "\(Int(value) / 3600) h \(Int(value) % 3600 / 60) min"
    }
}

struct TransferDashboard: View {
    @ObservedObject var model: TransferWindowModel
    @Namespace private var selectionSpace
    @State private var selected: UUID?
    @Environment(\.transferSnapshotRendering) private var snapshotRendering
    @State private var move = false
    @State private var hoveringDrop = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var item: TransferSnapshot? {
        model.snapshots.first { $0.journal.id == selected } ?? model.snapshots.first
    }
    private var motion: Animation? { !reduceMotion && InteractionMotion.enabled ? .timingCurve(0.18, 0.85, 0.25, 1, duration: CSLAppearance.selectionDuration) : nil }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(TransferStyle.line).frame(height: 1)
            GeometryReader { geometry in
                HStack(spacing: 0) {
                    sidebar.frame(width: 240, height: geometry.size.height)
                    Rectangle().fill(TransferStyle.line).frame(width: 1)
                    VStack(spacing: 0) {
                        TransferScroll {
                            VStack(alignment: .leading, spacing: 20) {
                                if let item { detail(item) } else { empty }
                            }
                            .padding(24)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if let item { actions(item).padding(.horizontal, 24).padding(.vertical, 14).background(TransferStyle.raised) }
                    }.background(TransferStyle.bg)
                }.frame(width: geometry.size.width, height: geometry.size.height)
            }
            footer
        }
        .background(TransferStyle.bg)
        .foregroundStyle(TransferStyle.text)
        .preferredColorScheme(.dark)
        .font(TransferStyle.pixel(9))
        .buttonStyle(CSLButtonStyle())
        .clipShape(RoundedRectangle(cornerRadius: CSLAppearance.panelRadius))
        .overlay(RoundedRectangle(cornerRadius: CSLAppearance.panelRadius).stroke(Color(nsColor: Theme.border).opacity(0.85), lineWidth: 1))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(hoveringDrop ? TransferStyle.amber : .clear, lineWidth: 2))
        .overlay {
            if let message = model.errorMessage {
                ZStack {
                    TransferStyle.bg.opacity(0.85)
                    VStack(alignment: .leading, spacing: 18) {
                        CSLPixelLabel("TRANSFER NICHT GESTARTET", glyph: .warning).foregroundStyle(TransferStyle.amber)
                        Text(message).font(TransferStyle.pixel(9)).textSelection(.enabled).lineSpacing(5)
                        Button("SCHLIESSEN") { model.errorMessage = nil }.buttonStyle(CSLButtonStyle(accent: true))
                    }.padding(24).frame(maxWidth: 580).background(card)
                }.clipShape(RoundedRectangle(cornerRadius: CSLAppearance.panelRadius))
            }
        }
        .onExitCommand { if model.errorMessage != nil { model.errorMessage = nil } else { NSApp.keyWindow?.orderOut(nil) } }
        .onDrop(of: [.fileURL], isTargeted: $hoveringDrop) { providers in
            // Capture mode on main, then gather URLs without reordering them.
            let mode: TransferMode = move ? .move : .copy
            let group = DispatchGroup()
            let collector = DropCollector()
            for provider in providers {
                group.enter()
                provider.loadDataRepresentation(forTypeIdentifier: "public.file-url") { data, _ in
                    if let data, let url = URL(dataRepresentation: data, relativeTo: nil), url.isFileURL { collector.append(url) }
                    group.leave()
                }
            }
            group.notify(queue: .main) { chooseDestination(collector.urls, mode: mode) }
            return true
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Rectangle().fill(TransferStyle.amber).frame(width: 5, height: 5)
            Text("CSL").font(TransferStyle.pixel(15)).foregroundStyle(TransferStyle.amber)
            Text("TRANSFER STUDIO").font(TransferStyle.pixel(8)).foregroundStyle(TransferStyle.faint)
            Spacer()
            CSLPixelIcon(.shield).foregroundStyle(TransferStyle.green)
            Text("FORTSETZBAR · SHA-256").font(TransferStyle.pixel(7.5)).foregroundStyle(TransferStyle.dim)
            Button { NSApp.keyWindow?.miniaturize(nil) } label: { Text("_") }.help("Minimieren")
            Button { NSApp.keyWindow?.orderOut(nil) } label: { CSLPixelIcon(.close, size: 10) }.help("Schließen")
        }
        .padding(.horizontal, 18).frame(height: 32)
        .background(TransferStyle.raised)
        .background { if !snapshotRendering { TransferDragRegion() } }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("ÜBERTRAGUNGEN").font(TransferStyle.pixel(8)).foregroundStyle(TransferStyle.faint)
                Spacer()
                Text("\(model.snapshots.count)").font(TransferStyle.pixel(8.5)).foregroundStyle(TransferStyle.dim)
            }.padding(.horizontal, 20).padding(.top, 24)
            TransferScroll {
                VStack(spacing: 7) {
                    ForEach(model.snapshots, id: \.journal.id) { snapshot in
                        Button { withAnimation(motion) { selected = snapshot.journal.id } } label: {
                            VStack(alignment: .leading, spacing: 9) {
                                HStack {
                                    CSLPixelIcon(snapshot.journal.mode == .move ? .move : .copy)
                                    Text(snapshot.journal.roots.first?.source.lastPathComponent ?? "Transfer").lineLimit(1)
                                    Spacer(minLength: 0)
                                }.font(TransferStyle.pixel(10))
                                HStack {
                                    Rectangle().fill(TransferStyle.phase(snapshot.journal.phase)).frame(width: 5, height: 5)
                                    Text(snapshot.journal.phase.title).lineLimit(1)
                                }.font(TransferStyle.pixel(8)).foregroundStyle(TransferStyle.dim)
                                CSLPixelProgress(snapshot.fraction, tint: TransferStyle.phase(snapshot.journal.phase)).frame(height: 3)
                            }
                            .padding(13)
                            .background {
                                if item?.journal.id == snapshot.journal.id {
                                    RoundedRectangle(cornerRadius: CSLAppearance.selectionRadius)
                                        .fill(TransferStyle.selected)
                                        .matchedGeometryEffect(id: "jobSelection", in: selectionSpace)
                                }
                            }
                        }.buttonStyle(CSLSelectionButtonStyle(selected: item?.journal.id == snapshot.journal.id))
                    }
                }.padding(.horizontal, 12)
            }
            VStack(alignment: .leading, spacing: 10) {
                Text("NEUER TRANSFER").font(TransferStyle.pixel(8)).foregroundStyle(TransferStyle.faint)
                HStack(spacing: 3) {
                    modeButton("Kopieren", moving: false)
                    modeButton("Verschieben", moving: true)
                }.padding(3).background(RoundedRectangle(cornerRadius: CSLAppearance.selectionRadius).fill(TransferStyle.bg))
                Button(action: chooseSources) { CSLPixelLabel("Dateien auswählen", glyph: .plus).frame(maxWidth: .infinity) }
                    .controlSize(.large)
                Text("Dateien hierher ziehen oder im Finder ⌘V / ⌥⌘V verwenden.")
                    .font(TransferStyle.pixel(8.5)).foregroundStyle(TransferStyle.faint).lineSpacing(4)
            }.padding(18)
        }.background(TransferStyle.raised)
    }

    private func detail(_ snapshot: TransferSnapshot) -> some View {
        let job = snapshot.journal
        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 9) {
                    Text(job.mode == .move ? "DATEIEN VERSCHIEBEN" : "DATEIEN KOPIEREN")
                        .font(TransferStyle.pixel(8)).foregroundStyle(TransferStyle.faint)
                    Text(job.roots.count == 1 ? job.roots[0].source.lastPathComponent : "\(job.roots.count) Objekte")
                        .font(TransferStyle.pixel(19)).lineLimit(2)
                    HStack(spacing: 7) {
                        Rectangle().fill(TransferStyle.phase(job.phase)).frame(width: 6, height: 6)
                        Text(job.phase.title).font(TransferStyle.pixel(10)).foregroundStyle(TransferStyle.dim)
                        if job.phase == .preparing || job.phase == .verifying {
                            CSLPixelSpinner()
                        }
                    }
                }
                Spacer()
                Text("\(Int(snapshot.fraction * 100))")
                    .font(TransferStyle.pixel(38)).monospacedDigit()
                    .foregroundStyle(TransferStyle.phase(job.phase))
                    .contentTransition(.numericText())
                    .animation(motion, value: snapshot.fraction)
                Text("%").font(TransferStyle.pixel(12)).foregroundStyle(TransferStyle.faint).padding(.top, 23)
            }
            CSLPixelProgress(snapshot.fraction, tint: TransferStyle.phase(job.phase))
                .frame(height: 7).animation(motion, value: snapshot.fraction)
            HStack(spacing: 10) {
                metric("ÜBERTRAGEN", TransferEngine.bytes(job.copied), "von \(TransferEngine.bytes(job.total))")
                metric("GESCHWINDIGKEIT", snapshot.speed > 0 ? TransferEngine.bytes(Int64(snapshot.speed)) + "/s" : "—", "Aktueller Durchsatz")
                metric("RESTZEIT", TransferStyle.time(snapshot.remaining), "Aktiv: \(TransferStyle.time(job.elapsed))")
            }
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("DURCHSATZ").font(TransferStyle.pixel(8)).foregroundStyle(TransferStyle.dim)
                    Spacer()
                    Text("Letzte \(snapshot.samples.count) Messwerte").font(TransferStyle.pixel(8)).foregroundStyle(TransferStyle.faint)
                    Text(TransferEngine.bytes(Int64(snapshot.samples.max() ?? 0)) + "/s max").font(TransferStyle.pixel(8)).foregroundStyle(TransferStyle.amber)
                }
                SpeedGraph(samples: snapshot.samples).frame(height: 85)
                    .accessibilityLabel("Durchsatzverlauf, maximal \(TransferEngine.bytes(Int64(snapshot.samples.max() ?? 0))) pro Sekunde")
            }.padding(17).background(card)
            VStack(alignment: .leading, spacing: 13) {
                pathRow("VON", job.roots.first?.source.deletingLastPathComponent().path ?? "—", .drive)
                Rectangle().fill(TransferStyle.line).frame(height: 1)
                pathRow("NACH", job.destination.path, .folder)
                HStack {
                    CSLPixelLabel("\(snapshot.finishedFiles) / \(snapshot.fileCount) Dateien geprüft", glyph: .shield)
                    Spacer()
                    if let available = job.available { Text("\(TransferEngine.bytes(available)) frei beim Start") }
                }.font(TransferStyle.pixel(8)).foregroundStyle(TransferStyle.faint)
            }.padding(17).background(card)
        }
    }

    private func actions(_ snapshot: TransferSnapshot) -> some View {
        let job = snapshot.journal
        return VStack(alignment: .leading, spacing: 9) {
            if !snapshot.current.isEmpty {
                Text(snapshot.current).font(TransferStyle.pixel(8)).lineLimit(1).truncationMode(.middle)
            }
            Text(job.message).font(TransferStyle.pixel(8.5)).foregroundStyle(job.phase == .failed ? TransferStyle.red : TransferStyle.dim)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            HStack(spacing: 10) {
                if job.phase.active {
                    Button { TransferCenter.shared.pause(job.id) } label: { CSLPixelLabel("Pausieren", glyph: .pause) }
                } else if job.phase == .waitingForSpace {
                    Button("Speicher erneut prüfen") { TransferCenter.shared.resume(job.id) }
                    Button("Trotzdem starten") { TransferCenter.shared.resume(job.id, forceSpace: true) }.buttonStyle(CSLButtonStyle(accent: true))
                } else if job.phase != .completed {
                    Button { TransferCenter.shared.resume(job.id) } label: { CSLPixelLabel("Fortsetzen", glyph: .play) }.buttonStyle(CSLButtonStyle(accent: true))
                }
                Spacer()
                Button { NSWorkspace.shared.open(job.destination) } label: { CSLPixelLabel("Ziel öffnen", glyph: .move) }
            }.controlSize(.large)
        }
    }

    private var card: some View {
        RoundedRectangle(cornerRadius: CSLAppearance.selectionRadius).fill(TransferStyle.raised)
            .overlay(RoundedRectangle(cornerRadius: CSLAppearance.selectionRadius).stroke(TransferStyle.line, lineWidth: 1))
    }
    private func metric(_ title: String, _ value: String, _ subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title).font(TransferStyle.pixel(7)).foregroundStyle(TransferStyle.faint)
            Text(value).font(TransferStyle.pixel(17)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            Text(subtitle).font(TransferStyle.pixel(8)).foregroundStyle(TransferStyle.dim).lineLimit(1)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(15).background(card)
    }
    private func pathRow(_ title: String, _ path: String, _ symbol: CSLGlyph) -> some View {
        HStack(spacing: 12) {
            Text(title).font(TransferStyle.pixel(7)).foregroundStyle(TransferStyle.faint).frame(width: 38, alignment: .leading)
            CSLPixelIcon(symbol).foregroundStyle(TransferStyle.amber)
            Text(path).font(TransferStyle.pixel(8.5)).lineLimit(1).truncationMode(.middle).help(path).textSelection(.enabled)
        }
    }
    private var empty: some View {
        VStack(alignment: .leading, spacing: 25) {
            Text("DEINE DATEIEN. IM FLUSS.").font(TransferStyle.pixel(9)).foregroundStyle(TransferStyle.amber)
            Text("Mehr Einblick.\nSicher weiterkommen.").font(TransferStyle.pixel(26)).lineSpacing(4)
            Text("Kopieren und Verschieben mit Live-Durchsatz, Prüfsummen und einem gespeicherten Fortschritt. Auch wenn ein Laufwerk einmal verschwindet.")
                .font(TransferStyle.pixel(11)).foregroundStyle(TransferStyle.dim).lineSpacing(6).frame(maxWidth: 510, alignment: .leading)
            SpeedGraph(samples: []).frame(height: 110).padding(.vertical, 8)
            HStack(alignment: .top, spacing: 18) {
                feature(.pause, "FORTSETZEN", "Teilkopien bleiben erhalten.")
                feature(.drive, "VORAUSDENKEN", "Speicherplatz vorab prüfen.")
                feature(.shield, "PRÜFEN", "SHA-256 vor Abschluss.")
            }
            Button(action: chooseSources) { CSLPixelLabel("Ersten Transfer starten", glyph: .plus) }.controlSize(.large).buttonStyle(CSLButtonStyle(accent: true))
            Text("Bei Namenskonflikten wird eine Kopie angelegt. Beim Verschieben kommen die Originale nach Prüfung in den Papierkorb.")
                .font(TransferStyle.pixel(8.5)).foregroundStyle(TransferStyle.faint).lineSpacing(4)
        }.padding(.vertical, 14)
    }
    private func feature(_ icon: CSLGlyph, _ title: String, _ description: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            CSLPixelIcon(icon, size: 24).font(TransferStyle.pixel(16)).foregroundStyle(TransferStyle.amber)
            Text(title).font(TransferStyle.pixel(7))
            Text(description).font(TransferStyle.pixel(8.5)).foregroundStyle(TransferStyle.dim)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private var footer: some View {
        HStack(spacing: 10) {
            Rectangle().fill(model.finderReady ? TransferStyle.green : TransferStyle.amber).frame(width: 5, height: 5)
            Text(model.finderStatus.isEmpty ? (model.finderReady ? "Finder aktiv · ⌘V kopiert · ⌥⌘V verschiebt" : "Finder-Verbindung prüfen") : model.finderStatus)
                .font(TransferStyle.pixel(8.5)).foregroundStyle(TransferStyle.dim)
            Spacer()
            if !model.finderReady || model.finderNeedsAttention {
                Button("Verbindung prüfen") { FinderTransferBridge.shared.requestAccess(); model.refresh() }
            } else {
                Button("Finder deaktivieren") { FinderTransferBridge.shared.enabled = false; model.refresh() }
            }
        }.padding(.horizontal, 22).frame(height: 44)
            .background(TransferStyle.raised)
            .overlay(alignment: .top) { Rectangle().fill(TransferStyle.line).frame(height: 1) }
    }
    private func modeButton(_ title: String, moving: Bool) -> some View {
        Button { withAnimation(motion) { move = moving } } label: {
            Text(title).font(TransferStyle.pixel(8.5))
                .foregroundStyle(move == moving ? TransferStyle.amber : TransferStyle.dim)
                .frame(maxWidth: .infinity).padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: CSLAppearance.controlRadius).fill(move == moving ? TransferStyle.selected : .clear))
        }.buttonStyle(.plain).accessibilityAddTraits(move == moving ? .isSelected : [])
    }

    private func chooseSources() {
        let panel = NSOpenPanel()
        panel.title = move ? "Dateien zum Verschieben auswählen" : "Dateien zum Kopieren auswählen"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        guard panel.runModal() == .OK else { return }
        chooseDestination(panel.urls, mode: move ? .move : .copy)
    }
    private func chooseDestination(_ urls: [URL], mode: TransferMode) {
        guard !urls.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.title = "Zielordner auswählen"
        panel.prompt = mode == .move ? "Hierher verschieben" : "Hierher kopieren"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let target = panel.url else { return }
        TransferWindowController.shared.begin(sources: urls, mode: mode, destination: target)
    }
}

private final class DropCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [URL] = []
    func append(_ url: URL) { lock.lock(); values.append(url); lock.unlock() }
    var urls: [URL] { lock.lock(); defer { lock.unlock() }; return values }
}

private struct SpeedGraph: View {
    let samples: [Double]
    var body: some View {
        GeometryReader { geo in
            let peak = max(1, samples.max() ?? 1)
            let points = samples.enumerated().map { index, speed in
                CGPoint(x: geo.size.width * CGFloat(index) / CGFloat(max(1, samples.count - 1)),
                        y: geo.size.height * (1 - CGFloat(speed / peak) * 0.87) - 1)
            }
            ZStack {
                Path { path in
                    for step in 0...3 {
                        let y = geo.size.height * CGFloat(step) / 3
                        path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: geo.size.width, y: y))
                    }
                }.stroke(TransferStyle.line, style: StrokeStyle(lineWidth: 1, dash: [3, 5]))
                if let first = points.first, let last = points.last {
                    Path { path in
                        path.move(to: CGPoint(x: first.x, y: geo.size.height))
                        for point in points { path.addLine(to: point) }
                        path.addLine(to: CGPoint(x: last.x, y: geo.size.height)); path.closeSubpath()
                    }.fill(LinearGradient(colors: [TransferStyle.amber.opacity(0.19), TransferStyle.amber.opacity(0.01)], startPoint: .top, endPoint: .bottom))
                    Path { path in
                        if let first = points.first { path.move(to: first) }
                        for index in points.indices.dropFirst() {
                            path.addLine(to: CGPoint(x: points[index].x, y: points[index - 1].y))
                            path.addLine(to: points[index])
                        }
                    }.stroke(TransferStyle.amber, style: StrokeStyle(lineWidth: 1, lineCap: .square, lineJoin: .miter))
                    Rectangle().fill(TransferStyle.amber).frame(width: 5, height: 5).position(last)
                } else {
                    Text("Echte Messwerte erscheinen während der Übertragung.").font(TransferStyle.pixel(8.5)).foregroundStyle(TransferStyle.faint)
                }
            }
        }
    }
}

// SwiftUI's offline ImageRenderer cannot render platform-backed scroll views.
// Visual review uses the identical content without the native scroll container.
private struct TransferSnapshotRenderingKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var transferSnapshotRendering: Bool {
        get { self[TransferSnapshotRenderingKey.self] }
        set { self[TransferSnapshotRenderingKey.self] = newValue }
    }
}
private struct TransferScroll<Content: View>: View {
    @Environment(\.transferSnapshotRendering) private var snapshot
    @ViewBuilder var content: () -> Content
    var body: some View {
        if snapshot {
            GeometryReader { geometry in
                VStack(spacing: 0) { content() }
                    .frame(width: geometry.size.width, alignment: .topLeading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(height: geometry.size.height, alignment: .topLeading)
                    .clipped()
            }
        } else {
            ScrollView { content() }
        }
    }
}

private final class TransferPanel: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}
private struct TransferDragRegion: NSViewRepresentable {
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ view: DragView, context: Context) {}
    final class DragView: NSView {
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    }
}
struct TransferWindowSurface: View {
    @ObservedObject var model: TransferWindowModel
    var body: some View {
        TransferDashboard(model: model)
            .shadow(color: Color.black.opacity(0.36), radius: 18, x: 0, y: 5)
            .background {
                RoundedRectangle(cornerRadius: CSLAppearance.panelRadius)
                    .stroke(Color(nsColor: Theme.accent).opacity(0.14), lineWidth: 1)
                    .padding(-1)
                    .shadow(color: Color(nsColor: Theme.accent).opacity(0.10), radius: 14)
                    .overlay {
                        RoundedRectangle(cornerRadius: CSLAppearance.panelRadius)
                            .stroke(Color(nsColor: Theme.accent).opacity(0.035), lineWidth: 1)
                            .padding(-3)
                    }
                    .opacity(0.65)
            }
            .padding(32)
    }
}
