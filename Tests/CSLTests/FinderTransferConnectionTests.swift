import XCTest
import AppKit
@testable import CSL

final class FinderTransferConnectionTests: XCTestCase {
    func testDisabledAndRevokedAccessibilityNeverReportReady() {
        XCTAssertEqual(FinderTransferConnectionState.resolve(enabled: false, accessibility: true, listenAccess: true, tapActive: true), .disabled)
        XCTAssertEqual(FinderTransferConnectionState.resolve(enabled: true, accessibility: false, listenAccess: true, tapActive: true), .accessibilityRequired)
    }
    func testActualTapWinsOverListenPreflightAndMissingRightsHaveSpecificStatus() {
        XCTAssertEqual(FinderTransferConnectionState.resolve(enabled: true, accessibility: true, listenAccess: false, tapActive: true), .connected)
        XCTAssertEqual(FinderTransferConnectionState.resolve(enabled: true, accessibility: true, listenAccess: false, tapActive: false), .inputMonitoringRequired)
        XCTAssertEqual(FinderTransferConnectionState.resolve(enabled: true, accessibility: true, listenAccess: true, tapActive: false), .tapUnavailable)
    }
    func testEmojiOpeningIsAvailableAsLauncherCommandWithoutGlobalEventTap() throws {
        let result = try XCTUnwrap(CommandProvider().results(for: "emoji").first { $0.id == "cmd:emoji" })
        var opened = false
        let observer = NotificationCenter.default.addObserver(forName: .cslOpenEmojiPicker, object: nil, queue: nil) { _ in opened = true }
        defer { NotificationCenter.default.removeObserver(observer) }
        guard case .run(let action) = result.action else { return XCTFail("Emoji command must open CSL") }
        action()
        XCTAssertTrue(opened)
    }
    func testFinderURLAndLegacyFilePayloadsAreRecognized() {
        let urls = [URL(fileURLWithPath: "/tmp/Datei ü 1.txt"), URL(fileURLWithPath: "/tmp/Folder")]
        XCTAssertEqual(FinderTransferClipboard.decode(urls: urls, legacyPaths: nil), urls)
        XCTAssertEqual(FinderTransferClipboard.decode(urls: nil, legacyPaths: urls.map(\.path)), urls)
        XCTAssertEqual(FinderTransferClipboard.decode(urls: [], legacyPaths: urls.map(\.path)), urls)
    }
    func testClipboardTextAndWebLinksNeverBecomeFileOperations() {
        XCTAssertTrue(FinderTransferClipboard.decode(urls: nil, legacyPaths: nil).isEmpty)
        XCTAssertTrue(FinderTransferClipboard.decode(urls: [URL(string: "https://example.com/file")!], legacyPaths: nil).isEmpty)
        XCTAssertTrue(FinderTransferClipboard.decode(urls: nil, legacyPaths: ["relative/path", "file:///tmp/not-a-filename", "https://example.com"]).isEmpty)
    }
}
