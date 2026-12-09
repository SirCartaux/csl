import AppKit
import QuickLookUI

final class SearchViewController: NSViewController {
    var engine: SearchEngine?

    var onClose: (() -> Void)?
    var onPaste: (() -> Void)?
    var onChoose: ((SearchResult, Bool) -> Void)?
    var onDragOut: ((SearchResult) -> Void)?
    var onDragDismiss: (() -> Void)?

    let searchField = PixelTextField(frame: .zero)

    private let rootView = RootView()
    private let scrollView = ResultScrollView()
    private let tableView = ResultTableView()
    private let glowView = GlowView(frame: .zero)
    private let resizeHandle = ResizeHandleView()
    private let placeholderView = SearchPlaceholderView()
    private let searchActivity = PixelActivityView()
    private let searchPrompt = SearchPromptView(frame: .zero)
    let commandRecognition = CommandRecognitionView(frame: .zero)
    let completionView = SearchCompletionView(frame: .zero)
    private var pendingNavigationOffset: Int?
    private let clipboardButton = ClipboardHeaderButton(frame: .zero)
    private let clipboardView = ClipboardHistoryListView(frame: .zero)
    private var clipboardMode = false
    private let functionGraph = FunctionGraphView()
    private var pinchAnchor: NSPoint?
    private lazy var graphPinch = NSMagnificationGestureRecognizer(target: self, action: #selector(handleGraphPinch(_:)))
    private let calculatorHint = CalculatorHintView(frame: .zero)
    private var displayedQuery = ""
    private var reservedResultRows = 0
    private var lastQueryEdit: CFTimeInterval = 0
    private var queryWork: DispatchWorkItem?
    private var resultsAreCurrent: Bool { displayedQuery == searchField.stringValue }
    private let interactionEffects = InteractionEffectsView(frame: .zero)
    private var pixelOpenWork: DispatchWorkItem?
    private var pixelCloseWork: DispatchWorkItem?
    private var pixelRevealActive = false
    private var pixelClosing = false
    private var resultGlows: [NSView] = []
    private var resultGlowWork: DispatchWorkItem?

    private var results: [SearchResult] = []
    private var selectedIndex = 0
    private var resetSelectionOnNextUpdate = false
    private var userNavigated = false
    private var userScrolledResults = false
    private var indexWasScanning = false
    private var pendingResultFlash = false
    private var calculatorCopyText: String?
    private var launchingResultID: String?
    private var launchPulseView: LaunchPulseView?
    private var isolatedLaunchRow: ResultRowView?
    private var launchHiddenViews: [(NSView, Bool)] = []
    private var pendingOpenAfterSearch = false
    private var pendingOpenReveal = false
    private var suppressClick = false
    private(set) var isDraggingResult = false
    private var contextResultID: String?
    private var statusWorkItem: DispatchWorkItem?
    private var isNavigatingResults = false
    private var previewURL: URL?
    private var previewIsOpen = false
    private var quickLookMonitor: Any?
    private var draggedResult: SearchResult?
    private var deferredResults: (results: [SearchResult], isSearching: Bool, query: String)?
    private var deferredIndexProgress: (scanned: Int, total: Int, done: Bool)?
    private var storageTimer: Timer?

    var isPreviewing: Bool { previewIsOpen }
    private(set) var isPresentingAliasPrompt = false

    var animationsEnabled: Bool {
        InteractionMotion.enabled
    }

    /// Retain the saved speed preference with the new transition durations.
    private var pixelTimeScale: Double {
        1 / SettingsStore.shared.pixelAnimationSpeed
    }

    func dismissQuickLook() {
        guard previewIsOpen else { return }
        closeQuickLook(restoreFocus: false)
    }

    deinit {
        queryWork?.cancel()
        if let quickLookMonitor {
            NSEvent.removeMonitor(quickLookMonitor)
        }
    }

    override func loadView() {
        view = rootView
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        buildField()
        buildList()
        rootView.onOutsideClick = { [weak self] in
            self?.onClose?()
        }
        rootView.onStorageClick = { [weak self] in
            self?.showStorageMenu()
        }
        rootView.addSubview(scrollView)
        clipboardView.isHidden = true
        rootView.addSubview(clipboardView)
        clipboardView.onChange = { [weak self] count, bytes in
            guard let self else { return }
            self.rootView.clipboardCount = count
            self.rootView.clipboardBytes = bytes
            self.rootView.clipboardCapacity = ClipboardHistoryStore.maxBytes
            self.rootView.needsDisplay = true
        }
        clipboardView.onCopy = { [weak self] in
            self?.onPaste?()
        }
        rootView.addSubview(searchField)
        completionView.isHidden = true
        rootView.addSubview(completionView)
        rootView.addSubview(placeholderView)
        rootView.addSubview(searchPrompt)
        rootView.addSubview(commandRecognition)
        rootView.addSubview(glowView)

        resizeHandle.frame = rootView.bounds
        resizeHandle.autoresizingMask = [.width, .height]
        resizeHandle.onScaleChanged = { [weak self] scale in
            self?.applyLauncherScale(scale)
        }
        resizeHandle.onScaleCommitted = { [weak self] in
            self?.persistLauncherScale()
            self?.focus()
        }
        rootView.addSubview(resizeHandle, positioned: .above, relativeTo: glowView)
        rootView.addSubview(searchActivity)
        calculatorHint.wantsLayer = true
        calculatorHint.layer?.shadowColor = Theme.accent.cgColor
        calculatorHint.layer?.shadowOpacity = 0.35
        calculatorHint.layer?.shadowRadius = Theme.ls(4)
        calculatorHint.layer?.shadowOffset = .zero
        calculatorHint.isHidden = true
        calculatorHint.onCopy = { [weak self] in
            self?.copyCalculatorResult()
        }
        rootView.addSubview(calculatorHint)
        clipboardButton.onToggle = { [weak self] in
            self?.toggleClipboardMode()
        }
        rootView.addSubview(clipboardButton)
        functionGraph.isHidden = true
        rootView.addSubview(functionGraph, positioned: .below, relativeTo: resizeHandle)
        rootView.allowedTouchTypes = [.direct, .indirect]
        functionGraph.allowedTouchTypes = [.direct, .indirect]
        graphPinch.delegate = self
        graphPinch.delaysMagnificationEvents = true
        rootView.addGestureRecognizer(graphPinch)
        rootView.addSubview(interactionEffects)
        interactionEffects.onPointerMove = { [weak self] point in
            guard let self, let point, self.launchingResultID == nil, !self.rootView.graphActive else {
                self?.interactionEffects.setHover(nil)
                return
            }
            let local = self.tableView.convert(point, from: self.rootView)
            let row = self.tableView.row(at: local)
            guard self.results.indices.contains(row), Layout.listRect(in:self.view.bounds).contains(point) else {
                self.interactionEffects.setHover(nil); return
            }
            self.interactionEffects.setHover(self.rootView.convert(self.tableView.rect(ofRow:row),from:self.tableView))
        }

        engine?.onIndexProgress = { [weak self] scanned, total, done in
            guard let self, self.launchingResultID == nil else { return }
            guard !self.rootView.graphActive else {
                self.rootView.indexProgress = nil
                self.searchActivity.stop()
                return
            }
            // A drag is a native tracking loop; keep the last progress state
            // static and apply the newest callback when the drag is cancelled.
            guard !self.isDraggingResult else {
                self.deferredIndexProgress = (scanned, total, done)
                return
            }
            self.applyIndexProgress(scanned: scanned, total: total, done: done)
        }

        searchField.applyLauncherScale()
        rootView.wantsLayer = true
        scrollView.wantsLayer = true
        if let cell = searchField.cell as? NSTextFieldCell {
            cell.placeholderAttributedString = nil
        }
        placeholderView.isHidden = !searchField.stringValue.isEmpty
        glowView.scale = Theme.launcherScale
        installQuickLookMonitor()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        guard isolatedLaunchRow == nil else { return }

        let bounds = view.bounds
        let panel = Layout.panelRect(in: bounds)
        let listRect = Layout.listRect(in: bounds)
        let fieldRect = Layout.fieldRect(in: bounds)

        glowView.frame = view.bounds
        interactionEffects.frame = view.bounds
        commandRecognition.frame = view.bounds
        resizeHandle.frame = view.bounds
        scrollView.frame = listRect
        clipboardView.frame = listRect
        clipboardButton.frame = Layout.headerClipboardRect(in: bounds)
        functionGraph.frame = listRect
        functionGraph.needsDisplay = true
        searchField.frame = CGRect(
            x: panel.minX + Theme.ls(44),
            y: fieldRect.midY - Theme.ls(30) / 2,
            width: max(80, panel.width - Theme.ls(44) - Theme.ls(18)),
            height: Theme.ls(30)
        )
        placeholderView.frame = searchField.frame
        placeholderView.leftInset = searchField.cell?.titleRect(forBounds: searchField.bounds).minX ?? 0
        searchActivity.frame = Layout.footerActivityRect(in: bounds)
        let field = Layout.fieldRect(in: bounds)
        let promptUnit = Theme.ls(3)
        let promptPadding = Theme.ls(4)
        searchPrompt.frame = CGRect(
            x: field.minX + Theme.ls(20) - promptPadding,
            y: field.midY - promptUnit * 5 / 2 - promptPadding,
            width: promptUnit * 4 + promptPadding * 2,
            height: promptUnit * 5 + promptPadding * 2
        )
        updateCalculatorHint()
        updateCommandRecognition()
        updateCompletionHint()

        if let column = tableView.tableColumns.first {
            column.width = listRect.width
        }
        resizeTable()
        updateInteractionSelection(animated: false)
        view.window?.invalidateCursorRects(for: resizeHandle)
    }

    /// Reflows the launcher for a new global scale. The actual window frame is
    /// changed by the resize handle, which keeps the panel centered.
    func applyLauncherScale(_ scale: CGFloat) {
        let clamped = min(max(scale, Theme.minLauncherScale), Theme.maxLauncherScale)
        guard abs(clamped - Theme.launcherScale) > 0.0001 else { return }

        cancelPixelAnimations()
        Theme.launcherScale = clamped
        searchField.applyLauncherScale()
        placeholderView.needsDisplay = true
        glowView.scale = clamped
        tableView.rowHeight = Theme.rowHeight
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
        resizeTable()
        tableView.reloadData()
        rootView.needsDisplay = true
        glowView.needsDisplay = true
        tableView.needsDisplay = true
        resizeHandle.window?.invalidateCursorRects(for: resizeHandle)
    }

    private func persistLauncherScale() {
        SettingsStore.shared.setLauncherScale(Double(Theme.launcherScale))
    }

    private func resizeTable() {
        let listRect = Layout.listRect(in: view.bounds)
        let needed = CGFloat(results.count) * Theme.rowHeight
        tableView.frame = CGRect(
            x: 0,
            y: 0,
            width: listRect.width,
            height: max(listRect.height, needed)
        )
    }

    // MARK: - Setup

    private func buildField() {
        searchField.delegate = self
        searchField.setAccessibilityLabel("Search")
        searchField.setAccessibilityHelp("Tab selects suggestions. Right arrow completes the input. Enter opens or runs the selection. Escape closes the launcher.")
        searchField.onMouseDown = { [weak self] in
            self?.isNavigatingResults = false
            self?.completionView.isHidden = true
        }
    }

    private func buildList() {
        tableView.headerView = nil
        tableView.backgroundColor = .clear
        tableView.gridStyleMask = []
        tableView.intercellSpacing = .zero
        tableView.rowHeight = Theme.rowHeight
        tableView.usesAutomaticRowHeights = false
        tableView.selectionHighlightStyle = .none
        tableView.allowsEmptySelection = true
        tableView.allowsMultipleSelection = false
        tableView.focusRingType = .none
        tableView.usesAlternatingRowBackgroundColors = false
        if #available(macOS 11.0, *) {
            tableView.style = .plain
        }
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.dataSource = self
        tableView.delegate = self
        tableView.onClick = { [weak self] row in self?.selectResult(at: row) }
        tableView.dragItemProvider = { [weak self] row, point in
            guard let self, self.resultsAreCurrent, self.results.indices.contains(row) else { return nil }
            return ResultDragging.preparedItem(for: self.results[row], at: point)
        }
        tableView.onDragWillStart = { [weak self] row in self?.beginResultDrag(at: row) }
        tableView.onDragEnded = { [weak self] operation in self?.endResultDrag(operation: operation) }
        tableView.onTrackingEnded = { [weak self] in self?.resumeDeferredResults() }
        tableView.onDoubleClick = { [weak self] row in
            self?.openResult(at: row)
        }
        tableView.onMouseDown = { [weak self] in
            self?.suppressClick = false
        }
        tableView.contextMenuProvider = { [weak self] row in
            self?.makeContextMenu(for: row)
        }
        tableView.onScroll = { [weak self] in
            self?.userScrolledResults = true
        }
        scrollView.onUserScroll = { [weak self] in
            self?.userScrolledResults = true
        }
        tableView.setDraggingSourceOperationMask(.copy, forLocal: false)
        tableView.setDraggingSourceOperationMask(.copy, forLocal: true)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("result"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.backgroundColor = .clear
        scrollView.contentView.drawsBackground = false
        scrollView.verticalScrollElasticity = .allowed
        scrollView.horizontalScrollElasticity = .none
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
    }

    // MARK: - Presentation

    func prepareForPresentation() {
        restoreLaunchPresentation()
        startStorageRefresh()
        commandRecognition.stop()
        completionView.isHidden = true
        rootView.hasCompletion = false
        pendingNavigationOffset = nil
        deferredResults = nil
        queryWork?.cancel()
        queryWork = nil
        pendingOpenAfterSearch = false
        cancelPixelAnimations()
        clearStatus()
        rootView.indexProgress = nil
        searchActivity.stop()
        isNavigatingResults = false
        if previewIsOpen {
            closeQuickLook(restoreFocus: false)
        }
        searchField.stringValue = ""
        searchField.inlineCommand = nil
        rootView.inlineCommand = nil
        placeholderView.isHidden = false
        resetSelectionOnNextUpdate = true
        userNavigated = false
        userScrolledResults = false
        indexWasScanning = false
        pendingResultFlash = false
        calculatorHint.isHidden = true
        calculatorCopyText = nil
        launchingResultID = nil
        launchPulseView?.stop()
        launchPulseView?.removeFromSuperview()
        launchPulseView = nil
        searchField.isEditable = true
        clipboardMode = false
        clipboardButton.active = false
        clipboardView.isHidden = true
        rootView.clipboardMode = false
        rootView.clipboardCount = 0
        rootView.clipboardBytes = 0
        placeholderView.text = "TYPE TO SEARCH"
        rootView.calculatorActive = false
        rootView.graphActive = false
        searchPrompt.stop()
        functionGraph.stopInteraction()
        functionGraph.isHidden = true
        scrollView.isHidden = false
        results = []
        displayedQuery = ""
        reservedResultRows = 0
        selectedIndex = 0
        rootView.query = ""
        rootView.resultCount = 0
        rootView.isSearching = false
        tableView.reloadData()
        engine?.search("")
        refreshWindowSize()
    }

    func startGlow() {
        interactionEffects.activate()
        updateInteractionSelection(animated: false)
        glowView.startPulse()
    }

    // MARK: - Launcher transitions

    /// Prepare backing layers before the hotkey presentation path.
    func prewarmPixelAnimations() {
        rootView.wantsLayer = true
        interactionEffects.needsLayout = true
    }

    func preparePixelOpen() {
        cancelPixelAnimations()
        guard animationsEnabled, let layer = rootView.layer else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layer.opacity = 0
        CATransaction.commit()
        pixelRevealActive = true
    }

    func startPixelOpen() {
        guard animationsEnabled, pixelRevealActive, let layer = rootView.layer else { return }
        let duration = min(0.48, max(0.12, 0.24*pixelTimeScale))
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layer.opacity = 1
        CATransaction.commit()
        InteractionMotion.appear(on:layer,duration:duration)
        let work = DispatchWorkItem { [weak self] in self?.pixelRevealActive = false }
        pixelOpenWork = work
        DispatchQueue.main.asyncAfter(deadline:.now()+duration,execute:work)
    }

    func animatePixelClose(completion: @escaping () -> Void) {
        stopStorageRefresh()
        guard animationsEnabled, view.window?.isVisible == true, let layer = rootView.layer else {
            completion(); return
        }
        cancelPixelAnimations()
        pixelClosing = true
        let duration = min(0.28, max(0.07, 0.14*pixelTimeScale))
        InteractionMotion.disappear(on:layer,duration:duration)
        let work = DispatchWorkItem { [weak self] in
            self?.pixelClosing = false
            self?.pixelRevealActive = false
            completion()
        }
        pixelCloseWork = work
        DispatchQueue.main.asyncAfter(deadline:.now()+duration,execute:work)
    }

    func cancelPixelAnimations() {
        pixelOpenWork?.cancel(); pixelOpenWork = nil
        pixelCloseWork?.cancel(); pixelCloseWork = nil
        cancelResultGlows()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        rootView.layer?.removeAnimation(forKey:"launcherAppear")
        rootView.layer?.removeAnimation(forKey:"launcherDisappear")
        rootView.layer?.opacity = 1
        rootView.layer?.mask = nil
        CATransaction.commit()
        pixelRevealActive = false
        pixelClosing = false
    }

    private func updateInteractionSelection(animated: Bool) {
        guard !rootView.graphActive, results.indices.contains(selectedIndex) else {
            interactionEffects.setSelection(nil,animated:false); return
        }
        let rect = rootView.convert(tableView.rect(ofRow:selectedIndex),from:tableView)
        interactionEffects.setSelection(rect,animated:animated)
    }

    /// Every visibly new result row gets a small amber glow that fades out
    /// quickly. Existing rows are never touched.
    private func animateNewRows(_ indices: [Int]) {
        guard animationsEnabled,
              SettingsStore.shared.resultGlowEnabled,
              view.window?.isVisible == true,
              !pixelRevealActive,
              !pixelClosing,
              !indices.isEmpty else { return }

        cancelResultGlows()
        tableView.layoutSubtreeIfNeeded()

        let visible = tableView.rows(in: tableView.visibleRect)
        guard visible.location != NSNotFound else { return }
        let visibleIndices = indices.filter {
            $0 >= visible.location && $0 < NSMaxRange(visible)
        }
        guard !visibleIndices.isEmpty else { return }

        let intensity = CGFloat(SettingsStore.shared.resultGlowIntensity)
        let duration = SettingsStore.shared.resultGlowDuration
        let radius = max(3, 5 * Theme.launcherScale)

        var glows: [NSView] = []
        for index in visibleIndices {
            guard let rowView = tableView.rowView(atRow: index, makeIfNecessary: true) else { continue }
            guard rowView.bounds.width > 1, rowView.bounds.height > 1 else { continue }
            rowView.wantsLayer = true
            if let layer = rowView.layer {
                let entrance = CABasicAnimation(keyPath:"transform.translation.y")
                entrance.fromValue = Theme.ls(5); entrance.toValue = 0
                entrance.duration = 0.20
                entrance.timingFunction = CAMediaTimingFunction(name:.easeOut)
                layer.add(entrance,forKey:"resultEntrance")
            }

            let glow = ResultGlowView(frame: rowView.frame)
            glow.wantsLayer = true
            glow.layer?.shadowColor = Theme.accent.cgColor
            glow.layer?.shadowOpacity = 0.9
            glow.layer?.shadowRadius = radius
            glow.layer?.shadowOffset = .zero
            glow.layer?.opacity = 0
            tableView.addSubview(glow)

            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = intensity
            fade.toValue = 0
            fade.duration = duration
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            fade.fillMode = .both
            fade.isRemovedOnCompletion = true
            glow.layer?.add(fade, forKey: "resultGlowFade")
            glows.append(glow)
        }

        guard !glows.isEmpty else { return }
        resultGlows = glows
        let work = DispatchWorkItem { [weak self] in
            self?.cancelResultGlows()
        }
        resultGlowWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.01, execute: work)
    }

