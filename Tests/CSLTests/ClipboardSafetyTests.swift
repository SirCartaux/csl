import XCTest
import AppKit
@testable import CSL

@MainActor
final class ClipboardSafetyTests: XCTestCase {
    private func entry(_ kind: ClipboardEntryKind, blob: String? = nil, text: String? = nil, paths: [String]? = nil) -> ClipboardEntry {
        ClipboardEntry(id: UUID(), kind: kind, createdAt: Date(), fingerprint: "test", pinned: false,
                       text: text, filePaths: paths, blobName: blob, byteSize: 1)
    }

    func testMissingHistoryPayloadLeavesClipboardUntouched() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("preserve me", forType: .string)
        for item in [entry(.image, blob: UUID().uuidString + ".png"), entry(.text), entry(.files, paths: [])] {
            XCTAssertFalse(ClipboardHistoryStore.shared.copy(item, to: pasteboard))
            XCTAssertEqual(pasteboard.string(forType: .string), "preserve me")
        }
        XCTAssertTrue(ClipboardHistoryStore.shared.copy(entry(.text, text: "replacement"), to: pasteboard))
        XCTAssertEqual(pasteboard.string(forType: .string), "replacement")
    }

    func testBlobNamesCannotEscapeClipboardStorage() {
        for name in ["../outside", "/tmp/outside", ".", "..", "", "bad\0name"] {
            XCTAssertNil(entry(.image, blob: name).imageURL)
        }
        XCTAssertNotNil(entry(.image, blob: "test.png").imageURL)
    }
}
