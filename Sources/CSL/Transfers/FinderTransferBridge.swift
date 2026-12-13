import AppKit
import ApplicationServices

/// A usable tap is the final authority; Accessibility can itself allow event
/// access even when the separate listen-event preflight reports false.
enum FinderTransferConnectionState: Equatable {
    case disabled, accessibilityRequired, inputMonitoringRequired, tapUnavailable, connected
    static func resolve(enabled: Bool, accessibility: Bool, listenAccess: Bool, tapActive: Bool) -> Self {
        guard enabled else { return .disabled }
        guard accessibility else { return .accessibilityRequired }
        if tapActive { return .connected }
        return listenAccess ? .tapUnavailable : .inputMonitoringRequired
    }
    var description: String {
        switch self {
        case .disabled: return "Finder-Integration deaktiviert"
        case .accessibilityRequired: return "Finder: CSL unter Datenschutz → Bedienungshilfen freigeben"
        case .inputMonitoringRequired: return "Finder: CSL unter Datenschutz → Eingabeüberwachung freigeben"
        case .tapUnavailable: return "Finder-Verbindung fehlgeschlagen · Verbindung erneut prüfen"
        case .connected: return "Finder aktiv · ⌘V kopiert · ⌥⌘V verschiebt"
        }
    }
}

/// Only file paste in Finder is intercepted. Permission changes reconnect on
/// activation/wake; permission or focus failures remain visible in CSL.
final class FinderTransferBridge {
    static let shared = FinderTransferBridge()
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var suppressedV = false
    private var pastePending = false
    private let resolutionQueue = DispatchQueue(label: "csl.finder.resolve", qos: .userInitiated)
    private static let replayMarker: Int64 = 0x43534C5041535445
    private var started = false
    private var workspaceObservers: [NSObjectProtocol] = []
    private var applicationObserver: NSObjectProtocol?
    private var lastPublishedStatus: String?
    private var lastIssue: String?
    var onPaste: (([URL], TransferMode, URL) -> Void)?
    var onError: ((String) -> Void)?
    var onStatus: (() -> Void)?
    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "CSLFinderTransfers") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "CSLFinderTransfers")
            refreshConnection()
        }
    }
    var connectionState: FinderTransferConnectionState {
        FinderTransferConnectionState.resolve(enabled: enabled, accessibility: AXIsProcessTrusted(),
            listenAccess: CGPreflightListenEventAccess(), tapActive: tapIsActive)
    }
    var needsAttention: Bool { !ready || lastIssue != nil }
    var statusText: String { ready ? (lastIssue ?? connectionState.description) : connectionState.description }
    var ready: Bool { connectionState == .connected }
    private var tapIsActive: Bool {
        guard let tap, CFMachPortIsValid(tap) else { return false }
        return CGEvent.tapIsEnabled(tap: tap)
    }

    func start() {
        guard !started else { refreshConnection(); return }
        started = true
        refreshConnection()
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didWakeNotification] {
            workspaceObservers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.refreshConnection()
            })
        }
        applicationObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.refreshConnection()
        }
    }

    func refreshConnection() {
        guard enabled, AXIsProcessTrusted() else {
            stopTap(); publishStatus(); return
        }
        if let tap, !CFMachPortIsValid(tap) { stopTap() }
        if let tap, !CGEvent.tapIsEnabled(tap: tap) { CGEvent.tapEnable(tap: tap, enable: true) }
        if tap == nil { install() }
        publishStatus()
    }

    func requestAccess() {
        UserDefaults.standard.set(true, forKey: "CSLFinderTransfers")
        lastIssue = nil
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        let accessibility = AXIsProcessTrustedWithOptions(options)
        if !accessibility {
            openPrivacyPane("Privacy_Accessibility")
        } else if !CGPreflightListenEventAccess() && !tapIsActive {
            _ = CGRequestListenEventAccess()
            openPrivacyPane("Privacy_ListenEvent")
        }
        // A retry must also recreate a valid-but-stale tap after a TCC change.
        stopTap()
        refreshConnection()
    }

    private func openPrivacyPane(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + pane) { NSWorkspace.shared.open(url) }
    }
    private func publishStatus() {
        let text = statusText
        guard text != lastPublishedStatus else { return }
        lastPublishedStatus = text
        Log.always("CSL Finder: \(text)")
        // Event-tap callbacks must not synchronously rebuild a SwiftUI window.
        DispatchQueue.main.async { [weak self] in self?.onStatus?() }
    }
    private func noteIssue(_ text: String) { lastIssue = text; publishStatus() }

    private func install() {
        let mask = (CGEventMask(1) << CGEventType.keyDown.rawValue) | (CGEventMask(1) << CGEventType.keyUp.rawValue)
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
            options: .defaultTap, eventsOfInterest: mask, callback: { _, type, event, pointer in
                guard let pointer else { return Unmanaged.passUnretained(event) }
                return Unmanaged<FinderTransferBridge>.fromOpaque(pointer).takeUnretainedValue().handle(type, event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else { CFMachPortInvalidate(tap); return }
        self.tap = tap; self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            suppressedV = false
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            DispatchQueue.main.async { [weak self] in self?.refreshConnection() }
            return Unmanaged.passUnretained(event)
        }
        if event.getIntegerValueField(.eventSourceUserData) == Self.replayMarker { return Unmanaged.passUnretained(event) }
        guard enabled, event.getIntegerValueField(.keyboardEventKeycode) == 9 else { return Unmanaged.passUnretained(event) }
        if type == .keyUp, suppressedV { suppressedV = false; return nil }
        guard type == .keyDown else { return Unmanaged.passUnretained(event) }
        if suppressedV { return nil }
        let flags = event.flags.intersection([.maskCommand, .maskAlternate, .maskShift, .maskControl])
        guard flags == .maskCommand || flags == [.maskCommand, .maskAlternate],
              let front = NSWorkspace.shared.frontmostApplication, front.bundleIdentifier == "com.apple.finder" else {
            return Unmanaged.passUnretained(event)
        }
        // Never send synchronous AX / pasteboard IPC from an event tap. Finder
        // can take longer than the OS tap deadline, particularly with Option held.
        guard !pastePending, let original = event.copy() else { return nil }
        pastePending = true
        suppressedV = true
        let pid = front.processIdentifier
        let requestedAt = ProcessInfo.processInfo.systemUptime
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let files = FinderTransferClipboard.fileURLs(from: .general)
            guard !files.isEmpty else { self.replay(original, to: pid); return }
            self.resolutionQueue.async { [weak self] in
                guard let self else { return }
                do {
                    let role = try Self.focusedRole(pid: pid)
                    let context = Self.windowContext(pid: pid)
                    guard let mode = FinderTransferPolicy.mode(flags: flags, bundleID: "com.apple.finder",
                                                               focusedRole: role, hasFiles: true) else {
                        DispatchQueue.main.async { self.replay(original, to: pid) }
                        return
                    }
                    let destination = try Self.finderDestination()
                    guard context == Self.windowContext(pid: pid) else {
                        throw TransferFailure("Finder-Ordner hat sich während der Anfrage geändert. Bitte erneut einfügen.")
                    }
                    DispatchQueue.main.async {
                        self.pastePending = false
                        // Do not start a transfer into a window changed while resolving.
                        guard self.enabled, ProcessInfo.processInfo.systemUptime - requestedAt < 3,
                              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
                            self.onError?("Finder-Anfrage hat zu lange gedauert oder der Fokus hat sich geändert. Nach einer Freigabe bitte im gewünschten Zielordner erneut einfügen.")
                            return
                        }
                        self.lastIssue = nil
                        self.publishStatus()
                        self.onPaste?(files, mode, destination)
                    }
                } catch {
                    DispatchQueue.main.async {
                        self.pastePending = false
                        self.noteIssue(error.localizedDescription)
                        self.onError?(error.localizedDescription)
                    }
                }
            }
        }
        return nil
    }

    private func replay(_ original: CGEvent, to pid: pid_t) {
        pastePending = false
        // Target the originating Finder process, never an app activated meanwhile.
        original.setIntegerValueField(.eventSourceUserData, value: Self.replayMarker)
        original.postToPid(pid)
        if let up = original.copy() {
            up.type = .keyUp
            up.postToPid(pid)
        }
    }

    private static func focusedRole(pid: pid_t) throws -> String {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1)
        var focused: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused)
        guard result == .success, let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else {
            throw TransferFailure("Finder-Fokus nicht erreichbar. Bitte Verbindung prüfen und erneut einfügen.")
        }
        let element = unsafeBitCast(focused, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(element, 1)
        var role: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role) == .success,
              let role = role as? String else {
            throw TransferFailure("Finder-Fokus antwortet nicht. Bitte erneut einfügen.")
        }
        return role
    }

    private struct WindowContext: Equatable {
        let window: AXUIElement?
        let title: String?
        let location: String?
        static func == (lhs: Self, rhs: Self) -> Bool {
            let sameWindow: Bool
            if let a = lhs.window, let b = rhs.window { sameWindow = CFEqual(a, b) }
            else { sameWindow = lhs.window == nil && rhs.window == nil }
            return sameWindow && lhs.title == rhs.title && lhs.location == rhs.location
        }
    }

    private static func windowContext(pid: pid_t) -> WindowContext {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return WindowContext(window: nil, title: nil, location: nil)
        }
        let window = unsafeBitCast(value, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(window, 0.3)
        func attribute(_ name: String) -> String? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(window, name as CFString, &value) == .success else { return nil }
            if let url = value as? URL { return url.absoluteString }
            return value as? String
        }
        return WindowContext(window: window, title: attribute(kAXTitleAttribute),
                             location: attribute(kAXDocumentAttribute) ?? attribute(kAXURLAttribute))
    }

    private static func finderDestination() throws -> URL {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", "tell application \"Finder\"\nif (count of windows) is 0 then\nreturn POSIX path of (desktop as alias)\nelse\nreturn POSIX path of (target of front window as alias)\nend if\nend tell"]
        let output = Pipe()
        process.standardOutput = output; process.standardError = output
        try process.run()
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 20, execute: timeout)
        defer { timeout.cancel() }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, let path = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .newlines), !path.isEmpty else {
            throw TransferFailure("Finder-Ziel konnte nicht gelesen werden. Bitte CSL unter Datenschutz → Automation für Finder erlauben und einen normalen Zielordner öffnen.\n" + (String(data: data, encoding: .utf8) ?? ""))
        }
        return URL(fileURLWithPath: path, isDirectory: true)
    }
    private func stopTap() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        tap = nil; source = nil; suppressedV = false
    }
    func stop() {
        stopTap()
        for observer in workspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        workspaceObservers.removeAll()
        if let applicationObserver { NotificationCenter.default.removeObserver(applicationObserver) }
        applicationObserver = nil; started = false
    }
}

