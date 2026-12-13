import XCTest
@testable import CSL

@MainActor
final class FolderIndexerTests: XCTestCase {
    func testFileAsRootFailsRatherThanReturningEmptyIndex() async {
        let indexer = FolderIndexer()
        let result = expectation(description: "reject invalid root")
        indexer.index(root: "/dev/null", progress: { _ in XCTFail("unexpected progress") }) { value in
            if case .success = value { XCTFail("invalid root must not replace the old index") }
            result.fulfill()
        }
        await fulfillment(of: [result], timeout: 3)
    }

    func testCancelledEmptyScanCannotCommitSuccess() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("CSL-IndexTest-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let indexer = FolderIndexer()
        let result = expectation(description: "cancel scan")
        indexer.index(root: folder.path, progress: { _ in }) { value in
            if case .success = value { XCTFail("cancelled scan must not commit") }
            result.fulfill()
        }
        indexer.cancel()
        await fulfillment(of: [result], timeout: 3)
    }
}
