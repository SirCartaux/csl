import AppKit
import XCTest
@testable import CSL

@MainActor
final class TransferStatusTests: XCTestCase {
    private func snapshot(_ phase: TransferPhase) -> TransferSnapshot {
        var job = TransferJournal(mode: .copy, destination: URL(fileURLWithPath: "/tmp"),
                                  roots: [TransferRoot(source: URL(fileURLWithPath: "/tmp/source"), name: "result")])
        job.phase = phase
        return TransferSnapshot(journal: job)
    }

    func testStatusOnlyClosesAfterSuccessOrCancellationWithoutTakingFocus() async throws {
        _ = NSApplication.shared
        let status = TransferStatusController()
        defer { status.panel.orderOut(nil) }
        for phase: TransferPhase in [.preparing, .copying, .verifying, .paused, .waitingForSpace, .failed, .cancelling, .cleanupRequired] {
            status.display(snapshot(phase))
            XCTAssertTrue(status.panel.isVisible)
            XCTAssertFalse(status.panel.isKeyWindow)
        }
        for phase: TransferPhase in [.completed, .cancelled] {
            status.display(snapshot(.copying))
            status.display(snapshot(phase))
            try await Task.sleep(nanoseconds: 360_000_000)
            XCTAssertFalse(status.panel.isVisible)
        }
    }

    func testNewTransferDuringExitRemainsVisible() async throws {
        let status = TransferStatusController()
        defer { status.panel.orderOut(nil) }
        status.display(snapshot(.copying))
        status.display(snapshot(.completed))
        status.display(snapshot(.preparing))
        try await Task.sleep(nanoseconds: 360_000_000)
        XCTAssertTrue(status.panel.isVisible)
    }

    func testMiniModeKeepsFloatingAndRestoresDraggedFrame() throws {
        _ = NSApplication.shared
        let status = TransferStatusController()
        defer { status.panel.orderOut(nil) }
        var update = snapshot(.copying)
        status.display(update)
        let screen = try XCTUnwrap(status.panel.screen)
        let expanded = status.panel.frame.offsetBy(dx: -30, dy: -45)
        status.panel.setFrame(expanded, display: true)
        status.toggleCollapsed()
        XCTAssertTrue(status.isCollapsed)
        XCTAssertEqual(status.panel.frame.size, TransferBubble.panelSize)
        XCTAssertEqual(status.panel.frame.maxX, screen.visibleFrame.maxX - 12, accuracy: 1)
        XCTAssertEqual(status.panel.frame.maxY, screen.visibleFrame.maxY - 12, accuracy: 1)
        XCTAssertEqual(status.panel.level, .floating)
        XCTAssertFalse(status.panel.isKeyWindow)
        XCTAssertFalse(status.panel.hidesOnDeactivate)
        update.journal.phase = .verifying
        status.display(update)
        XCTAssertTrue(status.isCollapsed)
        status.toggleCollapsed()
        XCTAssertFalse(status.isCollapsed)
        XCTAssertEqual(status.panel.frame, expanded)
        XCTAssertFalse(status.panel.isKeyWindow)
    }

    func testMiniModeRevealsNewWarningsOnlyOnce() {
        let status = TransferStatusController()
        defer { status.panel.orderOut(nil) }
        var update = snapshot(.copying)
        status.display(update)
        for phase: TransferPhase in [.waitingForSpace, .paused, .failed, .cleanupRequired] {
            if !status.isCollapsed { status.toggleCollapsed() }
            update.journal.phase = phase
            status.display(update)
            XCTAssertFalse(status.isCollapsed)
            status.toggleCollapsed()
            status.display(update)
            XCTAssertTrue(status.isCollapsed)
        }
    }

    func testMiniModeDismissesAndNextTransferOpensExpanded() async throws {
        let status = TransferStatusController()
        defer { status.panel.orderOut(nil) }
        for phase: TransferPhase in [.completed, .cancelled] {
            var update = snapshot(.copying)
            status.display(update)
            XCTAssertFalse(status.isCollapsed)
            status.toggleCollapsed()
            update.journal.phase = phase
            status.display(update)
            try await Task.sleep(nanoseconds: 360_000_000)
            XCTAssertFalse(status.panel.isVisible)
        }
        status.display(snapshot(.preparing))
        XCTAssertEqual(status.panel.frame.size, CGSize(width: 510, height: 156))
    }
}