enum FinderTransferPolicy {
    static func mode(flags: CGEventFlags, bundleID: String?, focusedRole: String?, hasFiles: Bool) -> TransferMode? {
        let modifiers = flags.intersection([.maskCommand, .maskAlternate, .maskShift, .maskControl])
        guard bundleID == "com.apple.finder", hasFiles, let focusedRole,
              modifiers == .maskCommand || modifiers == [.maskCommand, .maskAlternate],
              !["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(focusedRole) else { return nil }
        return modifiers.contains(.maskAlternate) ? .move : .copy
    }
}

/// Finder/file managers may offer either URL objects or the legacy filename
/// list. Clipboard text and web URLs are never interpreted as file copies.
enum FinderTransferClipboard {
    static let legacyFiles = NSPasteboard.PasteboardType("NSFilenamesPboardType")
    static func fileURLs(from pasteboard: NSPasteboard) -> [URL] {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        let modern = decode(urls: urls, legacyPaths: nil)
        if !modern.isEmpty { return modern }
        return decode(urls: nil, legacyPaths: pasteboard.propertyList(forType: legacyFiles) as? [String])
    }
    static func decode(urls: [URL]?, legacyPaths: [String]?) -> [URL] {
        let valid = (urls ?? []).filter { $0.isFileURL && $0.path.hasPrefix("/") && !$0.path.contains("\0") }
        if !valid.isEmpty { return valid }
        return (legacyPaths ?? []).filter { $0.hasPrefix("/") && !$0.contains("\0") }.map { URL(fileURLWithPath: $0) }
    }
}
