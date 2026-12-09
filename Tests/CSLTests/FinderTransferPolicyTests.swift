import XCTest
import CoreGraphics
@testable import CSL

final class FinderTransferPolicyTests: XCTestCase {
    func testOnlyFinderFilePasteIsHandled() {
        XCTAssertEqual(FinderTransferPolicy.mode(flags: .maskCommand, bundleID: "com.apple.finder", focusedRole: "AXOutline", hasFiles: true), .copy)
        XCTAssertEqual(FinderTransferPolicy.mode(flags: [.maskCommand, .maskAlternate], bundleID: "com.apple.finder", focusedRole: "AXOutline", hasFiles: true), .move)
        XCTAssertNil(FinderTransferPolicy.mode(flags: .maskCommand, bundleID: "com.apple.TextEdit", focusedRole: "AXOutline", hasFiles: true))
        XCTAssertNil(FinderTransferPolicy.mode(flags: .maskCommand, bundleID: "com.apple.finder", focusedRole: "AXOutline", hasFiles: false))
    }
    func testRenameSearchAndUnknownFocusRetainNativePaste() {
        for role in ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField", nil] {
            XCTAssertNil(FinderTransferPolicy.mode(flags: .maskCommand, bundleID: "com.apple.finder", focusedRole: role, hasFiles: true))
        }
        for flags: CGEventFlags in [[], .maskAlternate, [.maskCommand, .maskShift], [.maskCommand, .maskControl]] {
            XCTAssertNil(FinderTransferPolicy.mode(flags: flags, bundleID: "com.apple.finder", focusedRole: "AXOutline", hasFiles: true))
        }
    }
}
