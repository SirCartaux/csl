import XCTest
import AppKit
@testable import CSL

@MainActor
final class LayoutPrecisionTests: XCTestCase {
    private func registerFonts() {
        let previous = FileManager.default.currentDirectoryPath
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        _ = FileManager.default.changeCurrentDirectoryPath(project.path)
        defer { _ = FileManager.default.changeCurrentDirectoryPath(previous) }
        PixelFont.registerBundledFonts()
    }

    private func result(_ id: String) -> SearchResult {
        SearchResult(id: id, title: "Example App", subtitle: "/Applications/Example.app", kind: .application,
                     icon: .glyph(.gear), score: 1, titleMatch: [], action: .run {})
    }

    func testEditingAndDrawingShareCenteredLineAtEveryLauncherScale() throws {
        _ = NSApplication.shared
        registerFonts()
        let originalScale = Theme.launcherScale
        defer { Theme.launcherScale = originalScale }
        for scale: CGFloat in [0.7, 1, 1.25, 1.7, 2.2] {
            Theme.launcherScale = scale
            let field = PixelTextField(frame: CGRect(x: 0, y: 0, width: 500 * scale, height: 30 * scale))
            XCTAssertTrue(field.isEditable)
            XCTAssertTrue(field.isSelectable)
            field.applyLauncherScale()
            field.stringValue = "SEARCH"
            let cell = try XCTUnwrap(field.cell as? CenteredTextFieldCell)
            let line = cell.drawingRect(forBounds: field.bounds)
            XCTAssertEqual(line.midY, field.bounds.midY, accuracy: 0.01)
            let editor = NSTextView()
            cell.select(withFrame: field.bounds, in: field, editor: editor, delegate: nil, start: 6, length: 0)
            let editing = field.convert(editor.bounds, from: editor)
            XCTAssertEqual(editing.midY, field.bounds.midY, accuracy: 1 / scale)
            cell.endEditing(editor)
        }
    }

    func testIsolatedLaunchCardFillsEdgesAndRestoresSearchAfterFailure() throws {
        _ = NSApplication.shared
        registerFonts()
        let controller = SearchViewController()
        let window = NSWindow(contentRect: CGRect(x: -10000, y: -10000, width: 764, height: 350),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        defer { controller.stopGlow(); window.orderOut(nil) }
        controller.setSearchText("example")
        let rows = (0..<3).map { result("app\($0)") }
        controller.apply(results: rows, isSearching: false)
        controller.view.layoutSubtreeIfNeeded()
        controller.focus()
        let caret = controller.searchField.inputCaretRect()
        XCTAssertFalse(caret.isNull)
        XCTAssertEqual(caret.midY, controller.searchField.bounds.midY, accuracy: 0.5)
        if let directory = ProcessInfo.processInfo.environment["CSL_LAYOUT_SNAPSHOTS"] {
            let bitmap = try XCTUnwrap(controller.view.bitmapImageRepForCachingDisplay(in: controller.view.bounds))
            controller.view.cacheDisplay(in: controller.view.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(
                to: URL(fileURLWithPath: directory).appendingPathComponent("launcher.png"))
        }
        controller.markLaunching(rows[1], isolate: true)
        controller.view.layoutSubtreeIfNeeded()
        let root = try XCTUnwrap(controller.view as? RootView)
        XCTAssertTrue(root.showsOnlyLaunchingResult)
        let card = try XCTUnwrap(root.subviews.compactMap { $0 as? ResultRowView }.first)
        let list = Layout.listRect(in: root.bounds)
        XCTAssertEqual(card.frame.minX, list.minX)
        XCTAssertEqual(card.frame.maxX, list.maxX)
        XCTAssertTrue(CATransform3DIsIdentity(try XCTUnwrap(card.layer).transform))
        card.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(card.bitmapImageRepForCachingDisplay(in: card.bounds))
        card.cacheDisplay(in: card.bounds, to: bitmap)
        for x in [1, bitmap.pixelsWide / 2, bitmap.pixelsWide - 2] {
            let color = try XCTUnwrap(bitmap.colorAt(x: x, y: bitmap.pixelsHigh / 2))
            XCTAssertGreaterThan(color.alphaComponent, 0.99, "Launch background must reach both edges")
        }
        if let directory = ProcessInfo.processInfo.environment["CSL_LAYOUT_SNAPSHOTS"] {
            let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try data.write(to: URL(fileURLWithPath: directory).appendingPathComponent("launch-card.png"))
        }
        controller.finishLaunching(success: false)
        XCTAssertFalse(root.showsOnlyLaunchingResult)
        XCTAssertFalse(root.subviews.contains { $0 is ResultRowView })
        XCTAssertTrue(controller.searchField.isEditable)
        XCTAssertFalse(controller.searchField.isHidden)
        controller.markLaunching(rows[0], isolate: true)
        controller.finishLaunching(success: true)
        XCTAssertTrue(root.showsOnlyLaunchingResult, "Do not flash the list during successful dismissal")
        controller.prepareForPresentation()
        XCTAssertFalse(root.showsOnlyLaunchingResult)
        XCTAssertTrue(controller.searchField.isEditable)
    }
}
