import XCTest
@testable import CEPKit

@MainActor
final class EmojiSearchTests: XCTestCase {
    override func setUp() {
        super.setUp()
        EmojiStore.shared.load()
    }

    func testLatestQueryWinsDuringTypingBurstWithoutBlockingMain() async {
        let store = EmojiStore.shared
        XCTAssertFalse(store.allItems.isEmpty)
        let finished = expectation(description: "latest result")
        var stale = 0
        var operation: Operation?
        let start = ProcessInfo.processInfo.systemUptime
        for text in ["h", "he", "hea", "heart", "smile", "cat", "grün"] {
            operation?.cancel()
            operation = store.searchAsync(text) { _ in stale += 1 }
        }
        operation?.cancel()
        let enqueueTime = (ProcessInfo.processInfo.systemUptime - start) * 1000
        let expected = store.search("rocket")
        operation = store.searchAsync("rocket") { result in
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertEqual(result, expected)
            XCTAssertFalse(result.isEmpty)
            finished.fulfill()
        }
        print(String(format: "EMOJI main-thread enqueue for 7 keystrokes: %.3f ms", enqueueTime))
        await fulfillment(of: [finished], timeout: 5)
        XCTAssertEqual(stale, 0)
        withExtendedLifetime(operation) {}
    }

    func testSearchNormalizationAndLimits() {
        let store = EmojiStore.shared
        XCTAssertEqual(store.search(""), [])
        XCTAssertEqual(store.search("smile", limit: 0), [])
        XCTAssertEqual(store.search("smile", limit: -1), [])
        XCTAssertEqual(store.search("HEART"), store.search("heart"))
        XCTAssertEqual(store.search("  heart  "), store.search("heart"))
        XCTAssertLessThanOrEqual(store.search("a", limit: 3).count, 3)
        XCTAssertFalse(store.search("🚀").isEmpty)
        XCTAssertTrue(SearchText.variants("grün").contains("gruen"))
    }
}
