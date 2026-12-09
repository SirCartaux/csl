import AppKit
import ApplicationServices
import QuartzCore
import ServiceManagement

/// The embedded character picker. CSL owns the menu bar icon, launch-at-login
/// and the app lifecycle; this object owns the Fn key, the floating panel and
/// the permission setup window.
public final class EmojiPickerFeature {
    public let brand: String
    /// Called on the main thread when the picker panel appears or finishes hiding.
    public var onVisibilityChanged: ((Bool) -> Void)?
    /// When CSL's outside-click tap is available it handles the close/replay.
    /// Otherwise this feature keeps a simple close-on-outside-click fallback.
    public var outsideClickThroughEnabled = false

    private let store = EmojiStore.shared
    private var panel: CharacterPanel?
    private var viewController: PickerViewController?
    private var globeMonitor: GlobeKeyMonitor?
    private var lastExternalApp: NSRunningApplication?
    private var targetPID: pid_t = 0
    private var lastAnchor: CaretAnchor?
    private var mouseMonitor: Any?
    private var escapeMonitor: Any?
    private var workspaceObserver: NSObjectProtocol?
    private var isClosing = false
    private var pendingHide: DispatchWorkItem?
    private var accessRecovery = InputPermissionRecovery()
    private var applicationObserver: NSObjectProtocol?
    private var didStart = false
    private var didPrewarm = false

    public init(brand: String = "CSL") {
        self.brand = brand
    }

    deinit {
        stop()
    }

    // MARK: - Public state

    public var isVisible: Bool { panel?.isVisible == true }
    public var panelWindow: NSWindow? { panel }
    public var setupWindow: NSWindow? { SetupWindowController.shared.nsWindow }
    public var accessibilityGranted: Bool { CaretLocator.isTrusted }
    public var inputMonitoringGranted: Bool { GlobeKeyMonitor.inputMonitoringGranted() }
    public var fnDetection: String { globeMonitor?.sourceDescription ?? "WAITING" }
    public var systemGlobeKeyHandedOver: Bool { SystemGlobeKey.usageType() == 0 }

    public var needsSetup: Bool {
        !accessibilityGranted || !inputMonitoringGranted || !systemGlobeKeyHandedOver
    }

    public var statusSummary: String {
        let globe = systemGlobeKeyHandedOver ? "GLOBE READY" : "GLOBE SETUP"
        let ax = accessibilityGranted ? "A11Y OK" : "A11Y MISSING"
        let input = inputMonitoringGranted ? "INPUT OK" : "INPUT MISSING"
        return "\(fnDetection) · \(globe) · \(ax) · \(input)"
    }

    // MARK: - Lifecycle

    public func start(showSetupIfNeeded: Bool = true) {
        guard !didStart else { return }
        didStart = true
        AppPaths.prepare()
        store.load()
        buildPanel()
        installGlobalMonitors()
        installGlobeMonitor()
        observeWorkspace()
        prewarm()
        Log.debug("EmojiPickerFeature started (\(brand))")

        if showSetupIfNeeded, needsSetup {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { [weak self] in
                guard let self, self.needsSetup, !self.isVisible else { return }
                self.showSetup()
            }
        }
    }