    private func cancelResultGlows() {
        resultGlowWork?.cancel()
        resultGlowWork = nil
        for glow in resultGlows {
            glow.removeFromSuperview()
        }
        resultGlows.removeAll()
    }

    @objc private func handleGraphPinch(_ recognizer: NSMagnificationGestureRecognizer) {
        guard rootView.graphActive else { return }
        if recognizer.state == .began || pinchAnchor == nil {
            pinchAnchor = recognizer.location(in: functionGraph)
        }
        if recognizer.state == .began || recognizer.state == .changed || recognizer.state == .ended,
           let anchor = pinchAnchor {
            functionGraph.magnify(by: recognizer.magnification, at: anchor)
            // The recognizer accumulates magnification; consume each delta once.
            recognizer.magnification = 0
        }
        if recognizer.state == .ended || recognizer.state == .cancelled || recognizer.state == .failed {
            pinchAnchor = nil
        }
    }

    func stopGlow() {
        commandRecognition.stop()
        completionView.isHidden = true
        pendingNavigationOffset = nil
        searchPrompt.stop()
        queryWork?.cancel()
        queryWork = nil
        pinchAnchor = nil
        interactionEffects.stop()
        functionGraph.stopInteraction()
        glowView.stopPulse()
    }

    func focus() {
        // Re-entering an already active field editor clears its pending undo
        // state. Keep that native editing session when only moving the caret.
        if searchField.currentEditor() == nil { view.window?.makeFirstResponder(searchField) }
        searchField.styleEditor()
        if let editor = searchField.currentEditor() as? NSTextView {
            let end = (searchField.stringValue as NSString).length
            editor.selectedRange = NSRange(location: end, length: 0)
        }
    }

