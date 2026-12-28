import AppKit
import CoveCore
import QuickLookUI
import SwiftUI

@MainActor final class BrowserWindow: NSWindow {
  override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
    if item.action == #selector(BrowserWindowController.undo(_:)), !(firstResponder is NSTextView),
       let controller = windowController as? BrowserWindowController
    {
      return attachedSheet == nil && !controller.busy && controller.canUndo
    }
    return super.validateUserInterfaceItem(item)
  }

  @objc func undo(_ sender: Any?) {
    if !(firstResponder is NSTextView), let controller = windowController as? BrowserWindowController {
      controller.undo(sender)
      return
    }
    undoManager?.undo()
  }
}

@MainActor
final class BrowserWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate,
  NSMenuItemValidation, NSToolbarItemValidation, @preconcurrency QLPreviewPanelDataSource,
  @preconcurrency QLPreviewPanelDelegate
{
  let sidebar = SidebarController()
  let paneSplit = NSSplitViewController()
  var paneGroups: [NSSplitViewController] = []
  let rootSplit = NSSplitViewController()
  let inspectorModel = InspectorModel()
  var panes: [PaneController] = []
  var activeIndex = 0
  var activePane: PaneController { panes[activeIndex] }
  var otherPane: PaneController? { layout.partner(of: activeIndex).map { panes[$0] } }
  var layout: PaneLayout
  var dualPane: Bool { layout != .single }
  var lastSplitLayout: PaneLayout = .columns
  var inspectorItem: NSSplitViewItem!
  let operations: FileOperations
  let statusLabel = NSTextField(labelWithString: "")
  let statusNotice = StatusNoticeView()
  var statusDismissTask: Task<Void, Never>?
  let operationSpinner = NSProgressIndicator()
  let transferProgressBar = NSProgressIndicator()
  let transferFileLabel = NSTextField(labelWithString: "")
  let transferBytesLabel = NSTextField(labelWithString: "")
  let transferCancelButton = NSButton(title: "", target: nil, action: nil)
  private var transferDetailRow: NSStackView?
  private var transferProgressWidthConstraint: NSLayoutConstraint?
  private var transferProgressSessionID = 0
  private var transferCancelling = false
  var busy = false
  var canUndo = false
  private var pendingCompletionStatus: String?
  var externalOpenQueue: [ExternalOpenRequest] = []
  var externalOpening = false
  var favoriteValidationCount = 0
  var operationTask: Task<Void, Never>?
  private var statisticsFolder: URL?
  var statisticsTask: Task<Void, Never>?
  private var ejectingVolumePaths: Set<String> = []
  var historyTask: Task<Void, Never>?
  var presetStatusTask: Task<Void, Never>?
  var statisticsRunning = false
  private var statisticsRevision = 0
  var previewURLs: [URL] = []
  nonisolated(unsafe) var volumeObservers: [NSObjectProtocol] = []
  nonisolated(unsafe) var tagObserver: NSObjectProtocol?
  nonisolated(unsafe) var presetObserver: NSObjectProtocol?
  nonisolated(unsafe) var splitObserver: NSObjectProtocol?
  var lastSidebarCollapsed = false
  var lastInspectorCollapsed = false
  lazy var fileTagMenuDelegate = TagAssignmentMenuDelegate(owner: self, assignsQuickShortcuts: true)
  var fileTagMenu: NSMenu?
  private var lastFileTagMenuPopulated = false
  lazy var viewTagFilterMenuDelegate = TagFilterMenuDelegate(owner: self)
  var viewTagFilterMenu: NSMenu?
  lazy var fileShareMenuDelegate = ShareMenuDelegate(owner: self)
  lazy var shareCoordinator = ShareCoordinator(owner: self)
  lazy var presetMenuDelegate = PresetMenuDelegate(owner: self)
  var presetMenu: NSMenu?
  var historyWindow: NSWindow?
  private var historyRawText = ""
  private var historyTextView: NSTextView?
  private var historyModeControl: NSSegmentedControl?
  var restoringWorkspace = false
  private var initializing = true
  var previousWorkspace: WorkspaceSnapshot?
  var workspaceMenu: NSMenu?
  var cardIngestController: CardIngestSheetController?
  var palette: CommandPalette?
  var tagPicker: TagPickerController?
  var getInfoController: GetInfoWindowController?
  init(initial: URL?, operations: FileOperations? = nil) {
    let store = StateStore.shared
    self.operations = operations ?? FileOperations(
      journalURL: store.directory.appendingPathComponent("operations.jsonl"))
    let initialLayout = store.state.paneLayout ?? (store.state.dualPane ? (store.state.splitVertical == false ? .rows : .columns) : .single)
    layout = initialLayout
    lastSplitLayout = initialLayout == .single ? .columns : initialLayout
    let window = BrowserWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1400, height: 820),
      styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false
    )
    window.title = "Cove"
    window.minSize = NSSize(width: 1000, height: 500)
    window.setFrameAutosaveName("CoveMainWindow")
    window.tabbingMode = .disallowed
    super.init(window: window)
    window.delegate = self
    let home = FileManager.default.homeDirectoryForCurrentUser
    for i in 0..<4 {
      let saved =
        initial == nil && store.state.panes.indices.contains(i) ? store.state.panes[i]
        : initial == nil && i >= 2 && store.state.panes.indices.contains(i - 2) ? store.state.panes[i - 2] : nil
      let pane = PaneController(number: i + 1, saved: saved, initial: initial ?? home)
      pane.owner = self
      panes.append(pane)
    }
    sidebar.owner = self
    rootSplit.splitView.isVertical = true
    rootSplit.splitView.dividerStyle = .thin
    rootSplit.splitView.autosaveName = "CoveRootSplit"
    let side = NSSplitViewItem(sidebarWithViewController: sidebar)
    side.minimumThickness = 170
    side.maximumThickness = 260
    side.canCollapse = true
    side.isCollapsed = !(store.state.sidebarVisible ?? true)
    rootSplit.addSplitViewItem(side)
    paneSplit.splitView.isVertical = layout != .rows
    paneSplit.splitView.dividerStyle = .thin
    paneSplit.splitView.autosaveName = "CovePaneSplit2D"
    for column in 0..<2 {
      let group = NSSplitViewController()
      group.splitView.isVertical = false
      group.splitView.dividerStyle = .thin
      group.splitView.autosaveName = "CovePaneColumn\(column)"
      for index in [column, column + 2] {
        let item = NSSplitViewItem(viewController: panes[index])
        item.minimumThickness = 180
        group.addSplitViewItem(item)
      }
      group.splitViewItems[1].isCollapsed = layout != .grid
      paneGroups.append(group)
      let item = NSSplitViewItem(viewController: group)
      item.minimumThickness = layout == .rows ? 180 : 320
      paneSplit.addSplitViewItem(item)
    }
    paneSplit.splitViewItems[1].isCollapsed = !dualPane
    let center = NSSplitViewItem(viewController: paneSplit)
    center.minimumThickness = dualPane && paneSplit.splitView.isVertical ? 596 : 330
    center.holdingPriority = .defaultLow
    rootSplit.addSplitViewItem(center)
    inspectorModel.onCopied = { [weak self] _ in self?.status(L("コピーしました")) }
    inspectorModel.onOpenTag = { [weak self] tagID in
      guard let self else { return }
      self.activePane.openTag(tagID)
      self.window?.makeFirstResponder(self.activePane.fileView)
    }
    inspectorModel.onCreateTagAndAssign = { [weak self] in
      self?.createTagAndAssignToSelection(nil)
    }
    let inspector = NSHostingController(rootView: InspectorView(model: inspectorModel))
    inspectorItem = NSSplitViewItem(viewController: inspector)
    inspectorItem.minimumThickness = 230
    inspectorItem.maximumThickness = 340
    inspectorItem.canCollapse = true
    inspectorItem.isCollapsed = !store.state.inspectorVisible
    rootSplit.addSplitViewItem(inspectorItem)
    let content = NSViewController()
    content.view = NSView()
    content.addChild(rootSplit)
    let splitView = rootSplit.view
    splitView.translatesAutoresizingMaskIntoConstraints = false
    content.view.addSubview(splitView)
    operationSpinner.style = .spinning
    operationSpinner.controlSize = .small
    operationSpinner.isDisplayedWhenStopped = false
    operationSpinner.isHidden = true
    operationSpinner.translatesAutoresizingMaskIntoConstraints = false
    statusLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    statusLabel.textColor = .labelColor
    statusLabel.lineBreakMode = .byTruncatingMiddle
    statusLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
    statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    transferCancelButton.title = L("キャンセル")
    transferCancelButton.bezelStyle = .rounded
    transferCancelButton.controlSize = .small
    transferCancelButton.target = self
    transferCancelButton.action = #selector(cancelCurrentOperation(_:))
    transferCancelButton.isHidden = true
    transferCancelButton.setContentHuggingPriority(.required, for: .horizontal)
    transferCancelButton.setContentCompressionResistancePriority(.required, for: .horizontal)
    transferProgressBar.style = .bar
    transferProgressBar.controlSize = .small
    transferProgressBar.minValue = 0
    transferProgressBar.maxValue = 1
    transferProgressBar.isIndeterminate = true
    transferProgressBar.isHidden = true
    transferProgressBar.translatesAutoresizingMaskIntoConstraints = false
    transferFileLabel.font = .systemFont(ofSize: 10.5)
    transferFileLabel.textColor = .secondaryLabelColor
    transferFileLabel.lineBreakMode = .byTruncatingMiddle
    transferFileLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    transferBytesLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
    transferBytesLabel.textColor = .secondaryLabelColor
    transferBytesLabel.alignment = .right
    transferBytesLabel.setContentHuggingPriority(.required, for: .horizontal)
    transferBytesLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
    let headerRow = horizontal([operationSpinner, statusLabel, transferCancelButton])
    let detailRow = horizontal([transferFileLabel, transferBytesLabel], spacing: 10)
    detailRow.isHidden = true
    transferDetailRow = detailRow
    let noticeContent = NSStackView(views: [headerRow, transferProgressBar, detailRow])
    noticeContent.orientation = .vertical
    noticeContent.alignment = .leading
    noticeContent.spacing = 5
    noticeContent.translatesAutoresizingMaskIntoConstraints = false
    statusNotice.material = .popover
    statusNotice.blendingMode = .withinWindow
    statusNotice.state = .active
    statusNotice.wantsLayer = true
    statusNotice.layer?.cornerRadius = 8
    statusNotice.layer?.masksToBounds = true
    statusNotice.isHidden = true
    statusNotice.interactiveButton = transferCancelButton
    statusNotice.translatesAutoresizingMaskIntoConstraints = false
    statusNotice.addSubview(noticeContent)
    content.view.addSubview(statusNotice)
    let widthConstraint = transferProgressBar.widthAnchor.constraint(greaterThanOrEqualToConstant: 280)
    widthConstraint.isActive = false
    transferProgressWidthConstraint = widthConstraint
    NSLayoutConstraint.activate([
      splitView.leadingAnchor.constraint(equalTo: content.view.leadingAnchor),
      splitView.trailingAnchor.constraint(equalTo: content.view.trailingAnchor),
      splitView.topAnchor.constraint(equalTo: content.view.topAnchor),
      splitView.bottomAnchor.constraint(equalTo: content.view.bottomAnchor),
      operationSpinner.widthAnchor.constraint(equalToConstant: 16),
      operationSpinner.heightAnchor.constraint(equalToConstant: 16),
      headerRow.widthAnchor.constraint(equalTo: noticeContent.widthAnchor),
      transferProgressBar.widthAnchor.constraint(equalTo: noticeContent.widthAnchor),
      detailRow.widthAnchor.constraint(equalTo: noticeContent.widthAnchor),
      statusNotice.leadingAnchor.constraint(equalTo: paneSplit.view.leadingAnchor, constant: 12),
      statusNotice.trailingAnchor.constraint(lessThanOrEqualTo: paneSplit.view.trailingAnchor, constant: -12),
      statusNotice.bottomAnchor.constraint(equalTo: paneSplit.view.bottomAnchor, constant: -36),
      noticeContent.leadingAnchor.constraint(equalTo: statusNotice.leadingAnchor, constant: 10),
      noticeContent.trailingAnchor.constraint(equalTo: statusNotice.trailingAnchor, constant: -10),
      noticeContent.topAnchor.constraint(equalTo: statusNotice.topAnchor, constant: 7),
      noticeContent.bottomAnchor.constraint(equalTo: statusNotice.bottomAnchor, constant: -7),
    ])
    window.contentViewController = content
    let toolbar = NSToolbar(identifier: "CoveToolbar")
    toolbar.delegate = self
    toolbar.displayMode = .iconOnly
    toolbar.allowsUserCustomization = true
    window.toolbar = toolbar
    window.toolbarStyle = .unifiedCompact
    if !window.setFrameUsingName("CoveMainWindow") { window.center() }
    // AppKit can restore a collapsed split after reading its autosaved frame.
    // The explicit Cove pane setting takes precedence over that older geometry.
    window.contentView?.layoutSubtreeIfNeeded()
    applyPaneLayout()
    rootSplit.splitViewItems[0].isCollapsed = !(store.state.sidebarVisible ?? true)
    inspectorItem.isCollapsed = !store.state.inspectorVisible
    lastSidebarCollapsed = rootSplit.splitViewItems[0].isCollapsed
    lastInspectorCollapsed = inspectorItem.isCollapsed
    let savedActive = store.state.activePane ?? 0
    activate(panes[layout.visibleIndices.contains(savedActive) ? savedActive : 0])
    for name in [
      NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification,
      NSWorkspace.didRenameVolumeNotification,
    ] {
      volumeObservers.append(
        NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main)
        { [weak self] _ in
          Task { @MainActor in
            guard let self else { return }
            self.sidebar.refreshVolumes()
            self.sidebar.refreshIPhones()
            self.getInfoController?.model.reload()
            for index in self.layout.visibleIndices {
              self.panes[index].reload(background: true)
            }
          }
        })
    }
    tagObserver = NotificationCenter.default.addObserver(
      forName: TagStore.didChangeNotification, object: nil, queue: .main
    ) { [weak self] note in
      let expansionOnly = (note.userInfo?[TagStore.expansionOnlyKey] as? Bool) == true
      Task { @MainActor [weak self] in
        guard let self else { return }
        self.sidebar.refresh(preserveKeyboardSelection: expansionOnly)
        guard !expansionOnly else { return }
        let visible = Set(self.layout.visibleIndices)
        for (idx, pane) in self.panes.enumerated() where pane.isViewLoaded {
          pane.handleTagsChanged(isVisible: visible.contains(idx))
        }
        self.inspectorModel.refresh()
        self.tagPicker?.refresh()
        self.refreshFileTagMenu(force: true)
        self.window?.title = "Cove — " + self.activePane.tabDisplayTitle
        self.updateToolbar()
      }
    }
    splitObserver = NotificationCenter.default.addObserver(
      forName: NSSplitView.didResizeSubviewsNotification, object: rootSplit.splitView, queue: .main
    ) { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.handleRootSplitResize()
      }
    }
    presetObserver = NotificationCenter.default.addObserver(
      forName: PresetStore.didChangeNotification, object: nil, queue: .main
    ) { [weak self] _ in
      Task { @MainActor [weak self] in
        guard let self else { return }
        self.sidebar.refresh(preserveKeyboardSelection: false)
        if let presetMenu = self.presetMenu {
          self.presetMenuDelegate.menuNeedsUpdate(presetMenu)
        }
      }
    }
    initializing = false
  }
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
  deinit {
    for observer in volumeObservers {
      NSWorkspace.shared.notificationCenter.removeObserver(observer)
    }
    if let tagObserver {
      NotificationCenter.default.removeObserver(tagObserver)
    }
    if let presetObserver {
      NotificationCenter.default.removeObserver(presetObserver)
    }
    if let splitObserver {
      NotificationCenter.default.removeObserver(splitObserver)
    }
  }
  private func handleRootSplitResize() {
    guard !initializing, !restoringWorkspace, inspectorItem != nil,
          rootSplit.splitViewItems.count > 0 else { return }
    let sidebarCollapsed = rootSplit.splitViewItems[0].isCollapsed
    let inspectorCollapsed = inspectorItem.isCollapsed
    guard sidebarCollapsed != lastSidebarCollapsed || inspectorCollapsed != lastInspectorCollapsed else { return }
    let inspectorChanged = inspectorCollapsed != lastInspectorCollapsed
    lastSidebarCollapsed = sidebarCollapsed
    lastInspectorCollapsed = inspectorCollapsed
    if inspectorChanged { updateInspector() }
    saveState()
  }
  func activate(_ pane: PaneController) {
    guard let i = panes.firstIndex(where: { $0 === pane }), layout.visibleIndices.contains(i) else { return }
    activeIndex = i
    for p in panes { p.setActive(p === pane) }
    sidebar.selectTarget(pane.target)
    window?.title = "Cove — " + pane.tabDisplayTitle
    updateInspector()
    syncQuickLook(for: pane.selection)
    updateToolbar()
    refreshFileTagMenu()
  }
  func selectionChanged(_ pane: PaneController) {
    guard pane === activePane else { return }
    updateToolbar()
    updateInspector()
    syncQuickLook(for: pane.selection)
    refreshFileTagMenu()
  }
  func refreshFileTagMenu(force: Bool = false) {
    guard let fileTagMenu else { return }
    let hasSelection = window?.isKeyWindow == true && !activePane.selection.isEmpty
    guard force || hasSelection != lastFileTagMenuPopulated else { return }
    lastFileTagMenuPopulated = hasSelection
    fileTagMenuDelegate.menuNeedsUpdate(fileTagMenu)
  }
  func windowDidBecomeKey(_ notification: Notification) {
    refreshFileTagMenu()
  }
  func windowDidResignKey(_ notification: Notification) {
    refreshFileTagMenu()
  }
  func updateInspector() {
    if inspectorItem?.isCollapsed == true {
      inspectorModel.clear()
    } else {
      inspectorModel.update(activePane.selection)
    }
  }
  private func syncQuickLook(for entries: [FileEntry]) {
    if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(),
      panel.isVisible, panel.currentController as? BrowserWindowController === self
    {
      previewURLs = entries.map(\.url)
      panel.reloadData()
      if !previewURLs.isEmpty {
        panel.refreshCurrentPreviewItem()
      }
    }
  }
  func didNavigate(_ pane: PaneController) {
    StateStore.shared.visit(pane.url)
    guard !restoringWorkspace else { return }
    sidebar.refresh()
    saveState()
  }
  func saveState() {
    guard !initializing, panes.count == 4, inspectorItem != nil, !restoringWorkspace else { return }
    let store = StateStore.shared
    store.state.panes = panes.map(\.saved)
    store.state.dualPane = dualPane
    store.state.paneLayout = layout
    store.state.inspectorVisible = !inspectorItem.isCollapsed
    store.state.splitVertical = paneSplit.splitView.isVertical
    store.state.sidebarVisible = !rootSplit.splitViewItems[0].isCollapsed
    store.state.activePane = activeIndex
    store.save()
    updateToolbar()
  }
  func windowWillClose(_ notification: Notification) {
    statisticsTask?.cancel()
    historyTask?.cancel()
    statusDismissTask?.cancel()
    presetStatusTask?.cancel()
    tagPicker?.close()
    getInfoController?.close()
    hideQuickLookIfVisible()
    saveState()
  }
  func hideQuickLookIfVisible() {
    if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible {
      panel.orderOut(nil)
    }
  }
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if busy {
      status(L("ファイル操作完了後にウィンドウを閉じてください"))
      NSSound.beep()
      return false
    }
    return true
  }
  func status(_ text: String) {
    statusLabel.stringValue = text
    statusLabel.toolTip = text
    let spinning = busy || statisticsRunning || !ejectingVolumePaths.isEmpty
    operationSpinner.isHidden = !spinning
    if spinning { operationSpinner.startAnimation(nil) } else { operationSpinner.stopAnimation(nil) }
    statusNotice.isHidden = false
    scheduleStatusDismiss()
  }
  private func scheduleStatusDismiss() {
    statusDismissTask?.cancel()
    guard !busy && !statisticsRunning && ejectingVolumePaths.isEmpty else { return }
    statusDismissTask = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(3)) } catch { return }
      guard !Task.isCancelled else { return }
      self?.statusNotice.isHidden = true
      self?.statusDismissTask = nil
    }
  }
  func showError(_ error: any Error) {
    let a = NSAlert()
    a.alertStyle = .warning
    a.messageText = L("操作を完了できません")
    a.informativeText = errorText(error)
    a.addButton(withTitle: "OK")
    a.runModal()
  }
  func confirm(_ title: String, _ details: String, button: String) -> Bool {
    let a = NSAlert()
    a.alertStyle = .warning
    a.messageText = title
    a.informativeText = details
    a.addButton(withTitle: button)
    a.addButton(withTitle: L("キャンセル"))
    return a.runModal() == .alertFirstButtonReturn
  }
  static func renameSelectionRange(for name: String, isDirectory: Bool) -> NSRange {
    let nsName = name as NSString
    let full = NSRange(location: 0, length: nsName.length)
    guard !isDirectory else { return full }
    let dot = nsName.range(of: ".", options: .backwards)
    guard dot.location != NSNotFound, dot.location > 0 else { return full }
    return NSRange(location: 0, length: dot.location)
  }
  func prompt(_ title: String, value: String = "", selection: NSRange? = nil) -> String? {
    let a = NSAlert()
    a.messageText = title
    a.addButton(withTitle: L("実行"))
    a.addButton(withTitle: L("キャンセル"))
    let field = PreselectingTextField(string: value)
    field.initialSelection = selection
    field.frame = NSRect(x: 0, y: 0, width: 320, height: 24)
    a.accessoryView = field
    a.window.initialFirstResponder = field
    guard a.runModal() == .alertFirstButtonReturn else { return nil }
    return field.stringValue
  }
  enum TransferProgressKind: Sendable {
    case move, copy, duplicate, unverifiedCopy

    var titleKey: String {
      switch self {
      case .move: return "移動中"
      case .copy: return "コピー中"
      case .duplicate: return "複製中"
      case .unverifiedCopy: return "照合なしでコピー中"
      }
    }
  }

  private func phaseTitle(for phase: FileTransferPhase, kind: TransferProgressKind) -> String {
    switch phase {
    case .preparing: return L("準備中…")
    case .copying:
      return kind == .copy ? L("コピー中") : L("コピー中")
    case .verifying: return L("検証中")
    case .trashingSource: return L("移動元をゴミ箱へ")
    }
  }

  func beginTransferProgress(kind: TransferProgressKind, itemCount: Int, firstFileName: String?) -> Int {
    transferProgressSessionID &+= 1
    let sessionID = transferProgressSessionID
    transferCancelling = false
    transferCancelButton.title = L("キャンセル")
    transferCancelButton.isEnabled = true
    transferCancelButton.isHidden = false
    transferProgressWidthConstraint?.isActive = true
    transferProgressBar.isHidden = false
    transferProgressBar.isIndeterminate = true
    transferProgressBar.doubleValue = 0
    transferProgressBar.startAnimation(nil)
    transferFileLabel.stringValue = firstFileName ?? ""
    transferBytesLabel.stringValue = ""
    transferDetailRow?.isHidden = false
    let countSuffix = itemCount > 1 ? " (1/\(itemCount))" : ""
    status("\(L(kind.titleKey))\(countSuffix) · \(L("準備中…"))")
    return sessionID
  }

  func updateTransferProgress(
    sessionID: Int,
    kind: TransferProgressKind,
    itemIndex: Int,
    itemCount: Int,
    priorBytes: Int64,
    itemBytes: Int64,
    batchTotalBytes: Int64,
    progress: FileTransferProgress
  ) {
    guard sessionID == transferProgressSessionID, busy else { return }
    let displayFraction: Double?
    let displayCompleted: Int64
    let displayTotal: Int64
    if itemCount <= 1 {
      displayFraction = progress.phaseFraction ?? progress.fractionCompleted
      displayCompleted = progress.completedBytes
      displayTotal = progress.totalBytes
    } else if batchTotalBytes > 0 {
      let itemContrib = Double(itemBytes) * (progress.fractionCompleted ?? 0)
      let frac = min(1.0, max(0.0, (Double(priorBytes) + itemContrib) / Double(batchTotalBytes)))
      displayFraction = frac
      displayCompleted = min(batchTotalBytes, priorBytes + Int64(itemContrib.rounded()))
      displayTotal = batchTotalBytes
    } else {
      let frac = min(
        1.0,
        max(0.0, (Double(itemIndex) + (progress.fractionCompleted ?? 0)) / Double(max(1, itemCount))))
      displayFraction = frac
      displayCompleted = 0
      displayTotal = 0
    }

    if let fraction = displayFraction {
      if transferProgressBar.isIndeterminate {
        transferProgressBar.stopAnimation(nil)
        transferProgressBar.isIndeterminate = false
      }
      transferProgressBar.doubleValue = fraction
    } else if !transferProgressBar.isIndeterminate {
      transferProgressBar.isIndeterminate = true
      transferProgressBar.startAnimation(nil)
    }

    let phaseText = phaseTitle(for: progress.phase, kind: kind)
    let countSuffix = itemCount > 1 ? " (\(itemIndex + 1)/\(itemCount))" : ""
    let percentSuffix = displayFraction.map { " · \(Int(($0 * 100).rounded()))%" } ?? ""
    if transferCancelling {
      status(L("キャンセル中…"))
    } else if (kind == .copy || kind == .unverifiedCopy) && progress.phase == .copying {
      status("\(L(kind.titleKey))\(countSuffix)\(percentSuffix)")
    } else {
      status("\(L(kind.titleKey))\(countSuffix) · \(phaseText)\(percentSuffix)")
    }

    if let name = progress.currentFileName, !name.isEmpty {
      transferFileLabel.stringValue = name
      transferFileLabel.toolTip = name
    }
    if displayTotal > 0 {
      let doneText = ByteCountFormatter.string(fromByteCount: displayCompleted, countStyle: .file)
      let totalText = ByteCountFormatter.string(fromByteCount: displayTotal, countStyle: .file)
      transferBytesLabel.stringValue = "\(doneText) / \(totalText)"
    } else {
      transferBytesLabel.stringValue = ""
    }
  }

  func hideTransferProgress() {
    transferProgressSessionID &+= 1
    transferCancelling = false
    transferProgressBar.stopAnimation(nil)
    transferProgressBar.isIndeterminate = true
    transferProgressBar.doubleValue = 0
    transferProgressBar.isHidden = true
    transferProgressWidthConstraint?.isActive = false
    transferDetailRow?.isHidden = true
    transferFileLabel.stringValue = ""
    transferBytesLabel.stringValue = ""
    transferCancelButton.isHidden = true
    transferCancelButton.isEnabled = true
  }

  @objc func cancelCurrentOperation(_ sender: Any?) {
    guard busy, !transferCancelling else { return }
    transferCancelling = true
    transferCancelButton.isEnabled = false
    status(L("キャンセル中…"))
    operationTask?.cancel()
  }

  func runOperation(_ label: String, work: @escaping @Sendable () async throws -> [URL]) {
    guard !busy else {
      NSSound.beep()
      return
    }
    busy = true
    updateToolbar()
    status(label)
    operationSpinner.startAnimation(nil)
    operationTask = Task { [weak self] in
      guard let self else { return }
      var revealed: [URL] = []
      pendingCompletionStatus = nil
      do {
        revealed = try await work()
        hideTransferProgress()
        status(pendingCompletionStatus ?? (L("完了: ") + label))
      } catch is CancellationError {
        hideTransferProgress()
        status(L("操作をキャンセルしました"))
      } catch {
        hideTransferProgress()
        status(L("中断: ") + errorText(error))
        showError(error)
      }
      pendingCompletionStatus = nil
      busy = false
      canUndo = await operations.canUndo
      await FolderSizeService.shared.invalidateAll()
      for pane in panes where pane.isViewLoaded { pane.clearFolderSizeCache() }
      updateToolbar()
      operationSpinner.stopAnimation(nil)
      operationSpinner.isHidden = true
      scheduleStatusDismiss()
      for index in layout.visibleIndices {
        let pane = panes[index]
        if !revealed.isEmpty {
          if let tagID = pane.activeTagID {
            let tagPaths = Set(TagStore.shared.paths(matching: tagID))
            let matching = revealed.compactMap { url -> URL? in
              let p = url.standardizedFileURL.path
              return tagPaths.contains(p) ? URL(fileURLWithPath: p) : nil
            }
            if !matching.isEmpty { pane.setPendingSelection(Set(matching)) }
          } else {
            let matching = revealed.compactMap { url -> URL? in
              let std = url.standardizedFileURL
              guard pane.canRevealListedItem(std) else { return nil }
              return URL(fileURLWithPath: std.path)
            }
            if !matching.isEmpty { pane.setPendingSelection(Set(matching)) }
          }
        }
        pane.reload()
      }
      processExternalOpens()
    }
  }
  @objc func openFolder(_ sender: Any?) {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.directoryURL = activePane.url
    panel.prompt = L("開く")
    if panel.runModal() == .OK, let url = panel.url { activePane.navigate(url) }
  }
  @objc func openSelected(_ sender: Any?) { activePane.openSelected() }
  static func nextAvailableFolderName(base: String, existingNames: Set<String>) -> String {
    let lowered = Set(existingNames.map { $0.lowercased() })
    if !lowered.contains(base.lowercased()) { return base }
    for n in 2...1000 {
      let candidate = "\(base) \(n)"
      if !lowered.contains(candidate.lowercased()) { return candidate }
    }
    return base
  }
  @objc func newFolder(_ sender: Any?) {
    guard !busy, !activePane.isVirtualLocation, !activePane.isIPhoneLocation else { return }
    let existing = Set(activePane.allEntries.map(\.name))
    let suggested = Self.nextAvailableFolderName(base: L("新しいフォルダ"), existingNames: existing)
    guard let name = prompt(L("新規フォルダ"), value: suggested) else { return }
    do { try FileOperations.validateName(name) } catch {
      showError(error)
      return
    }
    let dest = activePane.url.appendingPathComponent(name)
    let ops = operations
    runOperation(L("フォルダを作成")) {
      try await ops.createFolder(at: dest)
      return [dest]
    }
  }
  func openGhostty(at folder: URL) {
    guard !IPhoneBrowser.shared.isManaged(folder) else { return }
    guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.mitchellh.ghostty") else {
      showError(NSError(domain: "Cove.Ghostty", code: 1,
        userInfo: [NSLocalizedDescriptionKey: L("Ghosttyが見つかりません")]))
      return
    }
    NSWorkspace.shared.open([folder], withApplicationAt: terminal, configuration: .init()) {
      [weak self] _, error in
      if let error { Task { @MainActor [weak self] in self?.showError(error) } }
    }
  }
  @objc func renameSelected(_ sender: Any?) {
    guard !busy, !activePane.isShowingTrash, !activePane.selectionIsOnIPhone,
      let selected = activePane.selection.first, activePane.selection.count == 1,
      !DirectoryService.isPathInTrash(selected.url),
      let name = prompt(
        L("名前を変更"), value: selected.name,
        selection: Self.renameSelectionRange(for: selected.name, isDirectory: selected.isDirectory))
    else { return }
    guard name != selected.name else { return }
    do { try FileOperations.validateName(name) } catch {
      showError(error)
      return
    }
    let ops = operations
    let sourceURL = selected.url
    let selectedIsDir = selected.isDirectory
    runOperation(L("名前を変更")) { [weak self] in
      let renamed = try await ops.rename(sourceURL, to: name)
      await MainActor.run {
        TagStore.shared.migratePath(from: sourceURL.path, to: renamed.path, includeDescendants: selectedIsDir)
        if selectedIsDir {
          PresetStore.shared.migratePath(from: sourceURL.path, to: renamed.path, includeDescendants: true)
          self?.panes.forEach { $0.migrateExpandedFolders(from: sourceURL, to: renamed) }
        }
      }
      return [renamed]
    }
  }
  @objc func trashSelected(_ sender: Any?) {
    trashSelection(requiresConfirmation: true)
  }
  @objc func trashSelectedImmediately(_ sender: Any?) {
    guard window?.isKeyWindow == true, window?.firstResponder === activePane.fileView else { return }
    trashSelection(requiresConfirmation: false)
  }
  private func trashSelection(requiresConfirmation: Bool) {
    let urls = activePane.trashSelectionURLs
    guard !busy, !urls.isEmpty, !activePane.isShowingTrash, !activePane.selectionIsOnIPhone,
          !urls.contains(where: { DirectoryService.isPathInTrash($0) }) else { return }
    trashURLs(urls, requiresConfirmation: requiresConfirmation)
  }
  func trashDroppedURLs(_ urls: [URL]) {
    let eligible = urls.filter { !DirectoryService.isPathInTrash($0) }
    guard !busy, !eligible.isEmpty else { return }
    trashURLs(eligible, requiresConfirmation: true)
  }
  private func trashURLs(_ urls: [URL], requiresConfirmation: Bool) {
    if requiresConfirmation && !confirm(
        L("%@項目をゴミ箱に入れますか？", String(urls.count)),
        urls.prefix(5).map(\.lastPathComponent).joined(separator: "\n"), button: L("ゴミ箱に入れる"))
    { return }
    let ops = operations
    let label = L("ゴミ箱へ移動")
    let total = urls.count
    runOperation(label) { [weak self] in
      for (index, url) in urls.enumerated() {
        if total > 1 {
          await MainActor.run { self?.status("\(label) (\(index + 1)/\(total))") }
        }
        try await ops.trash(url)
      }
      return []
    }
  }
  @objc func openTrash(_ sender: Any?) {
    activePane.openTrash()
    window?.makeFirstResponder(activePane.fileView)
  }
  var onEjectBusyAlert: ((_ title: String, _ message: String) -> Void)?
  var inspectEjectBusyVolume: @MainActor (URL) async -> [VolumeBusyEntry] = { url in
    let apps = VolumeEjectAlert.captureRunningApps()
    return await VolumeBusyProcessInspector.inspect(volumeURL: url, runningApps: apps)
  }
  func isEjectingVolume(_ url: URL) -> Bool {
    ejectingVolumePaths.contains(url.standardizedFileURL.path)
  }
  func canEjectVolume(_ url: URL) -> Bool {
    url.isFileURL && url.standardizedFileURL.path != "/" && !busy && !isEjectingVolume(url)
  }
  func isOnEjectingVolume(_ url: URL) -> Bool {
    let path = url.standardizedFileURL.path
    return ejectingVolumePaths.contains { path == $0 || path.hasPrefix($0 + "/") }
  }
  func ejectTargetVolume() -> (url: URL, name: String)? {
    if window?.firstResponder === sidebar.table, let selected = sidebar.selectedEjectableVolume() {
      return selected
    }
    if !activePane.isVirtualLocation, let containing = sidebar.ejectableVolume(containing: activePane.url) {
      return containing
    }
    return sidebar.selectedEjectableVolume()
  }
  @objc func ejectSelectedVolume(_ sender: Any?) {
    guard let target = ejectTargetVolume() else { NSSound.beep(); return }
    ejectVolume(at: target.url, name: target.name)
  }
  func ejectVolume(at volumeURL: URL, name: String) {
    let stdURL = URL(fileURLWithPath: volumeURL.standardizedFileURL.path)
    let mountPath = stdURL.path
    guard canEjectVolume(volumeURL) else {
      NSSound.beep()
      return
    }
    ejectingVolumePaths.insert(mountPath)
    sidebar.updateEjectControl(for: stdURL)
    status(L("「%@」を取り出しています…", name))

    func onVolume(_ url: URL) -> Bool {
      let path = url.standardizedFileURL.path
      return path == mountPath || path.hasPrefix(mountPath + "/")
    }
    let statisticsRead = statisticsRunning && statisticsFolder.map(onVolume) == true ? statisticsTask : nil
    if let statisticsRead {
      statisticsRevision += 1
      statisticsRead.cancel()
      statisticsRunning = false
    }
    let releases = panes.filter { $0.isViewLoaded && ($0.isVirtualLocation || onVolume($0.url)) }
      .map { $0.releaseVolumeHandles() }
    let clearedInspector = inspectorModel.entries.contains { onVolume($0.url) }
    let inspectorRead = clearedInspector ? inspectorModel.clear() : nil
    let infoReads = getInfoController?.model.releaseReads(matching: onVolume)
    let previewPanel = QLPreviewPanel.sharedPreviewPanelExists() ? QLPreviewPanel.shared() : nil
    let clearedPreview = previewPanel?.isVisible == true
      && previewPanel?.currentController as? BrowserWindowController === self
      && previewURLs.contains(where: onVolume)
    if clearedPreview {
      previewURLs = []
      previewPanel?.reloadData()
    }

    Task { [weak self] in
      for release in releases { await release.value }
      await inspectorRead?.value
      await infoReads?.value
      await statisticsRead?.value
      await ThumbnailPipeline.shared.waitForReads(matching: onVolume)
      await FolderSizeService.shared.invalidate(affecting: [stdURL])
      do {
        try await Task.detached(priority: .userInitiated) {
          // The GUI can inherit a shell’s working directory when launched from Terminal.
          let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).standardizedFileURL.path
          if cwd == mountPath || cwd.hasPrefix(mountPath + "/") {
            _ = FileManager.default.changeCurrentDirectoryPath("/")
          }
          try NSWorkspace.shared.unmountAndEjectDevice(at: stdURL)
        }.value
        guard let self else { return }
        self.ejectingVolumePaths.remove(mountPath)
        self.sidebar.removeEjectedVolume(at: stdURL)
        let home = FileManager.default.homeDirectoryForCurrentUser
        if clearedPreview && self.previewURLs.isEmpty { previewPanel?.orderOut(nil) }
        let visibleSet = Set(self.layout.visibleIndices)
        for (idx, pane) in self.panes.enumerated() {
          if pane.isVirtualLocation {
            if visibleSet.contains(idx) && pane.isViewLoaded {
              pane.reload(background: true)
            }
          } else if onVolume(pane.url) {
            if visibleSet.contains(idx) && pane.isViewLoaded {
              pane.navigate(home)
            } else {
              pane.escapeEjectedVolume(to: home)
            }
          }
        }
        self.getInfoController?.model.reload()
        self.status(L("「%@」を取り出しました", name))
      } catch {
        guard let self else { return }
        let failure = error as NSError
        let isBusyError = (failure.domain == NSOSStatusErrorDomain && failure.code == -47)
          || (failure.domain == NSPOSIXErrorDomain && failure.code == Int(EBUSY))
        var busyEntries: [VolumeBusyEntry] = []
        if isBusyError {
          // Inspect off the UI thread with a strict timeout before reloading Cove's panes
          // so Cove itself does not race with the scan.
          busyEntries = await self.inspectEjectBusyVolume(stdURL)
        }
        self.ejectingVolumePaths.remove(mountPath)
        self.sidebar.updateEjectControl(for: stdURL)
        let visibleSet = Set(self.layout.visibleIndices)
        for (idx, pane) in self.panes.enumerated()
          where visibleSet.contains(idx) && pane.isViewLoaded && (pane.isVirtualLocation || onVolume(pane.url))
        {
          pane.reload()
        }
        if infoReads != nil { self.getInfoController?.model.reload() }
        if clearedInspector { self.updateInspector() }
        if clearedPreview { self.syncQuickLook(for: self.activePane.selection) }
        self.status(L("「%@」を取り出せませんでした", name))
        if isBusyError {
          let title = L("「%@」を取り出せませんでした", name)
          let message = VolumeEjectAlert.informativeText(for: busyEntries)
          if let onEjectBusyAlert {
            onEjectBusyAlert(title, message)
          } else {
            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = message
            if let window = self.window { await alert.beginSheetModal(for: window) } else { alert.runModal() }
          }
        } else {
          self.showError(error)
        }
      }
    }
  }
  func openFullDiskAccessSettings() {
    guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") else { return }
    NSWorkspace.shared.open(url)
  }
  func revealCoveAppInFinder() {
    let appURL = Bundle.main.bundleURL
    if let finder = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.finder") {
      NSWorkspace.shared.open([appURL.deletingLastPathComponent()], withApplicationAt: finder, configuration: .init()) {
        [weak self] _, error in
        if let error { Task { @MainActor [weak self] in self?.showError(error) } }
      }
    } else {
      NSWorkspace.shared.activateFileViewerSelecting([appURL])
    }
  }
  @objc func openTrashInFinder(_ sender: Any?) {
    let trashURL = DirectoryService.homeTrashURL()
    if let finder = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.finder") {
      NSWorkspace.shared.open([trashURL], withApplicationAt: finder, configuration: .init()) {
        [weak self] _, error in
        if let error { Task { @MainActor [weak self] in self?.showError(error) } }
      }
    } else {
      NSWorkspace.shared.open(trashURL)
    }
  }
  @objc func putBackSelected(_ sender: Any?) {
    guard !busy, activePane.isShowingTrash else { return }
    let entries = activePane.selection
    guard !entries.isEmpty else { return }
    let ops = operations
    let label = L("元の場所へ戻す")
    let total = entries.count
    runOperation(label) { [weak self] in
      var restored: [URL] = []
      for (index, entry) in entries.enumerated() {
        if total > 1 {
          await MainActor.run { self?.status("\(label) (\(index + 1)/\(total))") }
        }
        let dest = try await ops.putBackFromTrash(entry.url)
        await MainActor.run {
          TagStore.shared.migratePath(
            from: entry.url.path, to: dest.path, includeDescendants: entry.isDirectory)
        }
        restored.append(dest)
      }
      await MainActor.run {
        guard let self else { return }
        if restored.count == 1 {
          self.pendingCompletionStatus = L("「%@」を元の場所へ戻しました", restored[0].lastPathComponent)
        } else if restored.count > 1 {
          self.pendingCompletionStatus = L("%@項目を元の場所へ戻しました", restored.count.formatted())
        }
      }
      return restored
    }
  }
  @objc func restoreSelectedToOtherPane(_ sender: Any?) {
    guard !busy, activePane.isShowingTrash,
          let target = otherPane, !target.isVirtualLocation
    else { return }
    let entries = activePane.selection
    guard !entries.isEmpty else { return }
    restoreTrashEntries(entries, toDirectory: target.url)
  }
  @objc func restoreSelectedToFolder(_ sender: Any?) {
    guard !busy, activePane.isShowingTrash else { return }
    let entries = activePane.selection
    guard !entries.isEmpty else { return }
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.canCreateDirectories = true
    panel.message = L("復元先フォルダを選択")
    panel.prompt = L("復元")
    panel.directoryURL = otherPane.flatMap { $0.isVirtualLocation ? nil : $0.url }
      ?? FileManager.default.homeDirectoryForCurrentUser
    guard panel.runModal() == .OK, let destDir = panel.url else { return }
    if DirectoryService.isPathInTrash(destDir) {
      showError(CoveError.unsupported(L("ゴミ箱の中へは復元できません")))
      return
    }
    restoreTrashEntries(entries, toDirectory: destDir)
  }
  private func restoreTrashEntries(_ entries: [FileEntry], toDirectory destinationDir: URL) {
    guard !busy, !entries.isEmpty else { return }
    let destFolder = URL(fileURLWithPath: destinationDir.standardizedFileURL.path)
    let ops = operations
    let label = L("ゴミ箱から復元")
    let total = entries.count
    runOperation(label) { [weak self] in
      var restored: [URL] = []
      for (index, entry) in entries.enumerated() {
        if total > 1 {
          await MainActor.run { self?.status("\(label) (\(index + 1)/\(total))") }
        }
        let target = destFolder.appendingPathComponent(entry.name)
        let dest = try await ops.restoreFromTrash(entry.url, to: target)
        await MainActor.run {
          TagStore.shared.migratePath(
            from: entry.url.path, to: dest.path, includeDescendants: entry.isDirectory)
        }
        restored.append(dest)
      }
      await MainActor.run {
        guard let self else { return }
        let folderName = destFolder.lastPathComponent.isEmpty ? "/" : destFolder.lastPathComponent
        if restored.count == 1 {
          self.pendingCompletionStatus = L(
            "「%@」を「%@」へ復元しました", restored[0].lastPathComponent, folderName)
        } else if restored.count > 1 {
          self.pendingCompletionStatus = L(
            "%@項目を「%@」へ復元しました", restored.count.formatted(), folderName)
        }
      }
      return restored
    }
  }
  @objc func emptyTrash(_ sender: Any?) {
    guard !busy else { NSSound.beep(); return }
    let alert = NSAlert()
    alert.alertStyle = .critical
    alert.messageText = L("ゴミ箱を空にしますか？")
    if activePane.isShowingTrash && !activePane.trashPermissionDenied && !activePane.allEntries.isEmpty {
      let count = activePane.allEntries.count
      alert.informativeText = count == 1
        ? L("ゴミ箱内の1項目は完全に削除され、⌘Z（取り消す）では元に戻せません。")
        : L("ゴミ箱内の%@項目は完全に削除され、⌘Z（取り消す）では元に戻せません。", count.formatted())
    } else {
      alert.informativeText = L("ゴミ箱内の項目は完全に削除され、⌘Z（取り消す）では元に戻せません。")
    }
    let cancelButton = alert.addButton(withTitle: L("キャンセル"))
    cancelButton.keyEquivalent = "\r"
    let emptyButton = alert.addButton(withTitle: L("ゴミ箱を空にする"))
    emptyButton.hasDestructiveAction = true
    emptyButton.keyEquivalent = ""
    guard alert.runModal() == .alertSecondButtonReturn else { return }

    let ops = operations
    runOperation(L("ゴミ箱を空にする")) { [weak self] in
      let outcome = try await ops.emptyTrash()
      await MainActor.run {
        guard let self else { return }
        if outcome.permissionDenied {
          self.pendingCompletionStatus = L("フルディスクアクセスが必要です")
        } else if !outcome.failures.isEmpty {
          self.pendingCompletionStatus = L("ゴミ箱から%@項目を削除（%@項目は削除できませんでした）",
            outcome.removedCount.formatted(), outcome.failures.count.formatted())
        } else if outcome.removedCount == 0 {
          self.pendingCompletionStatus = L("ゴミ箱はすでに空です")
        } else if outcome.removedCount == 1 {
          self.pendingCompletionStatus = L("ゴミ箱を空にしました（1項目を削除）")
        } else {
          self.pendingCompletionStatus = L("ゴミ箱を空にしました（%@項目を削除）", outcome.removedCount.formatted())
        }
      }
      return []
    }
  }
  @objc func undo(_ sender: Any?) { undoOperation(sender) }
  @objc func undoOperation(_ sender: Any?) {
    let ops = operations
    runOperation(L("直前の安全な操作を取り消す")) { [weak self] in
      let outcome = try await ops.undoWithOutcome()
      if let previous = outcome.previousURL, let revealed = outcome.revealedURL {
        await MainActor.run {
          TagStore.shared.migratePath(
            from: previous.path, to: revealed.path, includeDescendants: outcome.isDirectory)
          if outcome.isDirectory {
            PresetStore.shared.migratePath(from: previous.path, to: revealed.path, includeDescendants: true)
            self?.panes.forEach { $0.migrateExpandedFolders(from: previous, to: revealed) }
          }
        }
      }
      return outcome.revealedURL.map { [$0] } ?? []
    }
  }
  @objc func duplicateSelected(_ sender: Any?) {
    let urls = activePane.topLevelSelection.map(\.url)
    guard !urls.isEmpty, !busy, !activePane.isShowingTrash, !activePane.selectionIsOnIPhone,
          !urls.contains(where: { DirectoryService.isPathInTrash($0) }) else { return }
    let ops = operations
    let label = L("複製して検証中")
    let total = urls.count
    let firstName = urls.first?.lastPathComponent
    runOperation(label) { [weak self] in
      let sessionID = await MainActor.run {
        self?.beginTransferProgress(kind: .duplicate, itemCount: total, firstFileName: firstName) ?? 0
      }
      var itemSizes: [Int64] = []
      itemSizes.reserveCapacity(total)
      for source in urls {
        itemSizes.append((try? await ops.logicalBytes(of: source)) ?? 0)
      }
      let batchTotal = itemSizes.reduce(0, +)
      var priorBytes: Int64 = 0
      var created: [URL] = []
      for (index, source) in urls.enumerated() {
        let itemSize = itemSizes[index]
        let prior = priorBytes
        let dupURL = try await ops.duplicate(source) { [weak self] progress in
          Task { @MainActor in
            self?.updateTransferProgress(
              sessionID: sessionID,
              kind: .duplicate,
              itemIndex: index,
              itemCount: total,
              priorBytes: prior,
              itemBytes: itemSize,
              batchTotalBytes: batchTotal,
              progress: progress)
          }
        }
        priorBytes += itemSize
        created.append(dupURL)
      }
      return created
    }
  }
  var hasPasteboardFileURLs: Bool {
    NSPasteboard.general.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
  }
  @objc func copyFiles(_ sender: Any?) { activePane.copyToPasteboard() }
  @objc func copyPaths(_ sender: Any?) {
    let selected = activePane.selection.map { $0.url.path }
    guard !selected.isEmpty || !activePane.isVirtualLocation else { return }
    let text = selected.isEmpty ? activePane.url.path : selected.joined(separator: "\n")
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
    status(L("絶対パスをコピーしました"))
  }
  @objc func pasteFiles(_ sender: Any?) {
    guard !busy, !activePane.isVirtualLocation, !activePane.isIPhoneLocation,
      let urls = NSPasteboard.general.readObjects(
        forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty
    else { return }
    transfer(urls, to: activePane.url, moving: false)
  }
  @objc func pasteAndMove(_ sender: Any?) {
    guard !busy, !activePane.isVirtualLocation, !activePane.isIPhoneLocation,
      let urls = NSPasteboard.general.readObjects(
        forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty
    else { return }
    if urls.contains(where: { DirectoryService.isPathInTrash($0) }) {
      showError(CoveError.unsupported(L("ゴミ箱内の項目は「ゴミ箱から復元」を使用してください。")))
      return
    }
    transfer(urls, to: activePane.url, moving: true)
  }
  @objc func copyToOther(_ sender: Any?) {
    guard let target = otherPane, !target.isVirtualLocation, !target.isIPhoneLocation else { return }
    transfer(activePane.topLevelSelection.map(\.url), to: target.url, moving: false)
  }
  @objc func moveToOther(_ sender: Any?) {
    guard let target = otherPane, !target.isVirtualLocation, !target.isIPhoneLocation,
          !activePane.isShowingTrash, !activePane.selectionIsOnIPhone else { return }
    let urls = activePane.selection.map(\.url)
    guard !urls.contains(where: { DirectoryService.isPathInTrash($0) }) else { return }
    transfer(urls, to: target.url, moving: true)
  }
  func transfer(_ sources: [URL], to destination: URL, moving: Bool) {
    guard !busy, !sources.isEmpty else { return }
    // Card ingest does not come through here. iPhone copies stay verified.
    let verify = StateStore.shared.state.verifiesCopies
      || sources.contains(where: { IPhoneBrowser.shared.isManaged($0) })
    if moving && verify
      && !confirm(
        L("%@ファイルを移動しますか？", String(sources.count)),
        L("保存先: %@\nコピーを検証した後、移動元をゴミ箱へ入れます。フォルダの移動は未対応です。", destination.path), button: L("検証して移動"))
    {
      return
    }
    if moving && !verify
      && !confirm(
        L("照合せずに%@項目をコピーしますか？", String(sources.count)),
        L("保存先: %@\n照合しないため、移動元はゴミ箱へ入れません。", destination.path),
        button: L("照合せずコピー"))
    {
      return
    }
    let ops = operations
    let label = verify
      ? (moving ? L("移動と検証中") : L("コピーと検証中"))
      : L("照合なしでコピー中")
    let unverifiedDone = moving
      ? L("照合なしでコピーしました。移動元は残しています。")
      : L("照合なしでコピーしました")
    let kind: TransferProgressKind = verify ? (moving ? .move : .copy) : .unverifiedCopy
    let total = sources.count
    let firstName = sources.first?.lastPathComponent
    runOperation(label) { [weak self] in
      let sessionID = await MainActor.run {
        self?.beginTransferProgress(kind: kind, itemCount: total, firstFileName: firstName) ?? 0
      }
      var itemSizes: [Int64] = []
      itemSizes.reserveCapacity(total)
      for source in sources {
        itemSizes.append((try? await ops.logicalBytes(of: source)) ?? 0)
      }
      let batchTotal = itemSizes.reduce(0, +)
      var priorBytes: Int64 = 0
      var created: [URL] = []
      for (index, source) in sources.enumerated() {
        let itemSize = itemSizes[index]
        let prior = priorBytes
        let target = destination.appendingPathComponent(source.lastPathComponent)
        let reportProgress: @Sendable (FileTransferProgress) -> Void = { [weak self] progress in
          Task { @MainActor in
            self?.updateTransferProgress(
              sessionID: sessionID,
              kind: kind,
              itemIndex: index,
              itemCount: total,
              priorBytes: prior,
              itemBytes: itemSize,
              batchTotalBytes: batchTotal,
              progress: progress)
          }
        }
        if moving && verify {
          try await ops.moveFile(source, to: target, progress: reportProgress, verify: true)
          await MainActor.run {
            TagStore.shared.migratePath(from: source.path, to: target.path, includeDescendants: false)
          }
        } else {
          // Unverified moves stay copies: the source is not trashed.
          try await ops.copy(source, to: target, progress: reportProgress, verify: verify)
        }
        priorBytes += itemSize
        created.append(target)
      }
      if !verify {
        await MainActor.run { self?.pendingCompletionStatus = unverifiedDone }
      }
      return created
    }
  }
  @objc func newTag(_ sender: Any?) {
    createTag(parentID: activePane.activeTagID)
  }
  func createTag(parentID: UUID? = nil, assignToPaths: [String] = []) {
    let title = parentID == nil ? L("新しいタグを作成") : L("子タグを追加")
    var draftName = ""
    var draftColor: TagColor = .blue
    var draftParentID = parentID
    while true {
      guard let result = TagEditorDialog.present(
        title: title, confirmTitle: L("作成"),
        initialName: draftName, initialColor: draftColor, initialParentID: draftParentID)
      else { return }
      draftName = result.name
      draftColor = result.color
      draftParentID = result.parentID
      do {
        let created = try TagStore.shared.createTag(
          name: result.name, color: result.color, parentID: result.parentID)
        if !assignToPaths.isEmpty {
          _ = TagStore.shared.assign(tagID: created.id, to: assignToPaths)
          status(L("タグ「%@」を作成して付与しました", created.name))
        } else {
          status(L("タグ「%@」を作成しました", created.name))
        }
        return
      } catch { showError(error) }
    }
  }
  func editTag(id: UUID) {
    guard let existing = TagStore.shared.tag(id: id) else { return }
    var draftName = existing.name
    var draftColor = existing.color
    var draftParentID = existing.parentID
    while true {
      guard let result = TagEditorDialog.present(
        title: L("タグを編集"), confirmTitle: L("保存"),
        initialName: draftName, initialColor: draftColor,
        initialParentID: draftParentID, excludingSubtreeOf: id)
      else { return }
      draftName = result.name
      draftColor = result.color
      draftParentID = result.parentID
      do {
        try TagStore.shared.updateTag(
          id: id, name: result.name, color: result.color, parentID: result.parentID)
        status(L("タグ「%@」を更新しました", result.name.trimmingCharacters(in: .whitespacesAndNewlines)))
        return
      } catch { showError(error) }
    }
  }
  func deleteTag(id: UUID) {
    guard let existing = TagStore.shared.tag(id: id) else { return }
    let subtreeCount = TagStore.shared.catalog.subtreeIDs(of: id).count
    let detail = subtreeCount > 1
      ? L("配下の%@個のタグも削除されます。ファイルとフォルダは削除されません。", String(subtreeCount - 1))
      : L("ファイルとフォルダは削除されません。")
    guard confirm(L("タグ「%@」を削除しますか？", existing.name), detail, button: L("タグを削除")) else { return }
    _ = TagStore.shared.deleteTag(id: id)
    status(L("タグ「%@」を削除しました", existing.name))
  }
  @objc func showTagPicker(_ sender: Any?) {
    palette?.close()
    tagPicker?.close()
    let selection = activePane.selection
    guard !selection.isEmpty else { NSSound.beep(); return }
    let paths = selection.map(\.url.path)
    let summary = selection.count == 1
      ? selection[0].name
      : L("%@件の項目を選択中", String(selection.count))
    let controller = TagPickerController(targetPaths: paths, targetSummary: summary, store: .shared)
    controller.onStatus = { [weak self] message in
      self?.status(message)
    }
    controller.onRequestCreateDialog = { [weak self] assignPaths in
      self?.createTag(parentID: nil, assignToPaths: assignPaths)
    }
    controller.onClose = { [weak self, weak controller] in
      guard let self else { return }
      if self.tagPicker === controller { self.tagPicker = nil }
      self.activePane.ensureFileViewFocusIfAllowed()
    }
    tagPicker = controller
    controller.present(relativeTo: window)
  }
  @objc func createTagAndAssignToSelection(_ sender: Any?) {
    let paths = activePane.selection.map(\.url.path)
    guard !paths.isEmpty else { return }
    createTag(parentID: nil, assignToPaths: paths)
    activePane.ensureFileViewFocusIfAllowed()
  }
  @discardableResult
  func toggleTagOnSelection(tagID: UUID) -> Bool? {
    guard let tag = TagStore.shared.tag(id: tagID) else { return nil }
    let paths = activePane.selection.map(\.url.path)
    guard !paths.isEmpty else { return nil }
    let assigned = TagStore.shared.toggle(tagID: tagID, for: paths)
    status(assigned ? L("タグ「%@」を付与しました", tag.name) : L("タグ「%@」を外しました", tag.name))
    if tagPicker == nil {
      activePane.ensureFileViewFocusIfAllowed()
    }
    return assigned
  }
  @objc func toggleTagOnSelection(_ sender: NSMenuItem) {
    guard let raw = sender.representedObject as? String, let tagID = UUID(uuidString: raw) else { return }
    _ = toggleTagOnSelection(tagID: tagID)
  }
  @objc func removeAllTagsFromSelection(_ sender: Any?) {
    let paths = activePane.selection.map(\.url.path)
    guard !paths.isEmpty else { return }
    let cleared = TagStore.shared.removeAllTags(from: paths)
    if cleared > 0 { status(L("タグをすべて外しました")) }
    if tagPicker == nil {
      activePane.ensureFileViewFocusIfAllowed()
    }
  }
  @objc func setTagFilterFromMenu(_ sender: NSMenuItem) {
    guard let raw = sender.representedObject as? String,
          let filter = TagFilter(storageValue: raw) else { return }
    activePane.setTagFilter(filter)
  }
  @objc func focusPath(_ sender: Any?) {
    activePane.focusPath()
  }
  @objc func focusSearch(_ sender: Any?) { activePane.focusSearch() }
  @objc func showList(_ sender: Any?) { activePane.setViewMode(.list) }
  @objc func showTiles(_ sender: Any?) { activePane.setViewMode(.tiles) }
  @objc func setAppearance(_ sender: NSMenuItem) {
    let names: [NSAppearance.Name?] = [nil, .aqua, .darkAqua]
    guard names.indices.contains(sender.tag) else { return }
    let name = names[sender.tag]
    NSApp.appearance = name.flatMap { NSAppearance(named: $0) }
    StateStore.shared.state.appearance = name?.rawValue
    saveState()
  }
  @objc func back(_ sender: Any?) { activePane.back() }
  @objc func forward(_ sender: Any?) { activePane.forward() }
  @objc func parentFolder(_ sender: Any?) { activePane.up() }
  @objc func breadcrumbLeft(_ sender: Any?) { activePane.breadcrumbLeft() }
  @objc func breadcrumbRight(_ sender: Any?) { activePane.breadcrumbRight() }
  @objc func refresh(_ sender: Any?) { activePane.refresh() }
  @objc func toggleHidden(_ sender: Any?) {
    activePane.showHidden.toggle()
    activePane.reload()
    saveState()
  }
  @objc func newTab(_ sender: Any?) { activePane.newTab() }
  @objc func closeTab(_ sender: Any?) {
    if let keyWindow = NSApp.keyWindow, keyWindow !== window {
      keyWindow.performClose(sender)
      return
    }
    if activePane.tabs.count > 1 { activePane.closeTab() } else { window?.performClose(nil) }
  }
  @objc func restoreTab(_ sender: Any?) { activePane.restoreTab() }
  @objc func selectPreviousTab(_ sender: Any?) { activePane.selectPreviousTab() }
  @objc func selectNextTab(_ sender: Any?) { activePane.selectNextTab() }
  @objc func switchPane(_ sender: Any?) {
    let next = panes[layout.next(after: activeIndex)]
    activate(next)
    window?.makeFirstResponder(next.fileView)
    saveState()
  }
  @objc func selectPane(_ sender: NSMenuItem) {
    guard layout.visibleIndices.contains(sender.tag) else { return }
    let pane = panes[sender.tag]
    activate(pane)
    window?.makeFirstResponder(pane.fileView)
    saveState()
  }
  @objc func togglePanes(_ sender: Any?) {
    setPaneLayout(layout == .single ? lastSplitLayout : .single)
  }
  @objc func toggleColumns(_ sender: Any?) { setPaneLayout(layout.togglingColumns()) }
  @objc func toggleRows(_ sender: Any?) { setPaneLayout(layout.togglingRows()) }
  @objc func showFourPanes(_ sender: Any?) { setPaneLayout(.grid) }
  func setPaneLayout(_ value: PaneLayout) {
    guard !busy else { return }
    if value != .single { lastSplitLayout = value }
    layout = value
    applyPaneLayout(balance: true)
    let visible = Set(layout.visibleIndices)
    for index in panes.indices {
      if visible.contains(index) {
        if !panes[index].isListingLoading {
          panes[index].reload(background: true)
        }
      } else if panes[index].isViewLoaded {
        panes[index].suspendWhenHidden()
      }
    }
    if !visible.contains(activeIndex) { activate(panes[activeIndex % layout.paneCount]) }
    window?.makeFirstResponder(activePane.fileView)
    saveState()
  }
  func applyPaneLayout(balance: Bool = false) {
    for item in paneSplit.splitViewItems { item.minimumThickness = 0 }
    for group in paneGroups { group.splitViewItems[1].isCollapsed = true }
    paneSplit.splitView.isVertical = layout != .rows
    paneSplit.splitViewItems[1].isCollapsed = !dualPane
    for group in paneGroups { group.splitViewItems[1].isCollapsed = layout != .grid }
    for item in paneSplit.splitViewItems { item.minimumThickness = layout == .rows ? 180 : 290 }
    rootSplit.splitViewItems[1].minimumThickness = layout.hasColumns ? 596 : 330
    if let window {
      let screen = window.screen?.visibleFrame
      let minimumHeight: CGFloat = layout.hasRows ? max(500, min(680, screen?.height ?? 680)) : 500
      window.minSize = NSSize(width: 1000, height: minimumHeight)
      if window.frame.height < minimumHeight {
        var frame = window.frame
        let top = frame.maxY
        frame.size.height = minimumHeight
        frame.origin.y = max(screen?.minY ?? 0, top - minimumHeight)
        window.setFrame(frame, display: true)
      }
    }
    window?.contentView?.layoutSubtreeIfNeeded()
    if balance && dualPane {
      let length = paneSplit.splitView.isVertical ? paneSplit.splitView.bounds.width : paneSplit.splitView.bounds.height
      paneSplit.splitView.setPosition(length / 2, ofDividerAt: 0)
      if layout == .grid {
        for group in paneGroups { group.splitView.setPosition(group.splitView.bounds.height / 2, ofDividerAt: 0) }
      }
    }
  }
  @objc func toggleOrientation(_ sender: Any?) {
    if layout.paneCount == 2 { setPaneLayout(layout == .columns ? .rows : .columns) }
  }
  @objc func toggleInspector(_ sender: Any?) {
    inspectorItem.isCollapsed.toggle()
    lastInspectorCollapsed = inspectorItem.isCollapsed
    updateInspector()
    saveState()
  }
  @objc func toggleColumn(_ sender: NSMenuItem) {
    guard let id = sender.representedObject as? String else { return }
    activePane.toggleColumn(id)
  }
  @objc func sortByColumn(_ sender: NSMenuItem) {
    guard let id = sender.representedObject as? String else { return }
    activePane.setSort(key: id, ascending: activePane.currentSortAscending)
  }
  @objc func setSortOrder(_ sender: NSMenuItem) {
    activePane.setSort(key: activePane.currentSortKey, ascending: sender.tag == 1)
  }
  @objc func showDateColumns(_ sender: Any?) {
    activePane.setViewMode(.list)
    for id in ["modified", "created"] {
      activePane.table.tableColumn(withIdentifier: .init(id))?.isHidden = false
    }
    activePane.table.sizeLastColumnToFit()
    saveState()
    status(L("作成日時・更新日時の列を表示しました。列見出しのクリックで並べ替えできます"))
  }
  @objc func toggleCopyVerification(_ sender: Any?) {
    let next = !StateStore.shared.state.verifiesCopies
    StateStore.shared.state.verifyCopies = next
    saveState()
    status(next
      ? L("コピー後に照合します")
      : L("照合なしのコピーに切り替えました。移動元は削除しません。"))
  }
  @objc func toggleFolderSizes(_ sender: Any?) {
    let next = !StateStore.shared.state.showsFolderSizes
    StateStore.shared.state.calculateFolderSizes = next
    saveState()
    for index in panes.indices where panes[index].isViewLoaded {
      if layout.visibleIndices.contains(index) {
        panes[index].handleFolderSizePreferenceChanged()
      } else if !next {
        panes[index].clearFolderSizeCache()
      }
    }
    status(next ? L("フォルダサイズの自動計算をオンにしました") : L("フォルダサイズの自動計算をオフにしました"))
  }
  @objc func increaseDisplaySize(_ sender: Any?) {
    guard let height = [24.0, 30.0, 38.0].first(where: { $0 > activePane.density }) else { return }
    activePane.setDensity(height)
    saveState()
  }
  @objc func decreaseDisplaySize(_ sender: Any?) {
    guard let height = [38.0, 30.0, 24.0].first(where: { $0 < activePane.density }) else { return }
    activePane.setDensity(height)
    saveState()
  }
  @objc func resetDisplaySize(_ sender: Any?) {
    activePane.setDensity(30)
    saveState()
  }
  @objc func setDensity(_ sender: NSMenuItem) {
    activePane.setDensity(Double(sender.tag))
    saveState()
  }
  @objc func toggleSidebar(_ sender: Any?) {
    rootSplit.splitViewItems[0].isCollapsed.toggle()
    lastSidebarCollapsed = rootSplit.splitViewItems[0].isCollapsed
    saveState()
  }
  @objc func addFavorite(_ sender: Any?) {
    guard !activePane.isVirtualLocation else { return }
    let path = activePane.url.standardizedFileURL.path
    let store = StateStore.shared
    if store.state.favorites.contains(path) {
      store.state.favorites.removeAll { $0 == path }
      status(L("お気に入りから削除しました"))
    } else {
      store.state.favorites.append(path)
      status(L("お気に入りへ追加しました"))
    }
    store.save()
    sidebar.refresh()
    updateToolbar()
  }
  @objc func chooseFavoriteFolders(_ sender: Any?) {
    guard let window else { return }
    let panel = NSOpenPanel()
    panel.title = L("お気に入りに追加するフォルダを選択")
    panel.prompt = L("追加")
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = true
    panel.directoryURL = activePane.url
    panel.beginSheetModal(for: window) { [weak self] response in
      guard response == .OK else { return }
      self?.addFavoriteFolders(panel.urls)
    }
  }
  func addFavoriteFolders(_ urls: [URL]) {
    favoriteValidationCount += 1
    Task { [weak self] in
      let result = await Task.detached(priority: .utility) { FavoriteFolders.validate(urls) }.value
      guard let self else { return }
      defer { favoriteValidationCount -= 1 }
      storeFavoriteFolders(result)
    }
  }
  private func storeFavoriteFolders(_ result: FavoriteFolders) {
    let store = StateStore.shared
    var added = 0
    for url in result.urls {
      let path = url.standardizedFileURL.path
      if !store.state.favorites.contains(path) {
        store.state.favorites.append(path)
        added += 1
      }
    }
    store.save()
    sidebar.refresh()
    updateToolbar()
    let message = added > 0 ? L("%@個のフォルダをお気に入りに追加しました", String(added))
      : result.urls.isEmpty ? L("フォルダのみ追加できます。リンクは追加できません。")
      : L("選んだフォルダはすでにお気に入りに登録されています")
    status(message + (result.rejectedCount > 0 ? " · " + L("%@件をスキップしました", String(result.rejectedCount)) : ""))
  }
  static func formatStatisticsSummary(_ stats: FolderStatistics) -> String {
    var lines: [String] = [
      L("%@ファイル ・ %@フォルダ\n合計 %@\n",
        stats.files.formatted(), stats.folders.formatted(),
        ByteCountFormatter.string(fromByteCount: stats.bytes, countStyle: .file))
        .trimmingCharacters(in: .newlines)
    ]
    if stats.symbolicLinks > 0 {
      lines.append(L("シンボリックリンク: %@件\n", stats.symbolicLinks.formatted()).trimmingCharacters(in: .newlines))
    }
    let ranked = stats.countsByExtension.sorted { a, b in
      let aBytes = stats.bytesByExtension[a.key] ?? 0
      let bBytes = stats.bytesByExtension[b.key] ?? 0
      if aBytes != bBytes { return aBytes > bBytes }
      if a.value != b.value { return a.value > b.value }
      return a.key < b.key
    }
    if !ranked.isEmpty {
      lines.append("")
      for (ext, count) in ranked.prefix(30) {
        let label = ext == "(なし)" ? L("(なし)") : ext.uppercased()
        let bytes = ByteCountFormatter.string(fromByteCount: stats.bytesByExtension[ext] ?? 0, countStyle: .file)
        lines.append("\(label): \(count.formatted()) (\(bytes))")
      }
    }
    if !stats.inaccessible.isEmpty {
      lines.append(L("\n読取不可: %@件", String(stats.inaccessible.count)).trimmingCharacters(in: .newlines))
    }
    return lines.joined(separator: "\n")
  }
  @objc func showStatistics(_ sender: Any?) {
    guard !activePane.isVirtualLocation, !activePane.isIPhoneLocation,
          !isOnEjectingVolume(activePane.url) else { return }
    statisticsTask?.cancel()
    statisticsRevision += 1
    let rev = statisticsRevision
    let folder = activePane.url
    statisticsFolder = folder
    statisticsRunning = true
    status(L("フォルダ容量を計算中…"))
    statisticsTask = Task { [weak self] in
      let service = DirectoryService()
      do {
        let stats = try await service.statistics(at: folder)
        guard let self, !Task.isCancelled, self.statisticsRevision == rev else { return }
        statisticsRunning = false
        if !busy {
          operationSpinner.stopAnimation(nil)
          operationSpinner.isHidden = true
        }
        guard window?.isVisible == true, window?.attachedSheet == nil else {
          scheduleStatusDismiss()
          return
        }
        let summary = Self.formatStatisticsSummary(stats)
        let alert = NSAlert()
        alert.messageText = (folder.lastPathComponent.isEmpty ? "/" : folder.lastPathComponent) + L(" の統計")
        alert.informativeText = folder.path
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 380, height: 220))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 360, height: 220))
        textView.isEditable = false
        textView.isSelectable = true
        textView.font = .monospacedSystemFont(ofSize: 11.5, weight: .regular)
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.string = summary
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        scroll.documentView = textView
        alert.accessoryView = scroll
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: L("コピー"))
        if alert.runModal() == .alertSecondButtonReturn {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(folder.path + "\n" + summary, forType: .string)
          status(L("コピーしました"))
        } else {
          status(L("集計完了"))
        }
      } catch is CancellationError {
        await MainActor.run { [weak self] in
          guard let self, self.statisticsRevision == rev else { return }
          self.statisticsRunning = false
          if !self.busy {
            self.operationSpinner.stopAnimation(nil)
            self.operationSpinner.isHidden = true
          }
          self.scheduleStatusDismiss()
        }
        return
      } catch {
        guard let self, !Task.isCancelled, self.statisticsRevision == rev else { return }
        statisticsRunning = false
        if !busy {
          operationSpinner.stopAnimation(nil)
          operationSpinner.isHidden = true
        }
        scheduleStatusDismiss()
        showError(error)
      }
    }
  }
  static func formatHistoryText(_ raw: String, rawMode: Bool) -> String {
    let lines = raw.split(whereSeparator: \.isNewline).map(String.init)
    guard !lines.isEmpty else { return L("操作履歴はまだありません。") }
    if rawMode {
      let rawLimit = 1000
      let recentRaw = Array(lines.suffix(rawLimit).reversed())
      if lines.count > rawLimit {
        let header = L("最新 %@ 件を表示（全 %@ 件）", rawLimit.formatted(), lines.count.formatted())
        return ([header, ""] + recentRaw).joined(separator: "\n")
      }
      return recentRaw.joined(separator: "\n")
    }
    let limit = 500
    let recent = Array(lines.suffix(limit).reversed())
    let iso = ISO8601DateFormatter()
    let displayDate = DateFormatter()
    displayDate.dateFormat = "yyyy/MM/dd HH:mm:ss"
    var formatted: [String] = []
    if lines.count > limit {
      formatted.append(L("最新 %@ 件を表示（全 %@ 件）", limit.formatted(), lines.count.formatted()))
      formatted.append("")
    }
    for line in recent {
      guard let data = line.data(using: .utf8),
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            let op = obj["operation"] as? String else {
        formatted.append(line)
        continue
      }
      let dateRaw = obj["date"] as? String ?? ""
      let date = iso.date(from: dateRaw).map { displayDate.string(from: $0) } ?? dateRaw
      let source = obj["source"] as? String ?? ""
      let destination = obj["destination"] as? String ?? ""
      let marker = op.hasPrefix("done:") ? "✓" : op.hasPrefix("begin:") ? "⋯" : "•"
      let arrow = destination.isEmpty ? source : "\(source)  →  \(destination)"
      formatted.append("\(date)  \(marker) [\(op)]  \(arrow)")
    }
    return formatted.joined(separator: "\n")
  }
  @objc func showHistory(_ sender: Any?) {
    reloadHistoryWindow(bringToFront: true)
  }
  @objc private func refreshHistoryWindow(_ sender: Any?) {
    reloadHistoryWindow(bringToFront: false)
  }
  @objc private func changeHistoryMode(_ sender: NSSegmentedControl) {
    historyTextView?.string = Self.formatHistoryText(historyRawText, rawMode: sender.selectedSegment == 1)
  }
  private func reloadHistoryWindow(bringToFront: Bool) {
    historyTask?.cancel()
    let path = StateStore.shared.directory.appendingPathComponent("operations.jsonl")
    historyTask = Task { [weak self] in
      let raw = await Task.detached(priority: .utility) {
        (try? String(contentsOf: path, encoding: .utf8)) ?? ""
      }.value
      guard let self, !Task.isCancelled else { return }
      historyRawText = raw
      if historyWindow == nil {
        let win = NSWindow(
          contentRect: NSRect(x: 0, y: 0, width: 840, height: 500),
          styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        win.title = L("Cove — 操作履歴")
        win.minSize = NSSize(width: 520, height: 320)
        win.isReleasedWhenClosed = false
        let root = NSView()
        let mode = NSSegmentedControl(labels: [L("整形表示"), L("生ログ (JSONL)")], trackingMode: .selectOne,
          target: self, action: #selector(changeHistoryMode(_:)))
        mode.selectedSegment = 0
        mode.controlSize = .small
        let refresh = symbolButton("arrow.clockwise", L("再読み込み"), target: self, action: #selector(refreshHistoryWindow(_:)))
        refresh.isBordered = false
        let bar = horizontal([mode, NSView(), refresh], spacing: 8)
        bar.translatesAutoresizingMaskIntoConstraints = false
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 820, height: 450))
        view.isEditable = false
        view.isSelectable = true
        view.font = .monospacedSystemFont(ofSize: 11.5, weight: .regular)
        view.textContainerInset = NSSize(width: 12, height: 10)
        view.autoresizingMask = [.width]
        view.isVerticallyResizable = true
        view.textContainer?.widthTracksTextView = true
        scroll.documentView = view
        root.addSubview(bar)
        root.addSubview(scroll)
        NSLayoutConstraint.activate([
          bar.topAnchor.constraint(equalTo: root.topAnchor, constant: 8),
          bar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
          bar.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
          bar.heightAnchor.constraint(equalToConstant: 28),
          scroll.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 4),
          scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
          scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
          scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        win.contentView = root
        win.center()
        historyWindow = win
        historyTextView = view
        historyModeControl = mode
      }
      let rawMode = historyModeControl?.selectedSegment == 1
      historyTextView?.string = Self.formatHistoryText(raw, rawMode: rawMode)
      if bringToFront { historyWindow?.makeKeyAndOrderFront(nil) }
    }
  }
  @objc func quickLook(_ sender: Any?) {
    if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible {
      panel.orderOut(nil)
      updateToolbar()
      return
    }
    let urls = activePane.selection.map(\.url)
    guard !urls.isEmpty else { return }
    if urls.contains(where: { IPhoneBrowser.shared.isManaged($0) }) {
      Task { @MainActor [weak self] in
        guard let self else { return }
        do {
          try await self.materializeIPhoneFiles(urls)
          self.presentQuickLook(urls)
        } catch {
          self.showError(error)
        }
      }
      return
    }
    presentQuickLook(urls)
  }
  private func presentQuickLook(_ urls: [URL]) {
    previewURLs = urls
    guard !previewURLs.isEmpty, let panel = QLPreviewPanel.shared() else { return }
    panel.updateController()
    panel.makeKeyAndOrderFront(nil)
    panel.reloadData()
    updateToolbar()
  }
  func materializeIPhoneFiles(_ urls: [URL]) async throws {
    let managed = urls.filter { IPhoneBrowser.shared.isManaged($0) }
    guard !managed.isEmpty else { return }
    status(L("iPhoneから読み込み中…"))
    try await Task.detached(priority: .userInitiated) {
      for url in managed {
        try Task.checkCancellation()
        try IPhoneBrowser.shared.materialize(url)
      }
    }.value
  }
  override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
  nonisolated override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
    MainActor.assumeIsolated {
      panel.dataSource = self
      panel.delegate = self
      panel.reloadData()
    }
  }
  nonisolated override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
    MainActor.assumeIsolated {
      panel.dataSource = nil
      panel.delegate = nil
      updateToolbar()
    }
  }
  func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { previewURLs.count }
  func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
    previewURLs.indices.contains(index) ? previewURLs[index] as NSURL : nil
  }
  func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
    guard let event, event.type == .keyDown,
          event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
          [123, 124, 125, 126].contains(event.keyCode) else { return false }
    activePane.fileView.keyDown(with: event)
    return true
  }
  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    let a = item.action
    let mainWindowKey = window?.isKeyWindow == true && window?.attachedSheet == nil
    let editingText = NSApp.keyWindow?.firstResponder is NSTextView
    if a == #selector(closeTab(_:)) {
      if let keyWindow = NSApp.keyWindow, keyWindow !== window {
        return keyWindow.styleMask.contains(.closable)
      }
      return window?.isVisible == true
    }
    if a == #selector(showHistory(_:)) { return true }
    if a == #selector(setAppearance(_:)) {
      let names: [NSAppearance.Name?] = [nil, .aqua, .darkAqua]
      if names.indices.contains(item.tag) {
        item.state = StateStore.shared.state.appearance == names[item.tag]?.rawValue ? .on : .off
      }
      return true
    }
    if a == #selector(selectPane(_:)) {
      item.state = item.tag == activeIndex ? .on : .off
      return mainWindowKey && layout.visibleIndices.contains(item.tag)
    }
    if a == #selector(switchPane(_:)) { return mainWindowKey && dualPane }
    if a == #selector(back(_:)) { return mainWindowKey && activePane.canGoBack }
    if a == #selector(forward(_:)) { return mainWindowKey && activePane.canGoForward }
    if a == #selector(focusPath(_:)) || a == #selector(focusSearch(_:)) { return mainWindowKey }
    if a == #selector(parentFolder(_:)) { return mainWindowKey && !editingText && activePane.canGoUp }
    if a == #selector(breadcrumbLeft(_:)) { return mainWindowKey && !editingText && activePane.canBreadcrumbLeft }
    if a == #selector(breadcrumbRight(_:)) { return mainWindowKey && !editingText && activePane.canBreadcrumbRight }
    if a == #selector(openSelected(_:)) { return mainWindowKey && !editingText && !activePane.selection.isEmpty }
    if a == #selector(quickLook(_:)) {
      let panelOpen = QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared()?.isVisible == true
      return !editingText && (panelOpen || (mainWindowKey && !activePane.selection.isEmpty))
    }
    if a == #selector(restoreTab(_:)) { return mainWindowKey && !activePane.closedTabs.isEmpty }
    if a == #selector(selectPreviousTab(_:)) || a == #selector(selectNextTab(_:)) {
      return mainWindowKey && activePane.tabs.count > 1
    }
    if a == #selector(chooseFavoriteFolders(_:)) { return mainWindowKey }
    if a == #selector(addFavorite(_:)) {
      item.state = !activePane.isVirtualLocation
        && StateStore.shared.state.favorites.contains(activePane.url.standardizedFileURL.path) ? .on : .off
      return mainWindowKey && !activePane.isVirtualLocation
    }
    if a == #selector(showCardIngest(_:)) { return mainWindowKey && !busy }
    if a == #selector(newFolder(_:)) {
      return mainWindowKey && !busy && !activePane.isVirtualLocation && !activePane.isIPhoneLocation
    }
    if a == #selector(newTag(_:)) { return mainWindowKey }
    if a == #selector(setTagFilterFromMenu(_:)) {
      guard let raw = item.representedObject as? String,
            let filter = TagFilter(storageValue: raw) else { return false }
      if case .tag(let id) = filter, TagStore.shared.tag(id: id) == nil { return false }
      item.state = activePane.tagFilter == filter ? .on : .off
      return mainWindowKey
    }
    if a == #selector(openTrash(_:)) || a == #selector(openTrashInFinder(_:)) { return mainWindowKey }
    if a == #selector(emptyTrash(_:)) { return mainWindowKey && !busy && !editingText }
    if a == #selector(putBackSelected(_:)) {
      return mainWindowKey && !busy && activePane.isShowingTrash && activePane.canPutBackSelection
    }
    if a == #selector(restoreSelectedToOtherPane(_:)) {
      return mainWindowKey && !busy && activePane.isShowingTrash
        && dualPane && otherPane?.isVirtualLocation == false && otherPane?.isIPhoneLocation == false
        && !activePane.selection.isEmpty
    }
    if a == #selector(restoreSelectedToFolder(_:)) {
      return mainWindowKey && !busy && activePane.isShowingTrash && !activePane.selection.isEmpty
    }
    if a == #selector(showGetInfo(_:)) { return mainWindowKey && !getInfoTargets().urls.isEmpty }
    if a == #selector(showCurrentVolumeInfo(_:)) { return mainWindowKey && !activePane.isShowingTag }
    if a == #selector(ejectSelectedVolume(_:)) {
      if let target = ejectTargetVolume() {
        item.title = L("「%@」を取り出す", target.name)
        return mainWindowKey && canEjectVolume(target.url)
      }
      item.title = L("ボリュームを取り出す")
      return false
    }
    if a == #selector(showStatistics(_:)) {
      return mainWindowKey && !activePane.isVirtualLocation && !activePane.isIPhoneLocation
    }
    if a == #selector(undo(_:)) || a == #selector(undoOperation(_:)) { return mainWindowKey && !busy && canUndo }
    if a == #selector(pasteFiles(_:)) || a == #selector(pasteAndMove(_:)) {
      return mainWindowKey && !busy && !activePane.isVirtualLocation && !activePane.isIPhoneLocation
        && hasPasteboardFileURLs
    }
    if a == #selector(trashSelectedImmediately(_:)) {
      let selection = activePane.selection
      return mainWindowKey && !busy && !activePane.isShowingTrash && !activePane.selectionIsOnIPhone
        && !selection.isEmpty
        && !selection.contains(where: { DirectoryService.isPathInTrash($0.url) })
        && window?.firstResponder === activePane.fileView
    }
    if a == #selector(trashSelected(_:)) {
      let selection = activePane.selection
      return mainWindowKey && !busy && !activePane.isShowingTrash && !activePane.selectionIsOnIPhone
        && !selection.isEmpty
        && !selection.contains(where: { DirectoryService.isPathInTrash($0.url) })
    }
    if a == #selector(copyPaths(_:)) {
      return mainWindowKey && (!activePane.selection.isEmpty || !activePane.isVirtualLocation)
    }
    if a == #selector(toggleColumns(_:)) { item.state = layout.hasColumns ? .on : .off; return mainWindowKey && !busy }
    if a == #selector(toggleRows(_:)) { item.state = layout.hasRows ? .on : .off; return mainWindowKey && !busy }
    if a == #selector(showFourPanes(_:)) { item.state = layout == .grid ? .on : .off; return mainWindowKey && !busy }
    if a == #selector(toggleOrientation(_:)) { return mainWindowKey && !busy && layout.paneCount == 2 }
    if a == #selector(saveWorkspace(_:)) || a == #selector(openWorkspace(_:))
      || a == #selector(renameWorkspace(_:)) || a == #selector(deleteWorkspace(_:)) { return mainWindowKey && !busy }
    if a == #selector(saveCurrentPanesAsPreset(_:)) || a == #selector(createNewPreset(_:))
      || a == #selector(openPresetFromMenu(_:)) || a == #selector(openPresetInNewTabsFromMenu(_:))
      || a == #selector(editPresetFromMenu(_:)) || a == #selector(updatePresetFromCurrentPanesMenu(_:))
      || a == #selector(deletePresetFromMenu(_:))
    {
      return mainWindowKey && !busy
    }
    if a == #selector(restorePreviousWorkspace(_:)) { return mainWindowKey && !busy && previousWorkspace != nil }
    if a == #selector(showList(_:)) { item.state = activePane.viewMode == .list ? .on : .off; return mainWindowKey }
    if a == #selector(showTiles(_:)) { item.state = activePane.viewMode == .tiles ? .on : .off; return mainWindowKey }
    if a == #selector(showDateColumns(_:)) {
      let modifiedShown = activePane.table.tableColumn(withIdentifier: .init("modified"))?.isHidden == false
      let createdShown = activePane.table.tableColumn(withIdentifier: .init("created"))?.isHidden == false
      item.state = activePane.viewMode == .list && modifiedShown && createdShown ? .on : .off
      return mainWindowKey
    }
    if a == #selector(toggleFolderSizes(_:)) {
      item.state = StateStore.shared.state.showsFolderSizes ? .on : .off
      return mainWindowKey
    }
    if a == #selector(toggleCopyVerification(_:)) {
      item.state = StateStore.shared.state.verifiesCopies ? .on : .off
      return mainWindowKey
    }
    if a == #selector(toggleColumn(_:)) {
      guard let id = item.representedObject as? String,
            let column = activePane.table.tableColumn(withIdentifier: .init(id)) else { return false }
      item.state = column.isHidden ? .off : .on
      return mainWindowKey && id != "name" && activePane.viewMode == .list
    }
    if a == #selector(sortByColumn(_:)) {
      guard let id = item.representedObject as? String else { return false }
      item.state = activePane.currentSortKey == id ? .on : .off
      return mainWindowKey
    }
    if a == #selector(setSortOrder(_:)) {
      item.state = (activePane.currentSortAscending ? 1 : 0) == item.tag ? .on : .off
      return mainWindowKey
    }
    if a == #selector(increaseDisplaySize(_:)) { return mainWindowKey && activePane.density < 38 }
    if a == #selector(decreaseDisplaySize(_:)) { return mainWindowKey && activePane.density > 24 }
    if a == #selector(setDensity(_:)) {
      item.state = Int(activePane.density) == item.tag ? .on : .off
      return mainWindowKey
    }
    if a == #selector(toggleHidden(_:)) { item.state = activePane.showHidden ? .on : .off; return mainWindowKey }
    if a == #selector(togglePanes(_:)) { item.state = dualPane ? .on : .off; return mainWindowKey && !busy }
    if a == #selector(toggleSidebar(_:)) { item.state = rootSplit.splitViewItems[0].isCollapsed ? .off : .on; return mainWindowKey }
    if a == #selector(toggleInspector(_:)) { item.state = inspectorItem.isCollapsed ? .off : .on; return mainWindowKey }
    let mutations: [Selector] = [
      #selector(newFolder(_:)), #selector(renameSelected(_:)), #selector(trashSelected(_:)),
      #selector(duplicateSelected(_:)), #selector(pasteFiles(_:)), #selector(undoOperation(_:)),
      #selector(copyToOther(_:)), #selector(moveToOther(_:)), #selector(pasteAndMove(_:)),
    ]
    if let a, mutations.contains(a), busy { return false }
    if a == #selector(copyToOther(_:)) || a == #selector(moveToOther(_:)) {
      if let otherPane {
        item.title = a == #selector(copyToOther(_:)) ? L("ペイン%@へコピー", String(otherPane.number))
          : L("ペイン%@へ移動…", String(otherPane.number))
      }
      if a == #selector(moveToOther(_:)),
         activePane.isShowingTrash || activePane.selectionIsOnIPhone
         || activePane.selection.contains(where: { DirectoryService.isPathInTrash($0.url) })
      {
        return false
      }
      return mainWindowKey && dualPane && otherPane?.isVirtualLocation == false
        && otherPane?.isIPhoneLocation == false && !activePane.selection.isEmpty
    }
    if a == #selector(renameSelected(_:)) {
      return mainWindowKey && !activePane.isShowingTrash && !activePane.selectionIsOnIPhone
        && activePane.selection.count == 1
        && !DirectoryService.isPathInTrash(activePane.selection[0].url)
    }
    if a == #selector(duplicateSelected(_:)) {
      let selection = activePane.selection
      return mainWindowKey && !activePane.isShowingTrash && !activePane.selectionIsOnIPhone
        && !selection.isEmpty
        && !selection.contains(where: { DirectoryService.isPathInTrash($0.url) })
    }
    if a == #selector(openSelectedWithApp(_:)) {
      guard mainWindowKey, !activePane.selection.isEmpty, let path = item.representedObject as? String else { return false }
      return OpenWithHelper.appExists(at: path)
    }
    if a == #selector(shareSelected(_:)) {
      return mainWindowKey && !shareableSelectionURLs.isEmpty
    }
    if a == #selector(shareSelectedViaAirDrop(_:)) {
      return mainWindowKey && ShareServiceResolver.canPerformAirDrop(for: shareableSelectionURLs)
    }
    if a == #selector(performSharingServiceFromMenu(_:)) {
      guard mainWindowKey, let payload = item.representedObject as? ShareMenuActionPayload else { return false }
      return !payload.urls.isEmpty
    }
    let selectionActions: [Selector] = [
      #selector(trashSelected(_:)), #selector(duplicateSelected(_:)), #selector(openSelected(_:)),
      #selector(openWith(_:)), #selector(quickLook(_:)), #selector(copyFiles(_:)),
      #selector(showTagPicker(_:)),
      #selector(toggleTagOnSelection(_:)), #selector(createTagAndAssignToSelection(_:)),
      #selector(removeAllTagsFromSelection(_:)),
    ]
    if let a, selectionActions.contains(a) { return mainWindowKey && !activePane.selection.isEmpty }
    return mainWindowKey
  }
  func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
    let id = item.itemIdentifier.rawValue
    let panelOpen = QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared()?.isVisible == true
    let enabled: Bool
    switch id {
    case "ingest": enabled = !busy && window?.attachedSheet == nil
    case "folder": enabled = !busy && !activePane.isVirtualLocation && !activePane.isIPhoneLocation
    case "favorite": enabled = !activePane.isVirtualLocation
    case "panes", "rows": enabled = !busy
    case "transfer":
      enabled = !busy && dualPane && otherPane?.isVirtualLocation == false
        && otherPane?.isIPhoneLocation == false && !activePane.selection.isEmpty
    case "share": enabled = !shareableSelectionURLs.isEmpty
    case "preview": enabled = !activePane.selection.isEmpty || panelOpen
    default: enabled = true
    }
    if let button = item.view as? ToolbarIconButton {
      button.isEnabled = enabled
      let selected: Bool
      switch id {
      case "sidebar": selected = !rootSplit.splitViewItems[0].isCollapsed
      case "favorite":
        selected = !activePane.isVirtualLocation
          && StateStore.shared.state.favorites.contains(activePane.url.standardizedFileURL.path)
      case "panes": selected = layout.hasColumns
      case "rows": selected = layout.hasRows
      case "inspector": selected = !inspectorItem.isCollapsed
      default: selected = false
      }
      button.state = selected ? .on : .off
      if id == "favorite" {
        let img = NSImage(systemSymbolName: selected ? "star.fill" : "star", accessibilityDescription: L("お気に入り"))
        img?.isTemplate = true
        button.image = img
        button.contentTintColor = selected ? .controlAccentColor : .secondaryLabelColor
      } else {
        button.contentTintColor = selected ? .labelColor : .secondaryLabelColor
      }
      if id == "transfer" {
        button.toolTip = otherPane.map { L("ペイン%@へコピー", String($0.number)) + " · F5" }
          ?? L("対向ペインへコピー F5")
      }
    }
    return enabled
  }
  func updateToolbar() {
    for pane in panes where pane.isViewLoaded { pane.updateActionButtons() }
    sidebar.updateEjectControls()
    for item in window?.toolbar?.items ?? [] {
      item.isEnabled = validateToolbarItem(item)
    }
  }
  func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
    toolbarDefaultItemIdentifiers(toolbar)
  }
  func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
    [
      .init("sidebar"), .space, .init("ingest"), .init("folder"), .init("favorite"), .flexibleSpace,
      .init("preview"), .init("share"), .init("transfer"), .space, .init("panes"), .init("rows"),
      .init("inspector"),
    ]
  }
  func toolbar(
    _ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
    willBeInsertedIntoToolbar flag: Bool
  ) -> NSToolbarItem? {
    let definitions: [String: (String, String, String, Selector, Bool)] = [
      "ingest": (L("カード取り込み"), "sdcard", L("カード取り込み…"), #selector(showCardIngest(_:)), false),
      "sidebar": (L("サイドバー"), "sidebar.left", L("サイドバー ⌥⌘S"), #selector(toggleSidebar(_:)), true),
      "folder": (L("新規フォルダ"), "folder.badge.plus", L("新規フォルダ ⇧⌘N"), #selector(newFolder(_:)), false),
      "favorite": (L("お気に入り"), "star", L("お気に入りに追加／解除 ⇧⌘D"), #selector(addFavorite(_:)), true),
      "share": (L("共有"), "square.and.arrow.up", L("選択項目を共有"), #selector(shareSelected(_:)), false),
      "transfer": (L("対向ペインへコピー"), "square.on.square", L("対向ペインへコピー F5"), #selector(copyToOther(_:)), false),
      "preview": ("Quick Look", "viewfinder", "Quick Look · Space", #selector(quickLook(_:)), false),
      "panes": (L("左右に分割"), "rectangle.split.2x1", L("左右に分割"), #selector(toggleColumns(_:)), true),
      "rows": (L("上下に分割"), "rectangle.split.1x2", L("上下に分割"), #selector(toggleRows(_:)), true),
      "inspector": (L("情報パネル"), "info.circle", L("情報パネル ⌥⌘I"), #selector(toggleInspector(_:)), true),
    ]
    guard let (label, symbol, help, action, toggles) = definitions[id.rawValue] else { return nil }
    let item = NSToolbarItem(itemIdentifier: id)
    item.label = label
    item.paletteLabel = label
    item.toolTip = help
    item.view = ToolbarIconButton(symbol: symbol, label: label, help: help,
      target: self, action: action, toggles: toggles)
    item.target = self
    item.action = action
    item.isEnabled = validateToolbarItem(item)
    return item
  }
}

@MainActor private final class PreselectingTextField: NSTextField {
  var initialSelection: NSRange?
  override func becomeFirstResponder() -> Bool {
    let ok = super.becomeFirstResponder()
    if ok, let range = initialSelection, let editor = currentEditor() {
      initialSelection = nil
      editor.selectedRange = range
    }
    return ok
  }
}
