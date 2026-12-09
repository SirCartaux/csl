import XCTest
import AppKit
import CSLDesign
@testable import CSL

@MainActor
final class DesignSystemTests: XCTestCase {
    func testSelectionFeedbackReusesItsLayerAndHonorsMotionOff() throws {
        let previous = CSLAppearance.motionProvider
        defer { CSLAppearance.motionProvider = previous }
        let view = NSView(frame: CGRect(x: 0, y: 0, width: 400, height: 500))
        view.wantsLayer = true
        let feedback = CSLSelectionFeedback()
        CSLAppearance.motionProvider = { true }
        for index in 0..<300 {
            feedback.update(in: view, rect: CGRect(x: 6, y: CGFloat(index % 10) * 42 + 2, width: 388, height: 38))
        }
        let layers = try XCTUnwrap(view.layer?.sublayers)
        XCTAssertEqual(layers.count, 1)
        XCTAssertNotNil(layers[0].animation(forKey: "selectionMove"))
        CSLAppearance.motionProvider = { false }
        feedback.update(in: view, rect: CGRect(x: 6, y: 2, width: 388, height: 38))
        XCTAssertTrue((layers[0].animationKeys() ?? []).isEmpty)
        feedback.update(in: view, rect: nil)
        XCTAssertEqual(layers[0].opacity, 0)
    }
    func testSharedGlyphsHaveCompleteTenPixelRows() {
        let icons: [CSLGlyph] = [.folder, .copy, .move, .pause, .play, .shield, .drive, .check, .close, .plus, .smiley, .power]
        for icon in icons {
            XCTAssertEqual(icon.bitmap.count, 10)
            XCTAssertTrue(icon.bitmap.allSatisfy { $0.count == 10 && $0.allSatisfy { $0 == "." || $0 == "#" } }, icon.rawValue)
        }
    }
    func testTransferWindowKeepsItsOwnChromeAndCanBecomeKey() throws {
        _ = NSApplication.shared
        let window = try XCTUnwrap(TransferWindowController.shared.window)
        XCTAssertFalse(window.styleMask.contains(.titled))
        XCTAssertFalse(window.isOpaque)
        XCTAssertFalse(window.hasShadow)
        XCTAssertTrue(window.canBecomeKey)
        XCTAssertTrue(window.styleMask.contains(.resizable))
    }

    func testRenderLauncherSettingsAndClipboard() throws {
        guard let folder = ProcessInfo.processInfo.environment["CSL_PREVIEW_DIR"] else {
            throw XCTSkip("Set CSL_PREVIEW_DIR for visual review.")
        }
        _ = NSApplication.shared
        PixelFont.registerBundledFonts()
        let controller = SearchViewController()
        controller.view.frame = CGRect(x: 0, y: 0, width: 764, height: 320)
        let results = ["DESIGN", "TRANSFERS", "CSL SETTINGS"].enumerated().map { index, title in
            SearchResult(id: "fixture-\(index)", title: title, subtitle: "CSL · VISUAL REVIEW", kind: .command,
                         icon: .glyph(index == 1 ? .copy : .folder), score: 100, titleMatch: [], action: .run {})
        }
        controller.apply(results: results, isSearching: false)
        controller.view.frame.size.height = controller.preferredContentHeight + 64
        try render(controller.view, name: "launcher", folder: folder)
        let sections: [SettingsSection.Type] = [FoldersSection.self, IgnoreSection.self, WebsitesSection.self,
            AliasSection.self, ShortcutSection.self, AnimationSection.self, GeneralSection.self]
        for index in sections.indices {
            let root = SettingsRootView(frame: CGRect(origin: .zero, size: SettingsLayout.windowSize))
            root.layoutSubtreeIfNeeded()
            let section: SettingsSection
            switch index {
            case 0: section = FoldersSection(frame: root.contentContainer.bounds)
            case 1: section = IgnoreSection(frame: root.contentContainer.bounds)
            case 2: section = WebsitesSection(frame: root.contentContainer.bounds)
            case 3: section = AliasSection(frame: root.contentContainer.bounds)
            case 4: section = ShortcutSection(frame: root.contentContainer.bounds)
            case 5: section = AnimationSection(frame: root.contentContainer.bounds)
            default: section = GeneralSection(frame: root.contentContainer.bounds)
            }
            root.sidebar.selectedIndex = index
            root.contentContainer.addSubview(section)
            section.reload()
            try render(root, name: "settings-\(index)", folder: folder)
        }
        let row = ClipboardEntryRowView(frame: CGRect(x: 0, y: 0, width: 700, height: 68))
        let entry = ClipboardEntry(id: UUID(), kind: .text, createdAt: Date(), fingerprint: "fixture", pinned: true,
            text: "CSL · Shared pixel design", filePaths: nil, blobName: nil, byteSize: 1024, sourceApp: "CSL", imageWidth: nil, imageHeight: nil)
        row.configure(with: entry, selected: true, thumbnail: nil)
        try render(row, name: "clipboard-row", folder: folder)
    }
    private func render(_ view: NSView, name: String, folder: String) throws {
        view.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
    }
}