    func setSearchText(_ text: String) {
        searchField.stringValue = text
        placeholderView.isHidden = !text.isEmpty
        controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: searchField))
        if let editor = searchField.currentEditor() as? NSTextView {
            editor.selectedRange = NSRange(location: (text as NSString).length, length: 0)
        }
    }

    var preferredContentHeight: CGFloat {
        Theme.headerHeight + Theme.fieldHeight + Theme.footerHeight + listHeight
    }

    private var listHeight: CGFloat {
        if clipboardMode { return Theme.ls(340) }
        if rootView.graphActive { return Theme.ls(340) }
        guard !results.isEmpty else { return Theme.emptyListHeight }
        let rows = max(min(results.count, Theme.maxRows), reservedResultRows)
        return max(Theme.emptyListHeight, CGFloat(rows) * Theme.rowHeight)
    }

    private func refreshWindowSize() {
        guard let window = view.window else { return }

        let height = preferredContentHeight + 2 * Theme.panelInset
        let width = Theme.panelWidth + 2 * Theme.panelInset
        guard abs(window.frame.height - height) > 0.5 || abs(window.frame.width - width) > 0.5 else {
            return
        }
        if pixelRevealActive, !pixelClosing {
            // The list grew while the open wave was still running. Drop the
            // old mask rather than reveal the new area unmasked.
            cancelPixelAnimations()
        }

        var frame = window.frame
        // Keep the top edge fixed while the list grows/shrinks.
        frame.origin.y += frame.height - height
        frame.size = NSSize(width: width, height: height)
        if let screen = window.screen {
            let visible = screen.visibleFrame
            let margin: CGFloat = 8
            frame.origin.x = min(max(frame.minX, visible.minX + margin), visible.maxX - margin - frame.width)
            frame.origin.y = min(max(frame.minY, visible.minY + margin), visible.maxY - margin - frame.height)
        }
        window.setFrame(frame, display: true, animate: false)
    }

    // MARK: - Results

    func apply(results: [SearchResult], isSearching: Bool) {
        guard launchingResultID == nil else { return }
        // Search/index callbacks may arrive inside AppKit's tracking run loop.
        // Keep the clicked identity, row geometry and window fixed until release.
        if tableView.isTrackingMouse || isDraggingResult {
            deferredResults = (results, isSearching, searchField.stringValue)
            return
        }
        guard !rootView.graphActive else { return }
        // An empty intermediate provider batch is not a new empty result set.
        // Keep the previous frame intact until replacements or a final miss arrive.
        if results.isEmpty, isSearching, !self.results.isEmpty {
            rootView.isSearching = true
            return
        }
        displayedQuery = searchField.stringValue
        let rowCount = min(results.count, Theme.maxRows)
        reservedResultRows = isSearching ? max(reservedResultRows, rowCount) : rowCount
        let previousID: String? = self.results.indices.contains(selectedIndex)
            ? self.results[selectedIndex].id
            : nil
        let visibleRows = tableView.rows(in: tableView.visibleRect)
        let previousTopID: String? = visibleRows.length > 0
            && self.results.indices.contains(visibleRows.location)
            ? self.results[visibleRows.location].id
            : nil
        let previousIDs = Set(self.results.map(\.id))
        let resultsChanged = self.results.map(\.id) != results.map(\.id)
        if resultsChanged {
            cancelResultGlows()
        }

        self.results = results

        var fulfilledPendingNavigation = false
        if resetSelectionOnNextUpdate {
            selectedIndex = 0
            resetSelectionOnNextUpdate = false
        } else if userNavigated, let previousID,
                  let index = results.firstIndex(where: { $0.id == previousID }) {
            selectedIndex = index
        } else {
            selectedIndex = 0
        }
        if results.isEmpty {
            selectedIndex = 0
            isNavigatingResults = false
            if !isSearching { pendingNavigationOffset = nil }
        } else if let offset = pendingNavigationOffset {
            fulfilledPendingNavigation = true
            selectedIndex = ((offset % results.count) + results.count) % results.count
            pendingNavigationOffset = nil
            userNavigated = true
            isNavigatingResults = true
        }

        resizeTable()
        if resultsChanged {
            tableView.reloadData()
        } else {
            // Same identities: update highlights/metadata without recycling rows.
            let visible = tableView.rows(in: tableView.visibleRect)
            if visible.location != NSNotFound {
                for row in visible.location..<min(NSMaxRange(visible), results.count) {
                    (tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? ResultRowView)?
                        .configure(with: results[row], selected: row == selectedIndex, launching: results[row].id == launchingResultID)
                }
            }
        }
        if !results.isEmpty {
            // While results stream in, keep the user's scroll position (or the
            // selected row when navigating) instead of jumping back to the top.
            if userNavigated {
                tableView.scrollRowToVisible(selectedIndex)
            } else if userScrolledResults,
                      let previousTopID,
                      let topIndex = results.firstIndex(where: { $0.id == previousTopID }) {
                tableView.scrollRowToVisible(topIndex)
            } else {
                tableView.scrollRowToVisible(selectedIndex)
            }
        }

        rootView.query = searchField.stringValue
        rootView.resultCount = results.count
        rootView.isSearching = isSearching
        updateCompletionHint()
        rootView.needsDisplay = true
        refreshWindowSize()
        if pendingResultFlash {
            pendingResultFlash = false
            rootView.flashResultCount()
            Log.debug("result count flash: \(results.count)")
        }

        if pendingOpenAfterSearch, resultsAreCurrent, !results.isEmpty || !isSearching {
            pendingOpenAfterSearch = false
            if results.isEmpty {
                NSSound.beep()
                Log.debug("queued enter: no results")
            } else {
                if !fulfilledPendingNavigation { selectedIndex = 0 }
                tableView.selectRowIndexes(IndexSet(integer: selectedIndex), byExtendingSelection: false)
                tableView.scrollRowToVisible(selectedIndex)
                Log.debug("queued enter opening result: \(results[selectedIndex].title)")
                let reveal = pendingOpenReveal
                pendingOpenReveal = false
                chooseSelected(reveal: reveal)
                return
            }
        }

        let newRows = results.indices.filter { !previousIDs.contains(results[$0].id) }
        if CACurrentMediaTime() - lastQueryEdit > 0.12 {
            animateNewRows(newRows)
        }
        updateInteractionSelection(animated: true)
        updateCompletionHint()
    }

    // MARK: - Selection

    private func moveSelection(by delta: Int) {
        pendingNavigationOffset = nil
        pendingOpenAfterSearch = false
        guard resultsAreCurrent, !rootView.graphActive, !results.isEmpty else { return }
        let next = max(0, min(results.count - 1, selectedIndex + delta))
        guard next != selectedIndex else { return }
        userNavigated = true
        isNavigatingResults = true
        selectedIndex = next
        tableView.reloadData()
        tableView.scrollRowToVisible(selectedIndex)
        updateInteractionSelection(animated: true)
        updateCompletionHint()
    }

    private func navigateWithTab(by delta: Int) {
        pendingOpenAfterSearch = false
        guard launchingResultID == nil, !rootView.graphActive, !clipboardMode else { return }
        if queryWork != nil || !resultsAreCurrent || (results.isEmpty && rootView.isSearching) {
            pendingNavigationOffset = (pendingNavigationOffset ?? (delta > 0 ? -1 : 0)) + delta
            if let work = queryWork {
                work.cancel()
                queryWork = nil
                engine?.search(searchField.stringValue)
            }
            return
        }
        guard !results.isEmpty else { return }
        let next = isNavigatingResults ? selectedIndex + delta : (delta > 0 ? 0 : results.count - 1)
        selectedIndex = ((next % results.count) + results.count) % results.count
        userNavigated = true
        isNavigatingResults = true
        tableView.reloadData()
        tableView.scrollRowToVisible(selectedIndex)
        updateInteractionSelection(animated: true)
        updateCompletionHint()
    }

    func cancelPendingOpen() {
        pendingNavigationOffset = nil
        pendingOpenAfterSearch = false
    }

    /// Open the currently selected hit immediately, even while slower file
    /// providers are still working. Only an empty/stale result set needs a wait.
    func openSelectionWhenAvailable(reveal: Bool) {
        guard launchingResultID == nil, !rootView.graphActive else { return }
        if resultsAreCurrent, results.indices.contains(selectedIndex) {
            pendingOpenAfterSearch = false
            pendingOpenReveal = false
            chooseSelected(reveal: reveal)
            return
        }
        guard queryWork != nil || !resultsAreCurrent || rootView.isSearching else { return }
        pendingOpenAfterSearch = true
        pendingOpenReveal = reveal
        Log.debug("enter queued for first matching result")
        // Enter flushes the typing debounce. The engine emits its in-memory
        // app/command results synchronously, without waiting for a file scan.
        if let work = queryWork {
            work.cancel()
            queryWork = nil
            engine?.search(searchField.stringValue)
        }
    }

    private func chooseSelected(reveal: Bool) {
        guard resultsAreCurrent, !rootView.graphActive else { return }
        guard results.indices.contains(selectedIndex) else { return }
        if case .complete(let text) = results[selectedIndex].action {
            fillSearchInput(text)
            return
        }
        Log.debug("open result: \(results[selectedIndex].title)")
        onChoose?(results[selectedIndex], reveal)
    }

    private func selectResult(at row: Int) {
        pendingOpenAfterSearch = false
        guard resultsAreCurrent, !suppressClick else { return }
        guard results.indices.contains(row) else { return }
        selectedIndex = row
        userNavigated = true
        isNavigatingResults = true
        tableView.reloadData()
        focus()
        tableView.scrollRowToVisible(row)
        updateInteractionSelection(animated: true)
        updateCompletionHint()
        Log.debug("row selected: \(row)")
    }

    private func openResult(at row: Int) {
        guard resultsAreCurrent, !suppressClick, results.indices.contains(row) else { return }
        selectedIndex = row
        tableView.reloadData()
        Log.debug("row double-clicked: \(row)")
        chooseSelected(reveal: NSEvent.modifierFlags.contains(.command))
    }

    // MARK: - Quick Look

    private func selectedFileURL() -> URL? {
        guard resultsAreCurrent, results.indices.contains(selectedIndex) else { return nil }
        let result = results[selectedIndex]
        switch result.kind {
        case .file:
            break
        default:
            return nil
        }
        switch result.action {
        case .open(let url), .reveal(let url):
            return url.isFileURL ? url : nil
        case .run, .manage, .complete:
            return nil
        }
    }

    private func installQuickLookMonitor() {
        guard quickLookMonitor == nil else { return }
        quickLookMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .scrollWheel]) { [weak self] event in
            guard let self else { return event }
            if self.isolatedLaunchRow != nil, event.window === self.view.window {
                if event.type == .keyDown, event.keyCode == 53 { self.onClose?() }
                return nil
            }
            if event.type != .keyDown {
                if event.window === self.view.window, self.view.window?.isVisible == true {
                    if event.type == .leftMouseDown {
                        self.interactionEffects.click(at:self.rootView.convert(event.locationInWindow,from:nil))
                    } else {
                        self.interactionEffects.setHover(nil)
                        DispatchQueue.main.async { [weak self] in self?.updateInteractionSelection(animated:false) }
                    }
                }
                return event
            }
            if self.view.window?.isKeyWindow == true {
                self.interactionEffects.inputPulse()
            }

            // The launcher has no main Edit menu, so handle ⌘A explicitly for
            // the search field's field editor.
            if self.view.window?.isKeyWindow == true,
               self.searchField.currentEditor() != nil,
               event.modifierFlags.contains(.command),
               event.keyCode == 0 {
                self.searchField.currentEditor()?.selectAll(nil)
                return nil
            }

            if self.clipboardMode, self.view.window?.isKeyWindow == true {
                let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
                switch event.keyCode {
                case 53: // Escape: leave clipboard mode, keep launcher open
                    self.exitClipboardMode()
                    return nil
                case 126: // Up
                    self.clipboardView.moveSelection(by: -1)
                    return nil
                case 125: // Down
                    self.clipboardView.moveSelection(by: 1)
                    return nil
                case 36, 76: // Return
                    _ = self.clipboardView.copySelected()
                    return nil
                case 35 where flags.contains(.command): // Cmd+P
                    self.clipboardView.pinSelected()
                    return nil
                case 51 where flags.contains(.command): // Cmd+Delete
                    if flags.contains(.shift) {
                        self.clipboardView.clearAll()
                    } else {
                        self.clipboardView.deleteSelected()
                    }
                    return nil
                case 13 where flags.contains(.command): // Cmd+W
                    self.onClose?()
                    return nil
                default:
                    break
                }
            }

            if previewIsOpen, QLPreviewPanel.sharedPreviewPanelExists() {
                if event.isARepeat { return nil }
                switch event.keyCode {
                case 49, 53: // Space, Escape
                    self.closeQuickLook(restoreFocus: true)
                    return nil
                case 36, 76: // Return, keypad Enter
                    self.closeQuickLook(restoreFocus: false)
                    self.chooseSelected(reveal: event.modifierFlags.contains(.command))
                    return nil
                default:
                    break
                }

                let modifiers = event.modifierFlags.intersection([.command, .control, .option])
                if modifiers.isEmpty {
                    if event.keyCode == 51 || event.keyCode == 117 { // Backspace, forward delete
                        self.closeQuickLook(restoreFocus: false)
                        self.view.window?.makeKeyAndOrderFront(nil)
                        self.focus()
                        self.searchField.currentEditor()?.deleteBackward(nil)
                        return nil
                    }
                    if let characters = event.characters,
                       !characters.isEmpty,
                       characters.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value < 0xF700 }) {
                        self.closeQuickLook(restoreFocus: false)
                        self.view.window?.makeKeyAndOrderFront(nil)
                        self.focus()
                        self.searchField.currentEditor()?.insertText(characters)
                        return nil
                    }
                }
                return event
            }

            guard self.view.window?.isKeyWindow == true,
                  self.searchField.currentEditor() != nil,
                  event.keyCode == 49,
                  self.isNavigatingResults,
                  self.selectedFileURL() != nil
            else { return event }

            if event.isARepeat { return nil }
            self.toggleQuickLook()
            return nil
        }
    }

    private func toggleQuickLook() {
        guard let url = selectedFileURL() else { return }

        if previewIsOpen {
            closeQuickLook(restoreFocus: true)
            return
        }

        previewURL = url
        previewIsOpen = true
        guard let panel = QLPreviewPanel.shared() else {
            previewIsOpen = false
            return
        }
        panel.dataSource = self
        panel.delegate = self
        panel.currentPreviewItemIndex = 0
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
        Log.debug("quicklook open: \(url.lastPathComponent)")
    }

    private func closeQuickLook(restoreFocus: Bool) {
        previewIsOpen = false
        previewURL = nil
        if QLPreviewPanel.sharedPreviewPanelExists(),
           let panel = QLPreviewPanel.shared(),
           panel.isVisible {
            panel.orderOut(nil)
        }
        Log.debug("quicklook closed")
        if restoreFocus {
            restoreLauncherFocus()
        }
    }

    private func restoreLauncherFocus() {
        guard NSApp.isActive, let window = view.window, window.isVisible else { return }
        window.makeKeyAndOrderFront(nil)
        focus()
        DispatchQueue.main.async { [weak self] in
            self?.focus()
        }
    }

    // MARK: - Context menu

    private func makeContextMenu(for row: Int) -> NSMenu? {
        guard resultsAreCurrent, results.indices.contains(row) else { return nil }

        selectedIndex = row
        userNavigated = true
        isNavigatingResults = true
        tableView.reloadData()

        let result = results[row]
        contextResultID = result.id

        let menu = NSMenu()
        menu.autoenablesItems = false

        switch result.action {
        case .open(let url):
            if url.isFileURL {
                menu.addItem(contextItem("Open", #selector(contextOpen)))
                let reveal = contextItem("Show in Finder", #selector(contextReveal))
                reveal.isEnabled = FileManager.default.fileExists(atPath: url.path)
                menu.addItem(reveal)
                menu.addItem(.separator())
                menu.addItem(contextItem("Copy Path", #selector(contextCopyPath)))
                menu.addItem(.separator())
                menu.addItem(contextItem("Add Alias…", #selector(contextAddAlias)))
            } else {
                menu.addItem(contextItem("Open Website", #selector(contextOpen)))
                menu.addItem(.separator())
                menu.addItem(contextItem("Copy URL", #selector(contextCopyURL)))
            }
        case .reveal(let url):
            let reveal = contextItem("Show in Finder", #selector(contextReveal))
            reveal.isEnabled = FileManager.default.fileExists(atPath: url.path)
            menu.addItem(reveal)
            menu.addItem(.separator())
            menu.addItem(contextItem("Copy Path", #selector(contextCopyPath)))
            menu.addItem(.separator())
            menu.addItem(contextItem("Add Alias…", #selector(contextAddAlias)))
        case .complete:
            menu.addItem(contextItem("Complete", #selector(contextRun)))
        case .run, .manage:
            menu.addItem(contextItem("Run", #selector(contextRun)))
        }

        return menu
    }

    private func contextItem(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    private func contextResult() -> SearchResult? {
        guard resultsAreCurrent, let id = contextResultID else { return nil }
        return results.first { $0.id == id }
    }

    private func fileURL(for result: SearchResult) -> URL? {
        switch result.action {
        case .open(let url), .reveal(let url):
            return url.isFileURL ? url : nil
        case .run, .manage, .complete:
            return nil
        }
    }

    private func copyToPasteboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    @objc private func contextOpen() {
        guard let result = contextResult() else { return }
        onChoose?(result, false)
    }

    @objc private func contextReveal() {
        guard let result = contextResult() else { return }
        onChoose?(result, true)
    }

    @objc private func contextRun() {
        guard let result = contextResult() else { return }
        onChoose?(result, false)
    }

    @objc private func contextAddAlias() {
        guard let result = contextResult(), let url = fileURL(for: result),
              FileManager.default.fileExists(atPath: url.path) else { return }
        isPresentingAliasPrompt = true
        let added = AliasPrompt.addAlias(for: url, title: result.title)
        isPresentingAliasPrompt = false
        view.window?.makeKeyAndOrderFront(nil)
        focus()
        if added != nil {
            flashStatus("ALIAS ADDED")
        }
    }

    @objc private func contextCopyPath() {
        guard let result = contextResult(), let url = fileURL(for: result) else { return }
        copyToPasteboard(url.path)
        flashStatus("COPIED PATH")
    }

    @objc private func contextCopyURL() {
        guard let result = contextResult(),
              case .open(let url) = result.action,
              !url.isFileURL else { return }
        copyToPasteboard(url.absoluteString)
        flashStatus("COPIED URL")
    }

    // MARK: - Clipboard mode

    func enterClipboardMode() {
        restoreLaunchPresentation()
        ClipboardHistoryStore.shared.start()
        if clipboardMode {
            clipboardView.reload()
            focus()
            return
        }

        clipboardMode = true
        commandRecognition.stop()
        completionView.isHidden = true
        rootView.hasCompletion = false
        pendingNavigationOffset = nil
        pendingOpenAfterSearch = false
        queryWork?.cancel()
        queryWork = nil
        engine?.cancel()
        dismissQuickLook()
        cancelResultGlows()
        launchingResultID = nil
        launchPulseView?.stop()
        launchPulseView?.removeFromSuperview()
        launchPulseView = nil
        searchField.isEditable = true
        results = []
        displayedQuery = ""
        reservedResultRows = 0
        selectedIndex = 0
        searchField.stringValue = ""
        searchField.inlineCommand = nil
        rootView.inlineCommand = nil
        searchField.isEditable = true
        placeholderView.text = "SEARCH CLIPBOARD…"
        placeholderView.isHidden = false
        clipboardView.isHidden = false
        clipboardView.filter("")
        scrollView.isHidden = true
        functionGraph.stopInteraction()
        functionGraph.isHidden = true
        calculatorHint.isHidden = true
        calculatorCopyText = nil
        rootView.calculatorActive = false
        rootView.graphActive = false
        rootView.clipboardMode = true
        rootView.clipboardCapacity = ClipboardHistoryStore.maxBytes
        rootView.resultCount = 0
        rootView.isSearching = false
        rootView.query = ""
        rootView.indexProgress = nil
        searchActivity.stop()
        clipboardButton.active = true
        refreshWindowSize()
        focus()
        rootView.needsDisplay = true
        Log.debug("clipboard mode entered")
    }

    func exitClipboardMode() {
        guard clipboardMode else { return }
        clipboardMode = false
        clipboardButton.active = false
        clipboardView.isHidden = true
        placeholderView.text = "TYPE TO SEARCH"
        searchField.stringValue = ""
        searchField.inlineCommand = nil
        rootView.inlineCommand = nil
        placeholderView.isHidden = false
        scrollView.isHidden = false
        rootView.clipboardMode = false
        rootView.clipboardCount = 0
        rootView.clipboardBytes = 0
        rootView.resultCount = 0
        rootView.isSearching = false
        rootView.query = ""
        refreshWindowSize()
        engine?.search("")
        focus()
        rootView.needsDisplay = true
        Log.debug("clipboard mode exited")
    }

    func toggleClipboardMode() {
        if clipboardMode {
            exitClipboardMode()
        } else {
            enterClipboardMode()
        }
    }

    // MARK: - Launch state

    func markLaunching(_ result: SearchResult, isolate: Bool = false) {
        guard let index = results.firstIndex(where: { $0.id == result.id }) else { return }
        selectedIndex = index
        pendingOpenAfterSearch = false
        deferredResults = nil
        launchingResultID = result.id
        commandRecognition.stop()
        completionView.isHidden = true
        rootView.hasCompletion = false
        pendingNavigationOffset = nil
        queryWork?.cancel()
        queryWork = nil
        engine?.cancel()
        rootView.isSearching = false
        rootView.indexProgress = nil
        searchActivity.stop()
        searchField.isEditable = false
        if isolate {
            cancelPixelAnimations()
            stopGlow()
            clearStatus()
            searchPrompt.stop()
            view.layoutSubtreeIfNeeded()
            tableView.scrollRowToVisible(index)
            tableView.layoutSubtreeIfNeeded()
            let source = rootView.convert(tableView.rect(ofRow: index), from: tableView)
            let list = Layout.listRect(in: rootView.bounds)
            let rect = CGRect(x: list.minX, y: source.minY, width: list.width, height: Theme.rowHeight)
            launchHiddenViews = rootView.subviews.map { ($0, $0.isHidden) }
            launchHiddenViews.forEach { $0.0.isHidden = true }
            rootView.showsOnlyLaunchingResult = true
            let row = ResultRowView(frame: rect)
            row.configure(with: result, selected: true, launching: true)
            rootView.addSubview(row)
            isolatedLaunchRow = row
            view.window?.makeFirstResponder(rootView)
            rootView.displayIfNeeded()
        } else {
            tableView.reloadData()
            showLaunchPulses()
        }
        Log.debug("launch marked: \(result.title)")
    }

    private func showLaunchPulses() {
        launchPulseView?.stop()
        launchPulseView?.removeFromSuperview()
        launchPulseView = nil

        guard results.indices.contains(selectedIndex),
              let row = tableView.rect(ofRow: selectedIndex) as CGRect? else { return }
        let rect = rootView.convert(row, from: tableView)
        guard rect.width > 1, rect.height > 1 else { return }

        let pulseView = LaunchPulseView(frame: rect)
        rootView.addSubview(pulseView)
        launchPulseView = pulseView
        pulseView.start()
    }

    func restoreLaunchPresentation() {
        let wasIsolated = isolatedLaunchRow != nil
        isolatedLaunchRow?.removeFromSuperview()
        isolatedLaunchRow = nil
        launchHiddenViews.forEach { $0.0.isHidden = $0.1 }
        launchHiddenViews.removeAll()
        rootView.showsOnlyLaunchingResult = false
        rootView.needsLayout = true
        if wasIsolated {
            launchingResultID = nil
            searchField.isEditable = true
            tableView.reloadData()
        }
    }

    func finishLaunching(success: Bool) {
        // Keep the isolated row through panel dismissal. Restoring the whole
        // list here would flash it over the newly opened application window.
        if success, isolatedLaunchRow != nil {
            Log.debug("launch window visible; dismissing isolated row")
            return
        }
        if !success { restoreLaunchPresentation() }
        launchingResultID = nil
        launchPulseView?.stop()
        launchPulseView?.removeFromSuperview()
        launchPulseView = nil
        searchField.isEditable = true
        tableView.reloadData()
        if !success {
            startGlow()
            flashStatus(rootView.inlineCommand?.processCommand != nil ? "APP DID NOT QUIT / RESTART" : "COULD NOT OPEN")
            focus()
        }
        Log.debug("launch finished: success=\(success)")
    }

    // MARK: - Calculator copy

    @discardableResult
    private func copyCalculatorResult() -> Bool {
        guard rootView.calculatorActive, let text = calculatorCopyText else {
            return false
        }
        copyToPasteboard(text)
        flashStatus("COPIED \(text)")
        calculatorHint.flashCopied()
        Log.debug("calculator copied: \(text)")
        return true
    }

    // MARK: - Status

    func flashStatus(_ text: String) {
        statusWorkItem?.cancel()
        rootView.statusOverride = text
        interactionEffects.inputPulse(success:true)
        let work = DispatchWorkItem { [weak self] in
            self?.rootView.statusOverride = nil
        }
        statusWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: work)
    }

    private func clearStatus() {
        statusWorkItem?.cancel()
        statusWorkItem = nil
        rootView.statusOverride = nil
    }

    // MARK: - Debug helpers

    func debugContextMenuTitles(for row: Int) -> [String] {
        guard let menu = makeContextMenu(for: row) else { return [] }
        return menu.items.map { item in
            item.isSeparatorItem ? "---" : "\(item.title)\(item.isEnabled ? "" : " (disabled)")"
        }
    }

    func debugDragDescription(for row: Int) -> String {
        guard let writer = tableView(tableView, pasteboardWriterForRow: row) else { return "none" }
        if let url = writer as? NSURL {
            return url.absoluteString ?? "?"
        }
        return String(describing: type(of: writer))
    }
}

// MARK: - NSTextFieldDelegate

extension SearchViewController: NSTextFieldDelegate {
    private var selectedInputCompletion: String? {
        guard !clipboardMode, !rootView.graphActive, launchingResultID == nil,
              resultsAreCurrent, results.indices.contains(selectedIndex),
              let completion = results[selectedIndex].inputCompletion,
              completion.caseInsensitiveCompare(searchField.stringValue) != .orderedSame else { return nil }
        return completion
    }

    private func updateCompletionHint() {
        completionView.isHidden = true
        rootView.hasCompletion = selectedInputCompletion != nil
        if results.indices.contains(selectedIndex), case .complete = results[selectedIndex].action {
            rootView.selectionCompletesInput = true
        } else { rootView.selectionCompletesInput = false }
        rootView.navigatingResults = isNavigatingResults
        guard let completion = selectedInputCompletion,
              let suffix = SearchCompletionView.suffix(for: searchField.stringValue, completion: completion) else { return }
        let caret = searchField.inputCaretRect()
        guard !caret.isNull else { return }
        let x = searchField.frame.minX + caret.maxX + Theme.ls(1)
        let width = searchField.frame.maxX - x - Theme.ls(4)
        guard width > Theme.ls(18) else { return }
        completionView.suffix = suffix
        completionView.frame = CGRect(x: x, y: searchField.frame.minY, width: width, height: searchField.frame.height)
        completionView.isHidden = false
    }

    /// Use a native replacement so accepting a suggestion is one undoable
    /// edit, separate from typing. Prefix suggestions still execute no action.
    func fillSearchInput(_ completion: String) {
        pendingNavigationOffset = nil
        if let editor = searchField.currentEditor() as? NSTextView, !editor.hasMarkedText() {
            editor.allowsUndo = true
            editor.breakUndoCoalescing()
            editor.insertText(completion, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
            editor.breakUndoCoalescing()
        } else {
            setSearchText(completion)
        }
        focus()
    }

    @discardableResult
    func completeSelectedInput() -> Bool {
        if let editor = searchField.currentEditor() as? NSTextView {
            guard !editor.hasMarkedText(),
                  editor.selectedRange == NSRange(location: (editor.string as NSString).length, length: 0) else { return false }
        }
        if let work = queryWork {
            work.cancel()
            queryWork = nil
            engine?.search(searchField.stringValue)
        }
        guard let completion = selectedInputCompletion else { return false }
        fillSearchInput(completion)
        return true
    }

    private func updateCommandRecognition() {
        let prefix = searchField.inlinePrefixRect()
        commandRecognition.update(
            command: clipboardMode ? nil : searchField.inlineCommand,
            prefixRect: prefix.isNull ? .null : rootView.convert(prefix, from: searchField),
            fieldRect: Layout.fieldRect(in: rootView.bounds),
            animated: animationsEnabled && view.window?.isVisible == true
        )
    }

    private func updateCalculatorHint() {
        guard !clipboardMode, !rootView.graphActive,
              let calculation = Calculator.evaluate(searchField.stringValue),
              !searchField.stringValue.isEmpty else {
            calculatorCopyText = nil
            if !calculatorHint.isHidden {
                calculatorHint.isHidden = true
            }
            if rootView.calculatorActive {
                rootView.calculatorActive = false
                rootView.needsDisplay = true
            }
            return
        }

        let field = searchField.frame
        guard field.width > 1 else { return }
        let font = searchField.font ?? Theme.launcherDisplay(20)
        let textWidth = (searchField.stringValue as NSString)
            .size(withAttributes: [.font: font]).width
        let badge = calculatorHint.badgeSize(for: calculation.display)
        let x = field.minX + Theme.ls(2) + textWidth + Theme.ls(8)
        let maxX = field.maxX - Theme.ls(4)

        guard x + badge.width <= maxX else {
            calculatorCopyText = nil
            if !calculatorHint.isHidden {
                calculatorHint.isHidden = true
            }
            if rootView.calculatorActive {
                rootView.calculatorActive = false
                rootView.needsDisplay = true
            }
            return
        }

        calculatorCopyText = calculation.display
        if calculatorHint.resultText != calculation.display {
            calculatorHint.resultText = calculation.display
        }
        let frame = CGRect(
            x: floor(x),
            y: floor(field.midY - badge.height / 2),
            width: badge.width,
            height: badge.height
        )
        if calculatorHint.frame != frame {
            calculatorHint.frame = frame
        }
        if calculatorHint.isHidden {
            calculatorHint.isHidden = false
        }
        if !rootView.calculatorActive {
            rootView.calculatorActive = true
            rootView.needsDisplay = true
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        guard obj.object as? NSTextField === searchField else { return }
        Log.debug("query: \"\(searchField.stringValue)\"")
        placeholderView.isHidden = !searchField.stringValue.isEmpty
        let inline = clipboardMode ? nil : InlineCommand.parse(searchField.stringValue, shortcuts: ShortcutStore.shared.shortcuts)
        searchField.inlineCommand = inline
        rootView.inlineCommand = inline
        completionView.isHidden = true
        rootView.hasCompletion = false
        pendingNavigationOffset = nil
        lastQueryEdit = CACurrentMediaTime()
        pendingOpenAfterSearch = false
        if clipboardMode {
            interactionEffects.inputPulse()
            searchPrompt.pulse()
            clipboardView.filter(searchField.stringValue)
            rootView.clipboardCapacity = ClipboardHistoryStore.maxBytes
            rootView.needsDisplay = true
            return
        }
        queryWork?.cancel()
        queryWork = nil
        cancelResultGlows()
        clearStatus()
        isNavigatingResults = false
        resetSelectionOnNextUpdate = true
        userNavigated = false
        userScrolledResults = false
        selectedIndex = 0
        interactionEffects.inputPulse()
        interactionEffects.setHover(nil)
        searchPrompt.pulse()
        rootView.query = searchField.stringValue
        rootView.graphActive = inline == nil && WebSearchProvider.query(from: searchField.stringValue) == nil
            && FunctionExpression.body(of: searchField.stringValue) != nil
        if !rootView.graphActive { functionGraph.stopInteraction() }
        functionGraph.isHidden = !rootView.graphActive
        scrollView.isHidden = rootView.graphActive
        if rootView.graphActive {
            dismissQuickLook()
            cancelResultGlows()
            engine?.cancel()
            results = []
            reservedResultRows = 0
            tableView.reloadData()
            rootView.resultCount = 0
            rootView.isSearching = false
            functionGraph.configure(searchField.stringValue)
        } else {
            // Coalesce rapid edits so the list is not rebuilt for every letter.
            // The current rows stay stable until the settled query has results
            // (or a definitive miss), and actions are blocked by resultsAreCurrent.
            engine?.cancel(keepingProcessSession: inline?.processCommand != nil)
            let query = searchField.stringValue
            if query.isEmpty || inline != nil {
                engine?.search(query)
            } else {
                let work = DispatchWorkItem { [weak self] in
                    guard let self, self.searchField.stringValue == query else { return }
                    self.queryWork = nil
                    self.engine?.search(query)
                }
                queryWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.09, execute: work)
            }
        }
        updateCalculatorHint()
        refreshWindowSize()
        updateCommandRecognition()
        updateCompletionHint()
        updateInteractionSelection(animated: false)
        rootView.needsDisplay = true
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.moveDown(_:)):
            moveSelection(by: 1)
            return true
        case #selector(NSResponder.moveUp(_:)):
            moveSelection(by: -1)
            return true
        case #selector(NSResponder.insertNewline(_:)):
            if rootView.graphActive { functionGraph.resetViewport(); return true }
            if copyCalculatorResult() {
                return true
            }
            let reveal = NSEvent.modifierFlags.contains(.command)
            openSelectionWhenAvailable(reveal: reveal)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            onClose?()
            return true
        case #selector(NSResponder.selectAll(_:)):
            textView.selectAll(nil)
            return true
        case #selector(NSResponder.insertTab(_:)):
            navigateWithTab(by: 1)
            return true
        case #selector(NSResponder.insertBacktab(_:)):
            navigateWithTab(by: -1)
            return true
        case #selector(NSResponder.moveRight(_:)), #selector(NSResponder.moveForward(_:)):
            return completeSelectedInput()
        default:
            completionView.isHidden = true
            return false
        }
    }
}

// MARK: - Footer storage

extension SearchViewController {
    /// "312.4 GB FREE" for the disk chosen in the footer menu.
    func refreshStorageReadout() {
        guard let volume = VolumeSpace.selected(path: SettingsStore.shared.footerVolumePath) else {
            rootView.storageText = nil
            return
        }
        rootView.storageText = VolumeSpace.label(volume.freeBytes) + " FREE"
    }

    private func startStorageRefresh() {
        refreshStorageReadout()
        storageTimer?.invalidate()
        // Free space changes slowly; five seconds is enough and costs a single
        // volume lookup per tick.
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            self?.refreshStorageReadout()
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        storageTimer = timer
    }

    private func stopStorageRefresh() {
        storageTimer?.invalidate()
        storageTimer = nil
    }

    /// Dropdown with every mounted disk; the current choice is ticked and the
    /// pick is saved immediately.
    @objc private func showStorageMenu() {
        let app = NSApp.delegate as? AppDelegate
        app?.footerMenuIsOpen = true
        defer { app?.footerMenuIsOpen = false }

        let selectedPath = VolumeSpace.selected(path: SettingsStore.shared.footerVolumePath)?.path
        let menu = NSMenu()
        let volumes = VolumeSpace.volumes()
        if volumes.isEmpty {
            let empty = NSMenuItem(title: "KEINE LAUFWERKE", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        }
        for volume in volumes {
            let title = volume.name + "  —  " + VolumeSpace.label(volume.freeBytes) + " FREE"
            let item = NSMenuItem(title: title, action: #selector(chooseStorageVolume(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = volume.path
            item.state = volume.path == selectedPath ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    @objc private func chooseStorageVolume(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        SettingsStore.shared.footerVolumePath = path
        refreshStorageReadout()
    }
}

// MARK: - Table

extension SearchViewController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int {
        results.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard results.indices.contains(row) else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("result-row")
        let rowView: ResultRowView
        if let reused = tableView.makeView(withIdentifier: identifier, owner: nil) as? ResultRowView {
            rowView = reused
        } else {
            rowView = ResultRowView()
            rowView.identifier = identifier
        }
        rowView.configure(with: results[row], selected: row == selectedIndex, launching: results[row].id == launchingResultID)
        rowView.rowIndex = row
        rowView.menuProvider = { [weak self] row in
            self?.makeContextMenu(for: row)
        }
        return rowView
    }

    private func applyIndexProgress(scanned: Int, total: Int, done: Bool) {
        if done {
            if indexWasScanning, total > 0, scanned >= total {
                pendingResultFlash = true
            }
            indexWasScanning = false
            rootView.indexProgress = nil
            searchActivity.stop()
        } else if total > 0 {
            indexWasScanning = true
            rootView.indexProgress = (scanned, total)
            searchActivity.start()
        } else {
            rootView.indexProgress = nil
            searchActivity.stop()
        }
    }

    // MARK: - Drag out

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard resultsAreCurrent, results.indices.contains(row) else { return nil }
        return ResultDragging.writer(for: results[row])
    }

    func beginResultDrag(at row: Int) {
        guard resultsAreCurrent, results.indices.contains(row) else { return }
        suppressClick = true
        pendingOpenAfterSearch = false
        isDraggingResult = true
        draggedResult = results[row]
        deferredIndexProgress = nil
        queryWork?.cancel()
        queryWork = nil
        clearStatus()
        cancelResultGlows()
        cancelPixelAnimations()
        searchActivity.stop()
        interactionEffects.stop()
        glowView.stopPulse()
        Log.debug("drag began: \(results[row].title)")
    }

    func endResultDrag(operation: NSDragOperation) {
        let result = draggedResult
        draggedResult = nil
        isDraggingResult = false
        Log.debug("drag ended: \(operation.rawValue)")
        if !operation.isEmpty, let result {
            // Close without an animation or focus restoration: the receiving
            // application owns the completed drop and must retain focus.
            deferredResults = nil
            deferredIndexProgress = nil
            onDragDismiss?()
            onDragOut?(result)
        } else {
            resumeDeferredResults()
            if let progress = deferredIndexProgress {
                deferredIndexProgress = nil
                applyIndexProgress(scanned: progress.scanned, total: progress.total, done: progress.done)
            }
            if let window = view.window, !window.isKeyWindow {
                onDragDismiss?()
            } else if view.window?.isVisible == true {
                startGlow()
            }
        }
    }

    private func resumeDeferredResults() {
        guard !isDraggingResult, !tableView.isTrackingMouse, let update = deferredResults else { return }
        deferredResults = nil
        guard update.query == searchField.stringValue else { return }
        apply(results: update.results, isSearching: update.isSearching)
    }
}



final class ResultScrollView: NSScrollView {
    var onUserScroll: (() -> Void)?

    override func scrollWheel(with event: NSEvent) {
        onUserScroll?()
        super.scrollWheel(with: event)
    }
}

// MARK: - Quick Look data source

extension SearchViewController: QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        previewURL == nil ? 0 : 1
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        guard let previewURL else { return nil }
        Log.debug("quicklook item: \(previewURL.lastPathComponent)")
        return previewURL as NSURL
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        true
    }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window is QLPreviewPanel else { return }
        previewIsOpen = false
        previewURL = nil
        restoreLauncherFocus()
    }
}


/// A faint amber frame plus shadow shown for a new result row. The layer
/// opacity is animated down to zero by the controller.
private final class ResultGlowView: NSView {
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 2, dy: 2)
        PixelDraw.fill(rect, Theme.accent.withAlphaComponent(0.055))
        PixelDraw.frame(
            rect,
            thickness: 1,
            color: Theme.accent.withAlphaComponent(0.5),
            notch: 2
        )
    }
}


extension SearchViewController: NSGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ gestureRecognizer: NSGestureRecognizer) -> Bool {
        guard gestureRecognizer === graphPinch, rootView.graphActive else { return false }
        return functionGraph.containsPlotPoint(gestureRecognizer.location(in: functionGraph))
    }
}
