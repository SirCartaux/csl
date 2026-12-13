import XCTest
@testable import CSL

@MainActor
final class TransferCenterTests: XCTestCase {
    func testCancellingQueuedJobSkipsItAndPersistsAcrossRestart() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let destination = base.appendingPathComponent("target")
        let journals = base.appendingPathComponent("journals")
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        let center = TransferCenter(directory: journals)
        defer { center.shutdown() }
        var started = [UUID]()
        center.onStart = { started.append($0) }
        var ids = [UUID]()
        // Finish callbacks are delivered on the main queue, so the second
        // and third requests are queued until this test yields.
        for name in ["first", "skip", "last"] {
            let item = base.appendingPathComponent(name)
            try Data(name.utf8).write(to: item)
            try center.begin(sources: [item], destination: destination, mode: .copy)
            ids.append(try XCTUnwrap(center.snapshots.first?.journal.id))
        }
        let skip = ids[1]
        center.cancel(skip)
        center.resume(skip)
        XCTAssertEqual(center.snapshots.first(where: { $0.journal.id == skip })?.journal.phase, .cancelling)
        for _ in 0..<500 {
            if center.snapshots.allSatisfy({ $0.journal.phase.finished }) { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(started, [ids[0], ids[2]])
        XCTAssertNil(center.activeID)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: destination.path).filter { !$0.hasPrefix(".") }.sorted(), ["first", "last"])
        let restored = TransferCenter(directory: journals)
        restored.restore()
        restored.resume(skip)
        XCTAssertNil(restored.activeID)
        XCTAssertEqual(restored.snapshots.first(where: { $0.journal.id == skip })?.journal.phase, .cancelled)
        restored.shutdown()
    }
}
