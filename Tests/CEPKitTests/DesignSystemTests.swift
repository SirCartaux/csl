import XCTest
import AppKit
import CSLDesign
@testable import CEPKit

@MainActor
final class PickerDesignSystemTests: XCTestCase {
    func testPickerObservesSharedAppMotionPolicy() {
        let previous = CSLAppearance.motionProvider
        defer { CSLAppearance.motionProvider = previous }
        CSLAppearance.motionProvider = { false }
        XCTAssertFalse(InteractionMotion.enabled)
        let layer = CALayer()
        InteractionMotion.appear(on: layer, duration: 0.2)
        XCTAssertTrue((layer.animationKeys() ?? []).isEmpty)
    }
    func testRenderSetupPreview() throws {
        guard let folder = ProcessInfo.processInfo.environment["CSL_PREVIEW_DIR"] else { throw XCTSkip("Visual review only") }
        _ = NSApplication.shared
        PixelFont.registerBundledFonts()
        let root = SetupRootView(frame: CGRect(x: 0, y: 0, width: SetupLayout.windowWidth, height: SetupLayout.windowHeight))
        root.brand = "CSL"; root.logoText = "CSL"
        root.rowButtons = (0..<5).map { _ in PixelButton(title: "EINRICHTEN", style: .accent) }
        for button in root.rowButtons { if let button { root.addSubview(button) } }
        root.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(root.bitmapImageRepForCachingDisplay(in: root.bounds))
        root.cacheDisplay(in: root.bounds, to: bitmap)
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: folder).appendingPathComponent("emoji-setup.png"))
    }
}