    public func stop() {
        pendingHide?.cancel()
        pendingHide = nil
        globeMonitor?.stop()
        globeMonitor = nil
        store.flush()
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        mouseMonitor = nil
        escapeMonitor = nil
        if let workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
        }
        workspaceObserver = nil
        SetupWindowController.shared.close()
        if panel?.isVisible == true { onVisibilityChanged?(false) }
        panel?.orderOut(nil)
        panel = nil
        viewController = nil
        if let applicationObserver { NotificationCenter.default.removeObserver(applicationObserver) }
        applicationObserver = nil
        accessRecovery = InputPermissionRecovery()
        didStart = false
        didPrewarm = false
    }

    /// The picker window only receives typing while its app owns the keyboard;
    /// the previous app is restored by the caller when the picker hides.
    private func activate() {
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    // MARK: - Panel

    public func show() {
        if !didStart { start(showSetupIfNeeded: false) }
        refreshConnections()
        guard let panel, let viewController else { return }
        if isClosing {
            pendingHide?.cancel()
            pendingHide = nil
            panel.contentView?.layer?.removeAllAnimations()
            panel.contentView?.layer?.opacity = 1
            isClosing = false
        }
        if panel.isVisible {
            panel.makeKey()
            activate()
            viewController.focus()
            return
        }

        let started = CACurrentMediaTime()
        captureTarget()
        viewController.prepareForShow()
        position(anchor: lastAnchor)

        panel.contentView?.layer?.removeAllAnimations()
        panel.contentView?.layer?.opacity = 1
        panel.alphaValue = 1
        panel.makeKeyAndOrderFront(nil)
        activate()
        viewController.focus()
        // Activation and key status settle one run loop turn later.
        DispatchQueue.main.async { [weak self] in
            guard let self, let panel = self.panel, panel.isVisible else { return }
            panel.makeKey()
            self.viewController?.focus()
        }
        if let layer = panel.contentView?.layer {
            InteractionMotion.appear(on: layer, duration: 0.09)
        }
        Log.debug(String(
            format: "emoji panel shown in %.1f ms (target pid %d, frame %@)",
            (CACurrentMediaTime() - started) * 1000,
            targetPID,
            NSStringFromRect(panel.frame)
        ))
        onVisibilityChanged?(true)
    }

    /// Test / integration entry point. All arguments are optional.
    public func show(query: String? = nil, category: String? = nil, skinTone: Int? = nil) {
        show()
        guard let viewController else { return }
        if let category { viewController.setCategory(named: category) }
        if let query, !query.isEmpty { viewController.setSearchText(query) }
        if let skinTone { viewController.setSkinTone(skinTone) }
        viewController.focus()
    }

    public func hide(animated: Bool = true) {
        guard let panel, panel.isVisible, !isClosing || !animated else { return }
        pendingHide?.cancel()
        pendingHide = nil
        isClosing = true
        viewController?.prepareForHide()
        let finish = { [weak self] in
            guard let self else { return }
            self.panel?.orderOut(nil)
            self.panel?.contentView?.layer?.removeAllAnimations()
            self.panel?.contentView?.layer?.opacity = 1
            self.targetPID = 0
            self.pendingHide = nil
            self.isClosing = false
            Log.debug("emoji panel hidden")
            self.onVisibilityChanged?(false)
        }

        if animated, InteractionMotion.enabled, let layer = panel.contentView?.layer {
            InteractionMotion.disappear(on: layer, duration: 0.07)
            let work = DispatchWorkItem(block: finish)
            pendingHide = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
        } else {
            finish()
        }
    }

    public func toggle() {
        if isVisible {
            hide()
        } else {
            show()
        }
    }

    public func showSetup() {
        if !didStart { start(showSetupIfNeeded: false) }
        refreshConnections(force: true)
        hide()
        SetupWindowController.shared.brand = brand
        SetupWindowController.shared.show(
            status: currentSetupStatus(),
            actions: currentSetupActions()
        )
    }

    @discardableResult
    public func handOverGlobeKey() -> Bool {
        SystemGlobeKey.setToDoNothing()
    }

    // MARK: - Build

    private func buildPanel() {
        let viewController = PickerViewController()
        viewController.brand = brand
        viewController.view.frame = NSRect(
            x: 0,
            y: 0,
            width: Theme.windowWidth,
            height: Theme.windowHeight
        )
        viewController.onClose = { [weak self] in
            self?.hide()
        }
        viewController.onReturnToTarget = { [weak self] keyCode, flags in
            self?.returnToTarget(keyCode: keyCode, flags: flags)
        }
        viewController.onInsert = { [weak self] item, text in
            self?.insert(item: item, text: text) ?? false
        }
        self.viewController = viewController

        let panel = CharacterPanel()
        panel.onBecomeKey = { [weak self] in
            self?.viewController?.focus()
        }
        panel.contentViewController = viewController
        panel.setContentSize(NSSize(width: Theme.windowWidth, height: Theme.windowHeight))
        self.panel = panel
        Log.debug("emoji panel built \(Theme.windowWidth)x\(Theme.windowHeight)")
    }

    private func prewarm() {
        guard let panel, let viewController, !didPrewarm else { return }
        didPrewarm = true
        viewController.prewarm()
        position(anchor: nil)
        panel.alphaValue = 0.01
        panel.orderFrontRegardless()
        panel.orderOut(nil)
        panel.alphaValue = 1
        panel.contentView?.layer?.opacity = 1
        Log.debug("emoji panel prewarmed")
    }

    private func captureTarget() {
        let front = NSWorkspace.shared.frontmostApplication
        if let front, front.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            lastExternalApp = front
        }
        let preferred = lastExternalApp?.processIdentifier
        lastAnchor = CaretLocator.capture(preferredPID: preferred)

        var pid = lastAnchor?.pid ?? preferred ?? 0
        if pid == ProcessInfo.processInfo.processIdentifier {
            pid = preferred ?? 0
        }
        targetPID = pid
        Log.debug("emoji target: \(lastExternalApp?.localizedName ?? "nil") pid=\(pid) anchor=\(String(describing: lastAnchor?.axRect))")
    }

    private func position(anchor: CaretAnchor?) {
        guard let panel else { return }
        let frame = PickerPositioner.frame(anchor: anchor, windowSize: panel.frame.size)
        panel.setFrame(frame, display: false)
    }

    private func returnToTarget(keyCode: UInt16, flags: NSEvent.ModifierFlags) {
        let pid = targetPID
        // Close synchronously before forwarding; never insert the highlighted
        // emoji implicitly or wait for the picker's closing animation.
        hide(animated: false)
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier,
              NSRunningApplication(processIdentifier: pid)?.isTerminated == false else { return }
        if !TextInjector.sendReturn(keyCode: keyCode, flags: flags, into: pid) {
            NSSound.beep()
        }
    }

    private func insert(item: EmojiItem, text: String) -> Bool {
        guard targetPID > 0,
              targetPID != ProcessInfo.processInfo.processIdentifier,
              NSRunningApplication(processIdentifier: targetPID) != nil else {
            TextInjector.copyToPasteboard(text)
            return false
        }
        let ok = TextInjector.insert(text, into: targetPID)
        if !ok {
            TextInjector.copyToPasteboard(text)
        }
        Log.debug("emoji insert \(item.text) -> pid \(targetPID) ok=\(ok)")
        return ok
    }

    // MARK: - Fn / Globe key

    private func installGlobeMonitor() {
        let monitor = GlobeKeyMonitor()
        monitor.onFnDown = {
            Log.debug("emoji Fn down")
        }
        monitor.onFnUp = { [weak self] usedAsModifier in
            guard !usedAsModifier else {
                Log.debug("emoji Fn released after modifier use — ignore")
                return
            }
            DispatchQueue.main.async {
                self?.toggle()
            }
        }
        monitor.start()
        globeMonitor = monitor
        _ = accessRecovery.observe(currentInputPermissions)
    }

    private var currentInputPermissions: InputPermissionState {
        InputPermissionState(accessibility: accessibilityGranted, inputMonitoring: inputMonitoringGranted)
    }

    public func refreshConnections(force: Bool = false) {
        guard didStart else { return }
        let changed = accessRecovery.observe(currentInputPermissions)
        guard changed || force else { return }
        globeMonitor?.stop()
        globeMonitor?.start()
        Log.debug("emoji input connections refreshed: \(statusSummary)")
    }

    private func installGlobalMonitors() {
        // With the CSL event tap active, left clicks are swallowed there and
        // replayed afterwards. This monitor remains as a fallback for systems
        // where the tap is unavailable, and always handles secondary clicks.
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            guard let self, self.isVisible else { return }
            let point = NSEvent.mouseLocation
            guard !(self.panel?.frame.contains(point) ?? false) else { return }
            if event.type == .leftMouseDown, self.outsideClickThroughEnabled { return }
            Log.debug("emoji panel outside click")
            self.hide()
        }

        escapeMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isVisible else { return }
            switch event.keyCode {
            case 36, 76:
                // The original app already receives this global event. Close
                // only; forwarding it here would submit the message twice.
                self.hide(animated: false)
            case 53:
                self.hide()
            default:
                break
            }
        }
    }

    private func observeWorkspace() {
        applicationObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.refreshConnections()
        }
        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            lastExternalApp = front
        }
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self,
                  let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            guard app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
            self.refreshConnections()
            self.lastExternalApp = app
            if self.isVisible, app.processIdentifier != self.targetPID {
                self.hide()
            }
        }
    }

    // MARK: - Setup

    private func currentSetupStatus() -> SetupStatus {
        SetupStatus(
            accessibility: accessibilityGranted,
            inputMonitoring: inputMonitoringGranted,
            fnUsageType: SystemGlobeKey.usageType(),
            fnSource: fnDetection,
            launchAtLogin: SMAppService.mainApp.status == .enabled
        )
    }

    private func currentSetupActions() -> SetupActions {
        SetupActions(
            requestAccessibility: { [weak self] in
                _ = CaretLocator.requestAccessibility()
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                    NSWorkspace.shared.open(url)
                }
                self?.refreshSetupSoon()
            },
            openAccessibility: {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                    NSWorkspace.shared.open(url)
                }
            },
            openInputMonitoring: {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
                    NSWorkspace.shared.open(url)
                }
                GlobeKeyMonitor.requestInputMonitoringIfNeeded()
            },
            openKeyboardSettings: {
                if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
                    NSWorkspace.shared.open(url)
                }
            },
            disableGlobeKey: { [weak self] in
                let ok = SystemGlobeKey.setToDoNothing()
                self?.refreshSetupSoon()
                return ok
            },
            testPicker: { [weak self] in
                SetupWindowController.shared.close()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    self?.show()
                }
            },
            toggleLaunchAtLogin: { [weak self] in
                self?.toggleLaunchAtLogin()
            },
            close: {
                SetupWindowController.shared.close()
            },
            statusProvider: { [weak self] in
                self?.refreshConnections()
                return self?.currentSetupStatus() ?? SetupStatus(
                    accessibility: CaretLocator.isTrusted,
                    inputMonitoring: GlobeKeyMonitor.inputMonitoringGranted(),
                    fnUsageType: SystemGlobeKey.usageType(),
                    fnSource: "WAITING",
                    launchAtLogin: SMAppService.mainApp.status == .enabled
                )
            }
        )
    }

    private func refreshSetupSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self else { return }
            self.refreshConnections()
            SetupWindowController.shared.refresh(status: self.currentSetupStatus())
        }
    }

    private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            Log.debug("emoji login item failed: \(error)")
        }
        refreshSetupSoon()
    }
}
