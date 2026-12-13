import XCTest
import SwiftUI
import AppKit
@testable import CSL

@MainActor
final class TransferPreviewTests: XCTestCase {
    func testRenderDashboardPreviews() throws {
        guard let folder = ProcessInfo.processInfo.environment["CSL_PREVIEW_DIR"] else {
            throw XCTSkip("Set CSL_PREVIEW_DIR to render visual review fixtures.")
        }
        _ = NSApplication.shared
        PixelFont.registerBundledFonts()
        let model = TransferWindowModel()
        try render(model, name: "transfers-empty", folder: folder)
        var job = TransferJournal(mode: .copy, destination: URL(fileURLWithPath: "/Volumes/Studio/Projekte"),
            roots: [TransferRoot(source: URL(fileURLWithPath: "/Users/demo/Movies/Launch Film"), name: "Launch Film")])
        job.phase = .copying
        job.scanned = true
        job.available = 734_000_000_000
        job.elapsed = 83
        job.message = "Übertragung läuft · temporäre Daten bleiben bei Unterbrechungen erhalten."
        job.entries = [TransferEntry(root: 0, relative: "Footage/Scene 04.mov", kind: .file,
            size: 12_800_000_000, modified: Date(), fileNumber: 1, bytes: 8_100_000_000)]
        var samples: [Double] = []
        for i in 0..<120 {
            let slow = sin(Double(i) / 9.0) * 24_000_000.0
            let fast = cos(Double(i) / 2.3) * 8_000_000.0
            samples.append(90_000_000.0 + slow + fast)
        }
        model.snapshots = [TransferSnapshot(journal: job, speed: 108_400_000, samples: samples, current: "Footage/Scene 04.mov")]
        let status = ImageRenderer(content: TransferStatusCard(snapshot: model.snapshots[0], collapse: {}).frame(width: 486, height: 132).padding(12))
        status.scale = 2
        let statusImage = try XCTUnwrap(status.nsImage)
        let rep = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(statusImage.tiffRepresentation)))
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: folder).appendingPathComponent("transfer-status.png"))
        var verifying = job
        verifying.entries[0].bytes = verifying.entries[0].size
        verifying.phase = .verifying
        let bubbles = ImageRenderer(content: HStack(spacing: 0) {
            TransferBubble(snapshot: model.snapshots[0], expand: {})
            TransferBubble(snapshot: TransferSnapshot(journal: verifying), expand: {})
        })
        bubbles.scale = 2
        let preview = try XCTUnwrap(bubbles.nsImage)
        XCTAssertEqual(preview.size.width, 2 * TransferBubble.panelSize.width)
        XCTAssertEqual(preview.size.height, TransferBubble.panelSize.height)
        let bubbleRep = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(preview.tiffRepresentation)))
        try XCTUnwrap(bubbleRep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: folder).appendingPathComponent("transfer-bubbles.png"))
        model.finderReady = true
        try render(model, name: "transfers-active", folder: folder)
        job.phase = .waitingForSpace
        job.available = 1_200_000_000
        job.message = "Benötigt: 4,7 GB + 16 MB Reserve. Verfügbar: 1,2 GB. Trotzdem starten ist möglich."
        model.snapshots = [TransferSnapshot(journal: job, samples: samples)]
        try render(model, name: "transfers-low-space", folder: folder)
        job.mode = .extract
        job.phase = .completed
        job.roots[0].source = URL(fileURLWithPath: "/Users/demo/Downloads/Studio Assets.zip")
        job.roots[0].published = true
        job.entries[0].bytes = job.entries[0].size
        job.entries[0].digest = "fixture"
        job.message = "ZIP entpackt · CRC32 und SHA-256 geprüft. Archiv bleibt erhalten."
        model.snapshots = [TransferSnapshot(journal: job, samples: samples)]
        try render(model, name: "transfers-zip-complete", folder: folder)
        try render(model, name: "transfers-compact", folder: folder, width: 924, height: 684)
    }
    private func render(_ model: TransferWindowModel, name: String, folder: String, width: CGFloat = 1104, height: CGFloat = 804) throws {
        let renderer = ImageRenderer(content: TransferWindowSurface(model: model).environment(\.transferSnapshotRendering, true).frame(width: width, height: height))
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.nsImage)
        let rep = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
        let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        let directory = URL(fileURLWithPath: folder)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appendingPathComponent(name + ".png"))
        XCTAssertEqual(image.size.width, width)
        XCTAssertEqual(image.size.height, height)
    }
}
