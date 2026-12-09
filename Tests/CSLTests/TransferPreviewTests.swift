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
        model.finderReady = true
        try render(model, name: "transfers-active", folder: folder)
        job.phase = .waitingForSpace
        job.available = 1_200_000_000
        job.message = "Benötigt: 4,7 GB + 16 MB Reserve. Verfügbar: 1,2 GB. Trotzdem starten ist möglich."
        model.snapshots = [TransferSnapshot(journal: job, samples: samples)]
        try render(model, name: "transfers-low-space", folder: folder)
    }
    private func render(_ model: TransferWindowModel, name: String, folder: String) throws {
        let renderer = ImageRenderer(content: TransferWindowSurface(model: model).environment(\.transferSnapshotRendering, true).frame(width: 1104, height: 804))
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.nsImage)
        let rep = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
        let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        let directory = URL(fileURLWithPath: folder)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appendingPathComponent(name + ".png"))
        XCTAssertEqual(image.size.width, 1104)
        XCTAssertEqual(image.size.height, 804)
    }
}
