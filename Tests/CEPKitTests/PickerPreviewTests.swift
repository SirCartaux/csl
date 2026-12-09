import XCTest
import AppKit
@testable import CEPKit

@MainActor
final class PickerPreviewTests: XCTestCase {
    func testRenderPickerPreview() throws {
        guard let folder = ProcessInfo.processInfo.environment["CSL_PREVIEW_DIR"] else {
            throw XCTSkip("Set CSL_PREVIEW_DIR to render visual review fixtures.")
        }
        _ = NSApplication.shared
        PixelFont.registerBundledFonts()
        EmojiStore.shared.load()
        let controller = PickerViewController()
        controller.brand = "CSL"
        let view = controller.view
        view.frame = CGRect(x: 0, y: 0, width: Theme.windowWidth, height: Theme.windowHeight)
        controller.setCategory(named: "smileys")
        view.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        let directory = URL(fileURLWithPath: folder)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appendingPathComponent("emoji-picker.png"))
        controller.prepareForHide()
    }
}
