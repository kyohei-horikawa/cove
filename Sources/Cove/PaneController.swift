import AppKit
import CoveCore
import os

enum PaneTarget: Equatable {
  case folder(URL)
  case tag(UUID)
  case trash
}

enum BreadcrumbTrail {
  static func normalize(_ url: URL) -> URL {
    URL(fileURLWithPath: url.standardizedFileURL.path)
  }
  static func isAncestor(_ ancestor: URL, of descendant: URL) -> Bool {
    let a = normalize(ancestor).pathComponents
    let d = normalize(descendant).pathComponents
    return a.count <= d.count && Array(d.prefix(a.count)) == a
  }
  static func nextSegment(from current: URL, along trail: URL) -> URL? {
    let cur = normalize(current)
    let c = cur.pathComponents
    let t = normalize(trail).pathComponents
    guard c.count < t.count, Array(t.prefix(c.count)) == c else { return nil }
    return normalize(cur.appendingPathComponent(t[c.count]))
  }
}

@MainActor final class BrowserTab {
  var history: [PaneTarget]
  var index: Int = 0
  var target: PaneTarget { history[index] }
  var lastFolderURL: URL
  var url: URL {
    if case .folder(let u) = target { return u }
    return lastFolderURL
  }
  var activeTagID: UUID? {
    if case .tag(let id) = target { return id }
    return nil
  }
  var isTag: Bool { activeTagID != nil }
  var isTrash: Bool { if case .trash = target { return true }; return false }
  var isVirtual: Bool { isTag || isTrash }
  var breadcrumbTrail: URL
  var tagTrail: UUID?

  init(url: URL) {
    let normalized = BreadcrumbTrail.normalize(url)
    history = [.folder(normalized)]
    lastFolderURL = normalized
    breadcrumbTrail = normalized
    tagTrail = nil
  }

  init(tagID: UUID, fallbackFolder: URL) {
    let normalized = BreadcrumbTrail.normalize(fallbackFolder)
    history = [.tag(tagID)]
    lastFolderURL = normalized
    breadcrumbTrail = normalized
    tagTrail = tagID
  }

  init(trashWithFallbackFolder fallbackFolder: URL) {
    let normalized = BreadcrumbTrail.normalize(fallbackFolder)
    history = [.trash]
    lastFolderURL = normalized
    breadcrumbTrail = normalized
    tagTrail = nil
  }

  var displayName: String {
    switch target {
    case .folder(let u):
      if let title = IPhoneBrowser.shared.displayTitle(for: u) { return title }
      return u.lastPathComponent.isEmpty ? "/" : u.lastPathComponent
    case .tag(let id): return TagStore.shared.tag(id: id)?.name ?? L("タグ")
    case .trash: return L("ゴミ箱")
    }
  }

  var displayPath: String {
    switch target {
    case .folder(let u): return u.path
    case .tag(let id): return TagStore.shared.fullPathName(of: id)
    case .trash: return DirectoryService.homeTrashURL().path
    }
  }

  func navigate(_ url: URL) {
    let next = BreadcrumbTrail.normalize(url)
    if case .folder(let current) = target, current.path == next.path { return }
    history = Array(history.prefix(index + 1))
    history.append(.folder(next))
    index += 1
    lastFolderURL = next
    syncBreadcrumbTrail()
  }

  func navigateTag(_ id: UUID) {
    if case .tag(let current) = target, current == id { return }
    history = Array(history.prefix(index + 1))
    history.append(.tag(id))
    index += 1
    syncBreadcrumbTrail()
  }

  func navigateTrash() {
    if case .trash = target { return }
    history = Array(history.prefix(index + 1))
    history.append(.trash)
    index += 1
    syncBreadcrumbTrail()
  }

  func syncBreadcrumbTrail() {
    switch target {
    case .folder(let current):
      lastFolderURL = current
      if !BreadcrumbTrail.isAncestor(current, of: breadcrumbTrail) {
        breadcrumbTrail = BreadcrumbTrail.normalize(current)
      }
      tagTrail = nil
    case .tag(let id):
      if let trail = tagTrail,
         TagStore.shared.lineage(of: trail).contains(where: { $0.id == id }) {
        return
      }
      tagTrail = id
    case .trash:
      tagTrail = nil
    }
  }

  /// Remove deleted tag IDs from history and trail so Back/Forward and inactive tabs stay valid.
  @discardableResult
  func pruneDeletedTags(using store: TagStore) -> Bool {
    let beforeTarget = target
    var pruned: [PaneTarget] = []
    var newIndex = 0
    for (i, item) in history.enumerated() {
      let keep: Bool
      switch item {
      case .folder, .trash: keep = true
      case .tag(let id): keep = store.tag(id: id) != nil
      }
      if keep {
        if i <= index { newIndex = pruned.count }
        pruned.append(item)
      }
    }
    if pruned.isEmpty {
      pruned = [.folder(lastFolderURL)]
      newIndex = 0
    }
    history = pruned
    index = min(newIndex, history.count - 1)
    if let trail = tagTrail, store.tag(id: trail) == nil {
      tagTrail = activeTagID
    }
    syncBreadcrumbTrail()
    return target != beforeTarget
  }
}
@MainActor
final class PaneController: NSViewController, NSTableViewDataSource, NSTableViewDelegate,
  NSSearchFieldDelegate, NSTextFieldDelegate, NSPathControlDelegate, NSMenuItemValidation
{
  weak var owner: BrowserWindowController?
  let number: Int
  var tabs: [BrowserTab]
  var tabIndex: Int
  var closedTabs: [PaneTarget] = []
  var showHidden: Bool
  var viewMode: BrowserViewMode
  var kindFilter: FileKindFilter
  var tagFilter: TagFilter
  private var initialDisplay: SavedPane?
  var restoringSelection = false
  private var pendingSessionSelection: Set<URL>?
  private struct ExcludedSelectionFallback {
    let previousRowURLs: [URL]
    let anchorIndex: Int
    let restoreFocus: Bool
  }
  private var pendingExcludedSelectionFallback: ExcludedSelectionFallback?
  var fileView: NSView { viewMode == .list ? table : grid }
  var target: PaneTarget { tabs[tabIndex].target }
  var url: URL { tabs[tabIndex].url }
  var activeTagID: UUID? { tabs[tabIndex].activeTagID }
  var isShowingTag: Bool { activeTagID != nil }
  var isShowingTrash: Bool { tabs[tabIndex].isTrash }
  var isVirtualLocation: Bool { isShowingTag || isShowingTrash }
  var isIPhoneLocation: Bool { IPhoneBrowser.shared.isManaged(url) }
  var selectionIsOnIPhone: Bool {
    isIPhoneLocation || selection.contains { IPhoneBrowser.shared.isManaged($0.url) }
  }
  var tabDisplayTitle: String { tabs[tabIndex].displayName }
  var canGoBack: Bool { tabs[tabIndex].index > 0 }
  var canGoForward: Bool { tabs[tabIndex].index + 1 < tabs[tabIndex].history.count }
  var canGoUp: Bool {
    switch target {
    case .folder(let u):
      return u.standardizedFileURL.path != "/" && !IPhoneBrowser.shared.isDeviceRoot(u)
    case .tag(let id): return TagStore.shared.tag(id: id)?.parentID != nil
    case .trash: return false
    }
  }
  var canBreadcrumbLeft: Bool { canGoUp }
  var canBreadcrumbRight: Bool {
    switch target {
    case .folder(let u):
      return BreadcrumbTrail.nextSegment(from: u, along: tabs[tabIndex].breadcrumbTrail) != nil
        || (selection.count == 1 && selection[0].isDirectory)
    case .tag(let id):
      return nextTagInTrail(from: id) != nil || (selection.count == 1 && selection[0].isDirectory)
    case .trash:
      return selection.count == 1 && selection[0].isDirectory
    }
  }
  private var missingTaggedCount = 0
  private var loadedTagPaths: [String] = []
  private var trashInaccessibleCount = 0
  private(set) var trashPermissionDenied = false
  private var trashHasItems = false
  private var updatingSortDescriptors = false
  var currentSortKey: String { table.sortDescriptors.first?.key ?? "name" }
  var currentSortAscending: Bool { table.sortDescriptors.first?.ascending ?? true }
  var selection: [FileEntry] {
    let indices = viewMode == .list ? Array(table.selectedRowIndexes) : grid.selectionIndexPaths.map(\.item).sorted()
    return indices.compactMap { rows.indices.contains($0) ? rows[$0] : nil }
  }
  var topLevelSelection: [FileEntry] {
    let selected = selection
    guard !rowDepths.isEmpty else { return selected }
    let selectedFolders = Set(selected.filter(\.isDirectory).map { $0.url.path })
    guard !selectedFolders.isEmpty else { return selected }
    return selected.filter { entry in
      let depth = rowDepths[entry.url] ?? 0
      var parent = entry.url
      for _ in 0..<depth {
        parent.deleteLastPathComponent()
        if selectedFolders.contains(parent.path) { return false }
      }
      return true
    }
  }
  var trashSelectionURLs: [URL] {
    // Moving a selected parent to Trash already moves any selected rows below it.
    topLevelSelection.map(\.url)
  }
  var allEntries: [FileEntry] = []
  var rows: [FileEntry] = []
  private let watchedChildFolders = OSAllocatedUnfairLock(initialState: Set<String>())
  private var expandedFolders: Set<URL> = [] {
    didSet {
      guard oldValue != expandedFolders else { return }
      let root = url.standardizedFileURL.path
      let prefix = root == "/" ? "/" : root + "/"
      let relative = Set(expandedFolders.compactMap { folder in
        folder.path.hasPrefix(prefix) ? String(folder.path.dropFirst(prefix.count)) : nil
      })
      watchedChildFolders.withLock { $0 = relative }
    }
  }
  private var childListings: [URL: InlineFolderListing] = [:]
  private var rowDepths: [URL: Int] = [:]
  private var inlineFilterCounts: (matches: Int, total: Int)?
  private var pendingTagFilterRefresh = false
  private var requestedDisclosure: URL?
  private var showsFolderDisclosure: Bool {
    viewMode == .list && !isVirtualLocation && search.stringValue.isEmpty
  }
  var revision = 0
  var filterRevision = 0
  private var listingLoading = false
  var isListingLoading: Bool { listingLoading }
  private var backgroundRefreshing = false
  private var snapshotFolder: URL?
  private var snapshotShowHidden = false
  private var pendingWatchRefresh = false
  private var watchRefreshTask: Task<Void, Never>?
  private(set) var density = 30.0
  let table = FileTable()
  let grid = FileGrid()
  let contentScroll = NSScrollView()
  let viewModeControl = NSSegmentedControl()
  let tagFilterControl = NSPopUpButton(frame: .zero, pullsDown: false)
  let kindFilterControl = NSPopUpButton(frame: .zero, pullsDown: false)
  let pathField = NSTextField()
  let search = NSSearchField()
  let breadcrumb = PanePathControl()
  private var breadcrumbTagIDs: [UUID] = []
  let footer = PaneChromeLabel(labelWithString: L("読み込み中…"))
  let emptyOverlay = NSStackView()
  let emptyIcon = NSImageView()
  let emptyLabel = NSTextField(labelWithString: "")
  let clearFilterButton = NSButton(title: L("フィルターを解除"), target: nil, action: nil)
  let trashActionRow = NSStackView()
  let trashBar = PaneFooterView()
  let footerRow = PaneFooterView()
  let trashBannerLabel = PaneChromeLabel(labelWithString: "")
  let restoreTrashButton = NSButton(title: L("元の場所に戻す"), target: nil, action: nil)
  let emptyTrashButton = NSButton(title: L("ゴミ箱を空にする…"), target: nil, action: nil)
  private var trashContextSeparators: [NSMenuItem] = []
  private var trashPutBackDestinations: [String: URL] = [:]
  private var trashPutBackTask: Task<Void, Never>?
  private var trashPutBackRevision = 0
  var canPutBackSelection: Bool {
    guard isShowingTrash, !trashPermissionDenied, !selection.isEmpty else { return false }
    return selection.allSatisfy { trashPutBackDestinations[$0.url.standardizedFileURL.path] != nil }
  }
  let activity = NSProgressIndicator()
  let tabBar = NSStackView()
  let header = PaneHeaderView()
  let location = NSView()
  let tabScroll = NSScrollView()
  private var isActive = false
  private var revealSelectedTab = false
  private var searchButton: NSButton!
  private var copyPathButton: NSButton!
  private var newFolderButton: NSButton?
  private var terminalButton: NSButton?
  private var locationMode: LocationMode = .breadcrumb
  private enum LocationMode { case breadcrumb, path, search }
  private let monitor = PaneFolderMonitor()
  private var monitorTask: Task<Void, Never>?
  private var loadTask: Task<Void, Never>?
  private var searchTask: Task<Void, Never>?
  private var pathCompletionTask: Task<Void, Never>?
  private var pathCompletions: (values: [String], index: Int, lastValue: String)?
  private var folderSizeResolved: [String: (modified: Date?, result: FolderSizeResult?)] = [:]
  private var folderSizePending: Set<String> = []
  private var folderSizeTask: Task<Void, Never>?
  private var folderSizeRevision = 0
  var folderSizeResults: [String: FolderSizeResult] {
    folderSizeResolved.compactMapValues(\.result)
  }
  private lazy var openWithMenuDelegate = OpenWithMenuDelegate(pane: self)
  private lazy var tagMenuDelegate = TagAssignmentMenuDelegate(pane: self)
  private lazy var tagFilterMenuDelegate = TagFilterMenuDelegate(pane: self, popUpButton: tagFilterControl)
  private lazy var backgroundTagFilterMenuDelegate = TagFilterMenuDelegate(pane: self)
  private lazy var shareMenuDelegate = ShareMenuDelegate(pane: self)
  private let service = DirectoryService()
  private var backButton: NSButton!
  private var forwardButton: NSButton!
  private static func resolvedTagFilter(from raw: String?) -> TagFilter {
    guard let raw, let parsed = TagFilter(storageValue: raw) else { return .all }
    if case .tag(let id) = parsed, TagStore.shared.tag(id: id) == nil { return .all }
    return parsed
  }
  init(number: Int, saved: SavedPane?, initial: URL) {
    self.number = number
    initialDisplay = saved
    let paths = saved?.paths ?? []
    tabs =
      paths.isEmpty
      ? [BrowserTab(url: initial)] : paths.map { BrowserTab(url: URL(fileURLWithPath: $0)) }
    tabIndex = min(max(0, saved?.selectedTab ?? 0), tabs.count - 1)
    showHidden = saved?.showHidden ?? false
    viewMode = saved?.viewMode.flatMap(BrowserViewMode.init(rawValue:)) ?? .list
    kindFilter = saved?.kindFilter.flatMap(FileKindFilter.init(rawValue:)) ?? .all
    tagFilter = Self.resolvedTagFilter(from: saved?.tagFilter)
    super.init(nibName: nil, bundle: nil)
  }
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
  override func loadView() {
    view = NSView()
    header.translatesAutoresizingMaskIntoConstraints = false
    header.onFocusClick = { [weak self] in self?.focusPane() }
    breadcrumb.onEmptySpaceClick = { [weak self] in self?.focusPane() }
    trashBar.onFocusClick = { [weak self] in self?.focusPane() }
    footerRow.onFocusClick = { [weak self] in self?.focusPane() }
    tabBar.orientation = .horizontal
    tabBar.spacing = 4
    tabBar.alignment = .centerY
    tabBar.distribution = .fill
    tabBar.translatesAutoresizingMaskIntoConstraints = true
    let tabClip = PaneHeaderClipView()
    tabClip.drawsBackground = false
    tabScroll.contentView = tabClip
    tabScroll.drawsBackground = false
    tabScroll.hasHorizontalScroller = true
    tabScroll.horizontalScroller?.controlSize = .mini
    tabScroll.autohidesScrollers = true
    tabScroll.borderType = .noBorder
    tabScroll.documentView = tabBar
    tabScroll.setContentHuggingPriority(.init(1), for: .horizontal)
    header.setAccessibilityLabel(L("ペイン %@", String(number)))
    let addTab = symbolButton("plus", L("新規タブ ⌘T"), target: self, action: #selector(newTab))
    let tabMenu = symbolButton("chevron.down", L("タブの一覧"), target: self, action: #selector(showTabMenu(_:)))
    viewModeControl.segmentCount = 2
    viewModeControl.trackingMode = .selectOne
    viewModeControl.controlSize = .small
    viewModeControl.setImage(NSImage(systemSymbolName: "list.bullet", accessibilityDescription: L("リスト表示")), forSegment: 0)
    viewModeControl.setImage(NSImage(systemSymbolName: "square.grid.2x2", accessibilityDescription: L("タイル表示")), forSegment: 1)
    viewModeControl.setToolTip(L("リスト表示 ⌥⌘1"), forSegment: 0)
    viewModeControl.setToolTip(L("タイル表示 ⌥⌘2"), forSegment: 1)
    viewModeControl.setAccessibilityLabel(L("表示形式 ペイン%@", String(number)))
    viewModeControl.setContentHuggingPriority(.required, for: .horizontal)
    viewModeControl.target = self
    viewModeControl.action = #selector(changeViewMode(_:))
    viewModeControl.selectedSegment = viewMode == .list ? 0 : 1
    let tabsRow = horizontal([tabScroll, viewModeControl, addTab, tabMenu], spacing: 8)
    tabsRow.translatesAutoresizingMaskIntoConstraints = false
    backButton = symbolButton("chevron.left", L("戻る ⌘["), target: self, action: #selector(back))
    forwardButton = symbolButton("chevron.right", L("進む ⌘]"), target: self, action: #selector(forward))
    pathField.placeholderString = L("フォルダパスを入力 ⌘L")
    pathField.toolTip = L("Tabで補完、Shift＋Tabで前の候補")
    pathField.font = .systemFont(ofSize: 12)
    pathField.delegate = self
    pathField.target = self
    pathField.action = #selector(goPath)
    pathField.setAccessibilityLabel(L("フォルダパス ペイン%@", String(number)))
    search.placeholderString = L("このフォルダを検索")
    search.delegate = self
    search.sendsSearchStringImmediately = true
    search.setAccessibilityLabel(L("名前検索 ペイン%@", String(number)))
    breadcrumb.pathStyle = .standard
    breadcrumb.isEditable = false
    breadcrumb.delegate = self
    breadcrumb.clipsToBounds = true
    location.clipsToBounds = true
    breadcrumb.font = .systemFont(ofSize: 12)
    breadcrumb.focusRingType = .default
    breadcrumb.target = self
    breadcrumb.action = #selector(breadcrumbClicked)
    breadcrumb.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    breadcrumb.setAccessibilityLabel(L("フォルダの場所 ペイン%@", String(number)))
    for editor in [breadcrumb, pathField, search] {
      editor.translatesAutoresizingMaskIntoConstraints = false
      location.addSubview(editor)
      NSLayoutConstraint.activate([
        editor.leadingAnchor.constraint(equalTo: location.leadingAnchor),
        editor.trailingAnchor.constraint(equalTo: location.trailingAnchor),
        editor.centerYAnchor.constraint(equalTo: location.centerYAnchor),
      ])
    }
    pathField.isHidden = true
    search.isHidden = true
    location.setContentHuggingPriority(.init(1), for: .horizontal)
    searchButton = symbolButton("magnifyingglass", L("このフォルダを検索 ⌘F"), target: self, action: #selector(toggleSearch))
    copyPathButton = symbolButton("doc.on.doc", L("現在のフォルダパスをコピー"), target: self, action: #selector(copyFolderPath))
    copyPathButton.symbolConfiguration = .init(pointSize: 13, weight: .regular)
    copyPathButton.setAccessibilityLabel(L("フォルダパスをコピー ペイン%@", String(number)))
    let nav = horizontal([backButton, forwardButton, location, copyPathButton, searchButton], spacing: 4)
    nav.translatesAutoresizingMaskIntoConstraints = false
    header.addSubview(tabsRow)
    header.addSubview(nav)
    let scroll = contentScroll
    scroll.hasVerticalScroller = true
    scroll.hasHorizontalScroller = viewMode == .list
    scroll.autohidesScrollers = true
    scroll.borderType = .noBorder
    scroll.contentView.menu = makeBackgroundMenu()
    table.headerView = NSTableHeaderView()
    table.usesAlternatingRowBackgroundColors = true
    table.style = .inset
    table.rowHeight = 24
    table.intercellSpacing = NSSize(width: 12, height: 2)
    table.allowsMultipleSelection = true
    table.allowsEmptySelection = true
    table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
    table.allowsColumnReordering = true
    table.allowsColumnResizing = true
    for column in BrowserColumn.allCases {
      let id = column.rawValue
      let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
      c.title = column.title
      c.width = column.width
      c.minWidth = column == .name ? 160 : (column == .modified || column == .created ? 125 : 60)
      c.sortDescriptorPrototype = NSSortDescriptor(key: id, ascending: true)
      if column == .size { c.headerCell.alignment = .right }
      c.isHidden = ![BrowserColumn.name, .size].contains(column)
      table.addTableColumn(c)
    }
    table.headerView?.menu = makeColumnMenu()
    table.dataSource = self
    table.delegate = self
    table.target = self
    table.doubleAction = #selector(tableDoubleClicked)
    table.setAccessibilityLabel(L("ファイル一覧 ペイン%@", String(number)))
    table.activate = { [weak self] in if let self { self.owner?.activate(self) } }
    table.preview = { [weak self] in self?.owner?.quickLook(nil) }
    table.renameItem = { [weak self] in self?.owner?.renameSelected(nil) }
    table.openItem = { [weak self] in self?.openSelected() }
    table.navigateDisclosure = { [weak self] expand in self?.navigateDisclosure(expand: expand) ?? false }
    table.copyFiles = { [weak self] in self?.copyToPasteboard() }
    table.pasteFiles = { [weak self] in self?.owner?.pasteFiles(nil) }
    table.undoFiles = { [weak self] in self?.owner?.undoOperation(nil) }
    table.canCopy = { [weak self] in !(self?.selection.isEmpty ?? true) }
    table.canPaste = { [weak self] in
      self?.owner?.busy == false && self?.isVirtualLocation == false && self?.owner?.hasPasteboardFileURLs == true
    }
    table.canUndoFiles = { [weak self] in self?.owner?.busy == false && self?.owner?.canUndo == true }
    table.trashFiles = { [weak self] in self?.owner?.trashSelectedImmediately(nil) }
    table.parent = { [weak self] in self?.up() }
    table.breadcrumbLeft = { [weak self] in self?.breadcrumbLeft() }
    table.breadcrumbRight = { [weak self] in self?.breadcrumbRight() }
    table.cancelSearch = { [weak self] in self?.cancelActiveLocationEditing() ?? false }
    table.registerForDraggedTypes([.fileURL])
    table.setDraggingSourceOperationMask(.copy, forLocal: true)
    table.setDraggingSourceOperationMask(.copy, forLocal: false)
    table.menu = makeContextMenu()
    table.backgroundMenu = makeBackgroundMenu()
    configureGrid()
    if let initialDisplay {
      restoreDisplay(initialDisplay)
    } else {
      setSortDescriptorsQuietly([NSSortDescriptor(key: "name", ascending: true)])
    }
    initialDisplay = nil
    scroll.documentView = fileView
    footer.font = .systemFont(ofSize: 11)
    footer.textColor = .secondaryLabelColor
    footer.lineBreakMode = .byTruncatingMiddle
    activity.style = .spinning
    activity.controlSize = .small
    activity.isDisplayedWhenStopped = false
    tagFilterControl.menu?.autoenablesItems = false
    tagFilterControl.menu?.delegate = tagFilterMenuDelegate
    tagFilterControl.controlSize = .small
    (tagFilterControl.cell as? NSPopUpButtonCell)?.lineBreakMode = .byTruncatingTail
    tagFilterControl.setAccessibilityLabel(L("タグで絞り込み ペイン%@", String(number)))
    tagFilterControl.toolTip = L("タグで絞り込み")
    tagFilterControl.target = self
    tagFilterControl.action = #selector(changeTagFilter(_:))
    let tagPreferredWidth = tagFilterControl.widthAnchor.constraint(equalToConstant: 112)
    tagPreferredWidth.priority = .defaultHigh
    NSLayoutConstraint.activate([
      tagPreferredWidth,
      tagFilterControl.widthAnchor.constraint(greaterThanOrEqualToConstant: 78),
      tagFilterControl.widthAnchor.constraint(lessThanOrEqualToConstant: 128),
    ])
    syncTagFilterControl()
    for kind in FileKindFilter.allCases { kindFilterControl.addItem(withTitle: L(kind.title)) }
    // These are always-available choices, not commands requiring column validation.
    kindFilterControl.menu?.autoenablesItems = false
    kindFilterControl.selectItem(at: FileKindFilter.allCases.firstIndex(of: kindFilter) ?? 0)
    kindFilterControl.contentTintColor = kindFilter == .all ? nil : .controlAccentColor
    kindFilterControl.controlSize = .small
    kindFilterControl.setAccessibilityLabel(L("種類で絞り込み ペイン%@", String(number)))
    kindFilterControl.toolTip = L("ファイルの種類で絞り込み")
    kindFilterControl.target = self
    kindFilterControl.action = #selector(changeKindFilter(_:))
    let kindPreferredWidth = kindFilterControl.widthAnchor.constraint(equalToConstant: 96)
    kindPreferredWidth.priority = .defaultHigh
    NSLayoutConstraint.activate([
      kindPreferredWidth,
      kindFilterControl.widthAnchor.constraint(greaterThanOrEqualToConstant: 72),
      kindFilterControl.widthAnchor.constraint(lessThanOrEqualToConstant: 100),
    ])
    let createFolder = symbolButton("folder.badge.plus", L("新規フォルダ"), target: self,
      action: #selector(newFolderHere(_:)))
    createFolder.setAccessibilityLabel(L("新規フォルダ ペイン%@", String(number)))
    newFolderButton = createFolder
    let terminal = symbolButton("terminal", L("現在のフォルダをGhosttyで開く"), target: self,
      action: #selector(openCurrentFolderInGhostty(_:)))
    terminal.setAccessibilityLabel(L("Ghosttyで開く ペイン%@", String(number)))
    terminalButton = terminal
    for button in [createFolder, terminal] {
      button.isBordered = false
      button.contentTintColor = .secondaryLabelColor
      button.symbolConfiguration = .init(pointSize: 13, weight: .regular)
      button.widthAnchor.constraint(equalToConstant: 24).isActive = true
      button.heightAnchor.constraint(equalToConstant: 24).isActive = true
    }
    let actions = horizontal([createFolder, terminal], spacing: 2)
    actions.widthAnchor.constraint(equalToConstant: 50).isActive = true
    let status = horizontal([footer, activity])
    for control in [actions, status, tagFilterControl, kindFilterControl] {
      control.translatesAutoresizingMaskIntoConstraints = false
      footerRow.addSubview(control)
    }
    NSLayoutConstraint.activate([
      actions.leadingAnchor.constraint(equalTo: footerRow.leadingAnchor, constant: 12),
      actions.centerYAnchor.constraint(equalTo: footerRow.centerYAnchor),
      status.leadingAnchor.constraint(equalTo: actions.trailingAnchor, constant: 8),
      status.trailingAnchor.constraint(equalTo: tagFilterControl.leadingAnchor, constant: -6),
      status.centerYAnchor.constraint(equalTo: footerRow.centerYAnchor),
      tagFilterControl.trailingAnchor.constraint(equalTo: kindFilterControl.leadingAnchor, constant: -6),
      tagFilterControl.centerYAnchor.constraint(equalTo: footerRow.centerYAnchor),
      kindFilterControl.trailingAnchor.constraint(equalTo: footerRow.trailingAnchor, constant: -12),
      kindFilterControl.centerYAnchor.constraint(equalTo: footerRow.centerYAnchor),
    ])
    footer.setContentHuggingPriority(.defaultLow, for: .horizontal)
    footer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    trashBannerLabel.font = .systemFont(ofSize: 11.5)
    trashBannerLabel.textColor = .secondaryLabelColor
    trashBannerLabel.lineBreakMode = .byTruncatingTail
    trashBannerLabel.stringValue = L("項目を選んで元の場所に戻すか、別フォルダへ復元できます")
    trashBannerLabel.translatesAutoresizingMaskIntoConstraints = false
    trashBannerLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    restoreTrashButton.bezelStyle = .rounded
    restoreTrashButton.controlSize = .small
    restoreTrashButton.target = self
    restoreTrashButton.action = #selector(restoreTrashButtonClicked(_:))
    restoreTrashButton.translatesAutoresizingMaskIntoConstraints = false
    restoreTrashButton.setContentHuggingPriority(.required, for: .horizontal)
    restoreTrashButton.setContentCompressionResistancePriority(.required, for: .horizontal)
    emptyTrashButton.bezelStyle = .rounded
    emptyTrashButton.controlSize = .small
    emptyTrashButton.target = self
    emptyTrashButton.action = #selector(emptyTrashHere(_:))
    emptyTrashButton.translatesAutoresizingMaskIntoConstraints = false
    emptyTrashButton.setContentHuggingPriority(.required, for: .horizontal)
    emptyTrashButton.setContentCompressionResistancePriority(.required, for: .horizontal)
    trashBar.addSubview(trashBannerLabel)
    trashBar.addSubview(restoreTrashButton)
    trashBar.addSubview(emptyTrashButton)
    trashBar.translatesAutoresizingMaskIntoConstraints = false
    trashBar.isHidden = true
    NSLayoutConstraint.activate([
      trashBannerLabel.leadingAnchor.constraint(equalTo: trashBar.leadingAnchor, constant: 12),
      trashBannerLabel.centerYAnchor.constraint(equalTo: trashBar.centerYAnchor),
      trashBannerLabel.trailingAnchor.constraint(lessThanOrEqualTo: restoreTrashButton.leadingAnchor, constant: -8),
      restoreTrashButton.trailingAnchor.constraint(equalTo: emptyTrashButton.leadingAnchor, constant: -6),
      restoreTrashButton.centerYAnchor.constraint(equalTo: trashBar.centerYAnchor),
      emptyTrashButton.trailingAnchor.constraint(equalTo: trashBar.trailingAnchor, constant: -12),
      emptyTrashButton.centerYAnchor.constraint(equalTo: trashBar.centerYAnchor),
    ])
    let stack = NSStackView(views: [header, trashBar, scroll, footerRow])
    stack.orientation = .vertical
    stack.alignment = .width
    stack.spacing = 0
    stack.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(stack)
    emptyIcon.symbolConfiguration = .init(pointSize: 28, weight: .light)
    emptyIcon.contentTintColor = .tertiaryLabelColor
    emptyLabel.textColor = .secondaryLabelColor
    emptyLabel.font = .systemFont(ofSize: 13)
    emptyLabel.alignment = .center
    emptyLabel.lineBreakMode = .byWordWrapping
    clearFilterButton.bezelStyle = .rounded
    clearFilterButton.controlSize = .small
    clearFilterButton.target = self
    clearFilterButton.action = #selector(clearFilters(_:))
    clearFilterButton.isHidden = true
    let openFDA = NSButton(
      title: L("フルディスクアクセスを開く…"), target: self, action: #selector(openFullDiskAccessSettings(_:)))
    let revealApp = NSButton(
      title: L("Cove.appを表示"), target: self, action: #selector(revealCoveAppHere(_:)))
    let openFinderTrash = NSButton(
      title: L("Finderでゴミ箱を開く"), target: self, action: #selector(openTrashInFinderHere(_:)))
    let retryTrash = NSButton(title: L("再読み込み"), target: self, action: #selector(refresh))
    for btn in [openFDA, revealApp, openFinderTrash, retryTrash] {
      btn.bezelStyle = .rounded
      btn.controlSize = .small
    }
    let fdaTop = horizontal([openFDA, revealApp], spacing: 8)
    let fdaBottom = horizontal([openFinderTrash, retryTrash], spacing: 8)
    trashActionRow.orientation = .vertical
    trashActionRow.alignment = .centerX
    trashActionRow.spacing = 6
    trashActionRow.addArrangedSubview(fdaTop)
    trashActionRow.addArrangedSubview(fdaBottom)
    trashActionRow.isHidden = true
    emptyOverlay.orientation = .vertical
    emptyOverlay.alignment = .centerX
    emptyOverlay.spacing = 8
    emptyOverlay.addArrangedSubview(emptyIcon)
    emptyOverlay.addArrangedSubview(emptyLabel)
    emptyOverlay.addArrangedSubview(clearFilterButton)
    emptyOverlay.addArrangedSubview(trashActionRow)
    emptyOverlay.translatesAutoresizingMaskIntoConstraints = false
    emptyOverlay.isHidden = true
    let emptyBackgroundMenu = makeBackgroundMenu()
    emptyOverlay.menu = emptyBackgroundMenu
    emptyIcon.menu = emptyBackgroundMenu
    emptyLabel.menu = emptyBackgroundMenu
    view.addSubview(emptyOverlay)
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: view.topAnchor),
      stack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      stack.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      header.heightAnchor.constraint(equalToConstant: 84),
      header.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      header.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      trashBar.heightAnchor.constraint(equalToConstant: 34),
      tabsRow.topAnchor.constraint(equalTo: header.topAnchor, constant: 8),
      tabsRow.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 12),
      tabsRow.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -12),
      tabsRow.heightAnchor.constraint(equalToConstant: 32),
      tabScroll.widthAnchor.constraint(greaterThanOrEqualToConstant: 80),
      nav.topAnchor.constraint(equalTo: tabsRow.bottomAnchor, constant: 4),
      nav.leadingAnchor.constraint(equalTo: tabsRow.leadingAnchor),
      nav.trailingAnchor.constraint(equalTo: tabsRow.trailingAnchor),
      nav.heightAnchor.constraint(equalToConstant: 32),
      location.heightAnchor.constraint(equalToConstant: 28),
      location.widthAnchor.constraint(greaterThanOrEqualToConstant: 80),
      location.widthAnchor.constraint(equalTo: nav.widthAnchor, constant: -112),
      footerRow.heightAnchor.constraint(equalToConstant: 28),
      footerRow.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      footerRow.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      emptyOverlay.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
      emptyOverlay.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
      emptyOverlay.widthAnchor.constraint(lessThanOrEqualTo: scroll.widthAnchor, constant: -32),
    ])
    for button in [backButton, forwardButton, addTab, tabMenu, searchButton, copyPathButton] {
      button?.isBordered = false
      button?.widthAnchor.constraint(equalToConstant: 24).isActive = true
      button?.heightAnchor.constraint(equalToConstant: 28).isActive = true
    }
    rebuildTabs()
    updateActionButtons()
    reload()
  }
  func configureGrid() {
    let layout = LeadingGridLayout()
    layout.itemSize = LeadingGridLayout.tileSize(for: 30)
    layout.minimumInteritemSpacing = 12
    layout.minimumLineSpacing = 12
    layout.sectionInset = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
    grid.collectionViewLayout = layout
    grid.isSelectable = true
    grid.allowsMultipleSelection = true
    grid.backgroundColors = [.controlBackgroundColor]
    grid.autoresizingMask = [.width]
    grid.dataSource = self
    grid.delegate = self
    grid.register(FileTile.self, forItemWithIdentifier: FileTile.identifier)
    grid.setAccessibilityLabel(L("ファイルのタイル ペイン%@", String(number)))
    grid.activate = { [weak self] in if let self { self.owner?.activate(self) } }
    grid.preview = { [weak self] in self?.owner?.quickLook(nil) }
    grid.renameItem = { [weak self] in self?.owner?.renameSelected(nil) }
    grid.openItem = { [weak self] in self?.openSelected() }
    grid.copyFiles = { [weak self] in self?.copyToPasteboard() }
    grid.pasteFiles = { [weak self] in self?.owner?.pasteFiles(nil) }
    grid.undoFiles = { [weak self] in self?.owner?.undoOperation(nil) }
    grid.canCopy = { [weak self] in !(self?.selection.isEmpty ?? true) }
    grid.canPaste = { [weak self] in
      self?.owner?.busy == false && self?.isVirtualLocation == false && self?.owner?.hasPasteboardFileURLs == true
    }
    grid.canUndoFiles = { [weak self] in self?.owner?.busy == false && self?.owner?.canUndo == true }
    grid.canAcceptDrop = { [weak self] urls in
      guard let self else { return false }
      return self.shouldAcceptDrop(urls, into: self.url)
    }
    grid.resolveDropTarget = { [weak self] hitPath, urls in
      guard let self else { return (false, nil, nil) }
      if self.isShowingTag {
        return (self.owner?.busy != true && !urls.isEmpty, nil, nil)
      }
      if self.isShowingTrash {
        let ok = self.owner?.busy != true && !urls.isEmpty
          && !urls.allSatisfy { DirectoryService.isPathInTrash($0) }
        return (ok, nil, nil)
      }
      if let hitPath, self.rows.indices.contains(hitPath.item), self.rows[hitPath.item].isDirectory {
        let dest = self.rows[hitPath.item].url
        let ok = self.shouldAcceptDrop(urls, into: dest)
        return (ok, ok ? dest : nil, ok ? hitPath : nil)
      }
      let ok = self.shouldAcceptDrop(urls, into: self.url)
      return (ok, nil, nil)
    }
    grid.typeSelect = { [weak self] prefix in self?.selectByPrefix(prefix) }
    grid.trashFiles = { [weak self] in self?.owner?.trashSelectedImmediately(nil) }
    grid.parent = { [weak self] in self?.up() }
    grid.breadcrumbLeft = { [weak self] in self?.breadcrumbLeft() }
    grid.breadcrumbRight = { [weak self] in self?.breadcrumbRight() }
    grid.cancelSearch = { [weak self] in self?.cancelActiveLocationEditing() ?? false }
    grid.selectionChanged = { [weak self] in self?.gridSelectionChanged() }
    grid.receiveFiles = { [weak self] urls in
      guard let self else { return }
      if let tagID = self.activeTagID {
        self.assignDroppedURLs(urls, toTag: tagID)
      } else if self.isShowingTrash {
        self.owner?.trashDroppedURLs(urls)
      } else {
        self.owner?.transfer(urls, to: self.url, moving: false)
      }
    }
    grid.receiveFilesAt = { [weak self] urls, destination in
      guard let self else { return }
      if let tagID = self.activeTagID {
        self.assignDroppedURLs(urls, toTag: tagID)
      } else if self.isShowingTrash {
        self.owner?.trashDroppedURLs(urls)
      } else {
        let target = destination ?? self.url
        guard self.shouldAcceptDrop(urls, into: target) else { return }
        self.owner?.transfer(urls, to: target, moving: false)
      }
    }
    grid.registerForDraggedTypes([.fileURL])
    grid.setDraggingSourceOperationMask(.copy, forLocal: true)
    grid.setDraggingSourceOperationMask(.copy, forLocal: false)
    grid.menu = makeContextMenu()
    grid.backgroundMenu = makeBackgroundMenu()
  }
  @objc func changeViewMode(_ sender: NSSegmentedControl) {
    setViewMode(sender.selectedSegment == 1 ? .tiles : .list)
  }
  @objc func changeKindFilter(_ sender: NSPopUpButton) {
    let index = sender.indexOfSelectedItem
    guard FileKindFilter.allCases.indices.contains(index) else { return }
    setKindFilter(FileKindFilter.allCases[index])
  }
  func setKindFilter(_ kind: FileKindFilter) {
    owner?.activate(self)
    pendingExcludedSelectionFallback = nil
    kindFilter = kind
    kindFilterControl.selectItem(at: FileKindFilter.allCases.firstIndex(of: kind) ?? 0)
    kindFilterControl.contentTintColor = kind == .all ? nil : .controlAccentColor
    applyFilter()
    owner?.saveState()
  }
  @objc func changeTagFilter(_ sender: NSPopUpButton) {
    guard let raw = sender.selectedItem?.representedObject as? String,
          let filter = TagFilter(storageValue: raw) else {
      syncTagFilterControl()
      return
    }
    setTagFilter(filter)
  }
  @objc func selectTagFilterFromMenuItem(_ sender: NSMenuItem) {
    guard let raw = sender.representedObject as? String,
          let filter = TagFilter(storageValue: raw) else { return }
    setTagFilter(filter)
  }
  func setTagFilter(_ filter: TagFilter) {
    owner?.activate(self)
    pendingExcludedSelectionFallback = nil
    if case .tag(let id) = filter, TagStore.shared.tag(id: id) == nil {
      tagFilter = .all
    } else {
      tagFilter = filter
    }
    syncTagFilterControl()
    applyFilter()
    owner?.saveState()
  }
  func syncTagFilterControl() {
    guard isViewLoaded else { return }
    let store = TagStore.shared
    if case .tag(let id) = tagFilter, store.tag(id: id) == nil {
      tagFilter = .all
    }
    let menu = tagFilterControl.menu ?? NSMenu()
    menu.removeAllItems()
    let item = NSMenuItem(
      title: TagFilterUI.compactTitle(for: tagFilter, store: store),
      action: #selector(selectTagFilterFromMenuItem(_:)),
      keyEquivalent: "")
    item.target = self
    item.representedObject = tagFilter.storageValue
    item.image = TagFilterUI.icon(for: tagFilter, store: store)
    item.isEnabled = true
    menu.addItem(item)
    tagFilterControl.select(item)
    tagFilterControl.contentTintColor = tagFilter == .all ? nil : .controlAccentColor
    switch tagFilter {
    case .all:
      tagFilterControl.toolTip = L("タグで絞り込み")
    case .untagged:
      tagFilterControl.toolTip = L("タグで絞り込み") + ": " + L("タグなし項目")
    case .tag(let id):
      tagFilterControl.toolTip = L("タグで絞り込み") + ": " + store.fullPathName(of: id)
    }
  }
  func currentTagFilterMatcher() -> TagFilterMatcher {
    TagFilterMatcher(filter: tagFilter, catalog: TagStore.shared.catalog)
  }
  func folderTagSummary() -> FolderTagSummary {
    var candidateEntries = allEntries
    if showsFolderDisclosure, !childListings.isEmpty {
      for listing in childListings.values {
        if case .loaded(let children) = listing {
          candidateEntries.append(contentsOf: children)
        }
      }
    }
    let filteredByKind = kindFilter == .all ? candidateEntries : candidateEntries.filter { kindFilter.includes($0) }
    let allPaths = filteredByKind.map(\.url.path)
    let untaggedPaths: [String]?
    if showsFolderDisclosure, !expandedFolders.isEmpty, kindFilter != .folders {
      untaggedPaths = filteredByKind.compactMap { expandedFolders.contains($0.url) ? nil : $0.url.path }
    } else {
      untaggedPaths = nil
    }
    return TagStore.shared.catalog.folderTagSummary(
      forNormalizedPaths: allPaths,
      untaggedCandidatePaths: untaggedPaths)
  }
  @objc func clearFilters(_ sender: Any?) {
    owner?.activate(self)
    pendingExcludedSelectionFallback = nil
    search.stringValue = ""
    setLocationMode(.breadcrumb)
    resetKindFilter()
    resetTagFilter()
    applyFilter()
    view.window?.makeFirstResponder(fileView)
    owner?.saveState()
  }
  func setViewMode(_ mode: BrowserViewMode) {
    owner?.activate(self)
    guard mode != viewMode else { return }
    let selected = Set(selection.map(\.url))
    suspendVisibleThumbnails()
    if mode == .tiles {
      let matcher = currentTagFilterMatcher()
      rows.removeAll {
        rowDepths[$0.url] != nil
          || (kindFilter != .all && !kindFilter.includes($0))
          || (matcher.isActive && !matcher.includes($0))
      }
      resetDisclosure()
    }
    viewMode = mode
    applyFilter()
    viewModeControl.selectedSegment = mode == .list ? 0 : 1
    contentScroll.hasHorizontalScroller = mode == .list
    contentScroll.documentView = fileView
    if mode == .tiles {
      grid.setFrameSize(NSSize(width: contentScroll.contentSize.width, height: contentScroll.contentSize.height))
      grid.collectionViewLayout?.invalidateLayout()
    } else {
      table.sizeLastColumnToFit()
    }
    reloadFileViews(preserving: selected)
    if let first = rows.firstIndex(where: { selected.contains($0.url) }) {
      scrollToRow(first)
    }
    view.window?.makeFirstResponder(fileView)
    updateFooter()
    owner?.selectionChanged(self)
    owner?.saveState()
    scheduleFolderSizeCalculation()
  }
  private func suspendVisibleThumbnails() {
    table.enumerateAvailableRowViews { row, _ in
      for cell in row.subviews.compactMap({ $0 as? NSTableCellView }) {
        (cell.imageView as? ThumbnailImageView)?.suspend()
      }
    }
    for item in grid.visibleItems() { (item as? FileTile)?.thumbnail.suspend() }
  }
  func scrollToRow(_ index: Int) {
    guard rows.indices.contains(index) else { return }
    if viewMode == .list {
      table.scrollRowToVisible(index)
    } else {
      grid.layoutSubtreeIfNeeded()
      guard index < grid.numberOfItems(inSection: 0) else { return }
      let path = IndexPath(item: index, section: 0)
      if let frame = grid.collectionViewLayout?.layoutAttributesForItem(at: path)?.frame {
        if !grid.visibleRect.contains(frame) {
          _ = grid.scrollToVisible(frame.insetBy(dx: -8, dy: -8))
        }
      } else {
        grid.scrollToItems(at: [path], scrollPosition: .nearestHorizontalEdge)
      }
    }
  }
  var selectedRowIndices: [Int] {
    viewMode == .list ? Array(table.selectedRowIndexes) : grid.selectionIndexPaths.map(\.item).sorted()
  }
  private func isFileViewOrDescendant(_ responder: NSResponder?) -> Bool {
    guard let responder else { return false }
    if responder === fileView { return true }
    if let view = responder as? NSView { return view.isDescendant(of: fileView) }
    return false
  }
  private func shouldRestoreFileViewFocusAfterTagMutation() -> Bool {
    guard owner?.activePane === self, let window = view.window else { return false }
    let current = window.firstResponder
    if current == nil || current === window { return true }
    return isFileViewOrDescendant(current)
  }
  func ensureFileViewFocusIfAllowed() {
    guard let window = view.window else { return }
    if window.firstResponder is NSTextView { return }
    if window.firstResponder !== fileView {
      window.makeFirstResponder(fileView)
    }
  }
  private func captureExcludedSelectionFallbackIfNeeded() {
    let restoreFocus = isFileViewOrDescendant(view.window?.firstResponder) || shouldRestoreFileViewFocusAfterTagMutation()
    if let existing = pendingExcludedSelectionFallback {
      if restoreFocus && !existing.restoreFocus {
        pendingExcludedSelectionFallback = ExcludedSelectionFallback(
          previousRowURLs: existing.previousRowURLs,
          anchorIndex: existing.anchorIndex,
          restoreFocus: true)
      }
      return
    }
    guard let anchorIndex = selectedRowIndices.first, !rows.isEmpty else { return }
    pendingExcludedSelectionFallback = ExcludedSelectionFallback(
      previousRowURLs: rows.map(\.url),
      anchorIndex: anchorIndex,
      restoreFocus: restoreFocus)
  }
  static func fallbackSelectionIndex(
    previousRowURLs: [URL],
    anchorIndex: Int,
    newRowURLs: [URL]
  ) -> Int? {
    guard !newRowURLs.isEmpty else { return nil }
    let newIndexByPath = Dictionary(
      newRowURLs.enumerated().map { ($0.element.standardizedFileURL.path, $0.offset) },
      uniquingKeysWith: { first, _ in first }
    )
    let clampedAnchor = min(max(0, anchorIndex), previousRowURLs.count)
    if clampedAnchor + 1 < previousRowURLs.count {
      for url in previousRowURLs[(clampedAnchor + 1)...] {
        if let nextIndex = newIndexByPath[url.standardizedFileURL.path] {
          return nextIndex
        }
      }
    }
    if clampedAnchor > 0 {
      for url in previousRowURLs[..<clampedAnchor].reversed() {
        if let prevIndex = newIndexByPath[url.standardizedFileURL.path] {
          return prevIndex
        }
      }
    }
    return min(clampedAnchor, newRowURLs.count - 1)
  }
  func reloadFileViews(preserving selected: Set<URL> = []) {
    restoringSelection = true
    let matchedIndices = rows.indices.filter { selected.contains(rows[$0].url) }
    if viewMode == .list {
      table.reloadData()
      table.selectRowIndexes(IndexSet(matchedIndices), byExtendingSelection: false)
    } else {
      grid.reloadData()
      grid.layoutSubtreeIfNeeded()
      grid.applyProgrammaticSelection(matchedIndices)
    }
    restoringSelection = false
  }
  func gridSelectionChanged() {
    guard viewMode == .tiles, !restoringSelection else { return }
    grid.syncSelectionAnchor()
    updateFooter()
    updateTrashRestoreButton()
    owner?.selectionChanged(self)
  }
  override func viewDidLayout() {
    super.viewDidLayout()
    // Preserve a legible current-folder name and the full ancestor menu in narrow panes.
    let style: NSPathControl.Style = view.bounds.width < 408 ? .popUp : .standard
    if breadcrumb.pathStyle != style {
      breadcrumb.pathStyle = style
      updateBreadcrumb()
    }
    if revealSelectedTab, tabBar.arrangedSubviews.indices.contains(tabIndex) {
      revealSelectedTab = false
      let tab = tabBar.arrangedSubviews[tabIndex]
      tab.scrollToVisible(tab.bounds)
    }
  }
  private func makeColumnMenu() -> NSMenu {
    let menu = NSMenu()
    for column in BrowserColumn.allCases {
      let item = NSMenuItem(title: column.title, action: #selector(toggleHeaderColumn(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = column.rawValue
      menu.addItem(item)
    }
    menu.addItem(.separator())
    let folderSizes = NSMenuItem(
      title: L("フォルダサイズを計算"),
      action: #selector(toggleFolderSizesFromHeader(_:)),
      keyEquivalent: "")
    folderSizes.target = self
    menu.addItem(folderSizes)
    return menu
  }
  @objc private func toggleFolderSizesFromHeader(_ sender: Any?) {
    owner?.activate(self)
    owner?.toggleFolderSizes(sender)
  }
  @objc private func toggleHeaderColumn(_ sender: NSMenuItem) {
    owner?.activate(self)
    if let id = sender.representedObject as? String { toggleColumn(id) }
  }
  func toggleColumn(_ id: String) {
    guard id != "name", let column = table.tableColumn(withIdentifier: .init(id)) else { return }
    column.isHidden.toggle()
    table.sizeLastColumnToFit()
    if id == "size" && !column.isHidden {
      scheduleFolderSizeCalculation()
    }
    owner?.saveState()
  }
  func setSort(key: String, ascending: Bool) {
    guard BrowserColumn(rawValue: key) != nil else { return }
    pendingExcludedSelectionFallback = nil
    setSortDescriptorsQuietly([NSSortDescriptor(key: key, ascending: ascending)])
    applyFilter()
    owner?.saveState()
  }
  private func setSortDescriptorsQuietly(_ descriptors: [NSSortDescriptor]) {
    updatingSortDescriptors = true
    table.sortDescriptors = descriptors
    updatingSortDescriptors = false
  }
  private func resetKindFilter() {
    kindFilter = .all
    kindFilterControl.selectItem(at: 0)
    kindFilterControl.contentTintColor = nil
  }
  private func resetTagFilter() {
    tagFilter = .all
    pendingTagFilterRefresh = false
    syncTagFilterControl()
  }
  private func makeSortSubmenu() -> NSMenu {
    let menu = NSMenu(title: L("並べ替え"))
    for column in BrowserColumn.allCases {
      let item = NSMenuItem(title: column.title, action: #selector(sortByMenu(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = column.rawValue
      menu.addItem(item)
    }
    menu.addItem(.separator())
    for (title, tag) in [(L("昇順"), 1), (L("降順"), 0)] {
      let item = NSMenuItem(title: title, action: #selector(setSortOrderMenu(_:)), keyEquivalent: "")
      item.target = self
      item.tag = tag
      menu.addItem(item)
    }
    return menu
  }
  @objc private func sortByMenu(_ sender: NSMenuItem) {
    owner?.activate(self)
    if let key = sender.representedObject as? String {
      setSort(key: key, ascending: currentSortAscending)
    }
  }
  @objc private func setSortOrderMenu(_ sender: NSMenuItem) {
    owner?.activate(self)
    setSort(key: currentSortKey, ascending: sender.tag == 1)
  }
  @objc private func openSelectedFolderInNewTab(_ sender: Any?) {
    guard selection.count == 1, let first = selection.first, first.isDirectory else { return }
    openInNewTab(first.url)
    view.window?.makeFirstResponder(fileView)
  }
  @objc private func openSelectedFolderInOtherPane(_ sender: Any?) {
    guard selection.count == 1, let first = selection.first, first.isDirectory,
          let owner, let target = owner.otherPane else { return }
    target.navigate(first.url)
    owner.activate(target)
    owner.window?.makeFirstResponder(target.fileView)
  }
  @objc private func revealSelectedParentFolder(_ sender: Any?) {
    guard selection.count == 1, let first = selection.first else { return }
    let parent = first.url.deletingLastPathComponent()
    setPendingSelection([first.url])
    navigate(parent)
  }
  @objc private func removeSelectionFromActiveTag(_ sender: Any?) {
    guard let tagID = activeTagID, !selection.isEmpty else { return }
    let removed = TagStore.shared.unassign(tagID: tagID, from: selection.map(\.url.path))
    if removed > 0, let tag = TagStore.shared.tag(id: tagID) {
      owner?.status(L("タグ「%@」を外しました", tag.name))
    }
    ensureFileViewFocusIfAllowed()
  }
  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    if item.action == #selector(newFolderHere(_:)) {
      return owner?.busy == false && !isVirtualLocation && !isIPhoneLocation
    }
    if item.action == #selector(pasteHere(_:)) || item.action == #selector(pasteAndMoveHere(_:)) {
      return owner?.busy == false && !isVirtualLocation && !isIPhoneLocation && owner?.hasPasteboardFileURLs == true
    }
    if item.action == #selector(showStatisticsHere(_:))
      || item.action == #selector(openCurrentFolderInGhostty(_:))
    {
      return !isVirtualLocation && !isIPhoneLocation
    }
    if item.action == #selector(copyFolderPath) {
      return !isVirtualLocation
    }
    if item.action == #selector(showInfoHere(_:)) {
      return !isShowingTag
    }
    if item.action == #selector(openTrashInFinderHere(_:)) {
      item.isHidden = !isShowingTrash
      return isShowingTrash
    }
    if item.action == #selector(emptyTrashHere(_:)) {
      item.isHidden = !isShowingTrash
      return isShowingTrash && owner?.busy == false && !trashPermissionDenied && !allEntries.isEmpty
    }
    if item.action == #selector(putBackSelectedHere(_:)) {
      for sep in trashContextSeparators { sep.isHidden = !isShowingTrash }
      item.isHidden = !isShowingTrash
      return isShowingTrash && owner?.busy == false && canPutBackSelection
    }
    if item.action == #selector(restoreSelectedToOtherPaneHere(_:)) {
      let other = owner?.otherPane
      let ok = isShowingTrash && owner?.dualPane == true && other?.isVirtualLocation == false
        && other?.isIPhoneLocation == false
      item.isHidden = !ok
      if let other { item.title = L("ペイン%@へ復元", String(other.number)) }
      return ok && owner?.busy == false && !selection.isEmpty
    }
    if item.action == #selector(restoreSelectedToFolderHere(_:)) {
      item.isHidden = !isShowingTrash
      return isShowingTrash && owner?.busy == false && !selection.isEmpty
    }
    if item.action == #selector(openSelectionInGhostty(_:)) {
      if isIPhoneLocation { return false }
      if isVirtualLocation { return selection.count == 1 }
      return true
    }
    if item.action == #selector(revealSelectedParentFolder(_:)) {
      let ok = isShowingTag && selection.count == 1
      item.isHidden = !ok
      return ok
    }
    if item.action == #selector(removeSelectionFromActiveTag(_:)) {
      let ok = isShowingTag && !selection.isEmpty
      item.isHidden = !ok
      return ok
    }
    if item.action == #selector(openSelectedFolderInNewTab(_:)) {
      let ok = selection.count == 1 && selection[0].isDirectory
      item.isHidden = !ok
      return ok
    }
    if item.action == #selector(openSelectedFolderInOtherPane(_:)) {
      let other = owner?.otherPane
      let ok = selection.count == 1 && selection[0].isDirectory && other != nil
      item.isHidden = !ok
      if let other { item.title = L("ペイン%@で開く", String(other.number)) }
      return ok
    }
    if item.action == #selector(selectTagFilterFromMenuItem(_:)) {
      guard let raw = item.representedObject as? String,
            let filter = TagFilter(storageValue: raw) else { return false }
      if case .tag(let id) = filter, TagStore.shared.tag(id: id) == nil { return false }
      item.state = tagFilter == filter ? .on : .off
      return true
    }
    if item.action == #selector(sortByMenu(_:)) {
      guard let key = item.representedObject as? String else { return false }
      item.state = currentSortKey == key ? .on : .off
      return true
    }
    if item.action == #selector(setSortOrderMenu(_:)) {
      item.state = (currentSortAscending ? 1 : 0) == item.tag ? .on : .off
      return true
    }
    if item.action == #selector(closeTabMenuAction(_:)) || item.action == #selector(closeOtherTabsAction(_:)) {
      return tabs.count > 1
    }
    if item.action == #selector(toggleFolderSizesFromHeader(_:)) {
      item.state = StateStore.shared.state.showsFolderSizes ? .on : .off
      return true
    }
    guard item.action == #selector(toggleHeaderColumn(_:)) else { return true }
    guard let id = item.representedObject as? String,
          let column = table.tableColumn(withIdentifier: .init(id)) else { return false }
    item.state = column.isHidden ? .off : .on
    return id != "name"
  }
  func makeTabContextMenu(for index: Int) -> NSMenu {
    let menu = NSMenu()
    let duplicate = NSMenuItem(title: L("タブを複製"), action: #selector(duplicateTabAction(_:)), keyEquivalent: "")
    duplicate.target = self
    duplicate.tag = index
    menu.addItem(duplicate)

    let copy = NSMenuItem(title: L("パスをコピー"), action: #selector(copyTabPathAction(_:)), keyEquivalent: "")
    copy.target = self
    copy.tag = index
    menu.addItem(copy)

    menu.addItem(.separator())

    let close = NSMenuItem(title: L("タブを閉じる"), action: #selector(closeTabMenuAction(_:)), keyEquivalent: "")
    close.target = self
    close.tag = index
    menu.addItem(close)

    let closeOthers = NSMenuItem(title: L("他のタブを閉じる"), action: #selector(closeOtherTabsAction(_:)), keyEquivalent: "")
    closeOthers.target = self
    closeOthers.tag = index
    menu.addItem(closeOthers)
    return menu
  }
  @objc private func duplicateTabAction(_ sender: NSMenuItem) {
    duplicateTab(at: sender.tag)
  }
  @objc private func copyTabPathAction(_ sender: NSMenuItem) {
    guard tabs.indices.contains(sender.tag) else { return }
    let tab = tabs[sender.tag]
    NSPasteboard.general.clearContents()
    let copied = NSPasteboard.general.setString(tab.displayPath, forType: .string)
    if tab.isTag {
      owner?.status(copied ? L("コピーしました") : L("フォルダパスをコピーできませんでした"))
    } else {
      owner?.status(copied ? L("フォルダパスをコピーしました") : L("フォルダパスをコピーできませんでした"))
    }
  }
  @objc private func closeTabMenuAction(_ sender: NSMenuItem) {
    closeTab(at: sender.tag)
  }
  @objc private func closeOtherTabsAction(_ sender: NSMenuItem) {
    closeOtherTabs(keeping: sender.tag)
  }
  private func makeBackgroundMenu() -> NSMenu {
    let menu = NSMenu()
    let item = NSMenuItem(title: L("新規フォルダ"),
      action: #selector(newFolderHere(_:)), keyEquivalent: "")
    item.target = self
    menu.addItem(item)
    menu.addItem(.separator())
    let paste = NSMenuItem(title: L("ペースト"), action: #selector(pasteHere(_:)), keyEquivalent: "")
    paste.target = self
    menu.addItem(paste)
    let pasteMove = NSMenuItem(title: L("コピーした項目を移動…"), action: #selector(pasteAndMoveHere(_:)), keyEquivalent: "")
    pasteMove.target = self
    menu.addItem(pasteMove)
    menu.addItem(.separator())
    let copyPath = NSMenuItem(title: L("現在のフォルダパスをコピー"), action: #selector(copyFolderPath), keyEquivalent: "")
    copyPath.target = self
    menu.addItem(copyPath)
    let sortRoot = NSMenuItem(title: L("並べ替え"), action: nil, keyEquivalent: "")
    sortRoot.submenu = makeSortSubmenu()
    menu.addItem(sortRoot)
    let tagFilterRoot = NSMenuItem(title: L("タグで絞り込み"), action: nil, keyEquivalent: "")
    let tagFilterSubmenu = NSMenu(title: L("タグで絞り込み"))
    tagFilterSubmenu.delegate = backgroundTagFilterMenuDelegate
    tagFilterRoot.submenu = tagFilterSubmenu
    menu.addItem(tagFilterRoot)
    let refreshItem = NSMenuItem(title: L("再読み込み"), action: #selector(refresh), keyEquivalent: "")
    refreshItem.target = self
    menu.addItem(refreshItem)
    let infoItem = NSMenuItem(title: L("情報を見る"), action: #selector(showInfoHere(_:)), keyEquivalent: "")
    infoItem.target = self
    menu.addItem(infoItem)
    let finderTrashItem = NSMenuItem(title: L("Finderでゴミ箱を開く"), action: #selector(openTrashInFinderHere(_:)), keyEquivalent: "")
    finderTrashItem.target = self
    menu.addItem(finderTrashItem)
    let emptyTrashItem = NSMenuItem(title: L("ゴミ箱を空にする…"), action: #selector(emptyTrashHere(_:)), keyEquivalent: "")
    emptyTrashItem.target = self
    menu.addItem(emptyTrashItem)
    let statsItem = NSMenuItem(title: L("フォルダ統計…"), action: #selector(showStatisticsHere(_:)), keyEquivalent: "")
    statsItem.target = self
    menu.addItem(statsItem)
    menu.addItem(.separator())
    let terminal = NSMenuItem(title: L("Ghosttyで開く"),
      action: #selector(openCurrentFolderInGhostty(_:)), keyEquivalent: "")
    terminal.target = self
    menu.addItem(terminal)
    return menu
  }
  @objc private func pasteHere(_ sender: Any?) {
    owner?.activate(self)
    owner?.pasteFiles(sender)
  }
  @objc private func pasteAndMoveHere(_ sender: Any?) {
    owner?.activate(self)
    owner?.pasteAndMove(sender)
  }
  @objc private func showStatisticsHere(_ sender: Any?) {
    owner?.activate(self)
    owner?.showStatistics(sender)
  }
  @objc private func showInfoHere(_ sender: Any?) {
    owner?.activate(self)
    owner?.showGetInfo(for: isShowingTrash ? DirectoryService.homeTrashURL() : url)
  }
  @objc private func openFullDiskAccessSettings(_ sender: Any?) {
    owner?.openFullDiskAccessSettings()
  }
  @objc private func revealCoveAppHere(_ sender: Any?) {
    owner?.revealCoveAppInFinder()
  }
  @objc private func openTrashInFinderHere(_ sender: Any?) {
    owner?.openTrashInFinder(sender)
  }
  @objc private func emptyTrashHere(_ sender: Any?) {
    owner?.activate(self)
    owner?.emptyTrash(sender)
  }
  @objc private func putBackSelectedHere(_ sender: Any?) {
    owner?.activate(self)
    owner?.putBackSelected(sender)
  }
  @objc private func restoreSelectedToOtherPaneHere(_ sender: Any?) {
    owner?.activate(self)
    owner?.restoreSelectedToOtherPane(sender)
  }
  @objc private func restoreSelectedToFolderHere(_ sender: Any?) {
    owner?.activate(self)
    owner?.restoreSelectedToFolder(sender)
  }
  @objc private func restoreTrashButtonClicked(_ sender: Any?) {
    owner?.activate(self)
    if canPutBackSelection {
      owner?.putBackSelected(sender)
    } else {
      owner?.restoreSelectedToFolder(sender)
    }
  }
  func refreshTrashPutBackState() {
    trashPutBackTask?.cancel()
    trashPutBackTask = nil
    trashPutBackRevision += 1
    let token = trashPutBackRevision
    guard isShowingTrash, !trashPermissionDenied, let ops = owner?.operations else {
      trashPutBackDestinations = [:]
      updateTrashRestoreButton()
      return
    }
    let urls = allEntries.map(\.url)
    guard !urls.isEmpty else {
      trashPutBackDestinations = [:]
      updateTrashRestoreButton()
      return
    }
    trashPutBackTask = Task { [weak self] in
      let map = await ops.originalLocationsForTrashedItems(urls)
      guard let self, !Task.isCancelled, self.trashPutBackRevision == token else { return }
      self.trashPutBackDestinations = map
      self.updateTrashRestoreButton()
    }
  }
  private func updateTrashRestoreButton() {
    guard isShowingTrash && !trashPermissionDenied else {
      restoreTrashButton.isEnabled = false
      restoreTrashButton.toolTip = nil
      return
    }
    let selected = selection
    guard !selected.isEmpty else {
      restoreTrashButton.title = L("元の場所に戻す")
      restoreTrashButton.isEnabled = false
      restoreTrashButton.toolTip = nil
      return
    }
    if canPutBackSelection {
      restoreTrashButton.title = L("元の場所に戻す")
      restoreTrashButton.isEnabled = owner?.busy == false
      if selected.count == 1,
         let dest = trashPutBackDestinations[selected[0].url.standardizedFileURL.path]
      {
        restoreTrashButton.toolTip = dest.deletingLastPathComponent().path
      } else {
        restoreTrashButton.toolTip = L("選択項目を元の場所へ戻します")
      }
    } else {
      restoreTrashButton.title = L("指定フォルダへ復元…")
      restoreTrashButton.isEnabled = owner?.busy == false
      restoreTrashButton.toolTip = L("復元先フォルダを選択して戻します")
    }
  }
  func updateActionButtons() {
    newFolderButton?.isEnabled = owner?.busy == false && !isVirtualLocation && !isIPhoneLocation
    terminalButton?.isEnabled = !isVirtualLocation && !isIPhoneLocation
    copyPathButton?.isEnabled = !isVirtualLocation
    trashBar.isHidden = !(isShowingTrash && !trashPermissionDenied)
    emptyTrashButton.isEnabled = owner?.busy == false && !allEntries.isEmpty
    updateTrashRestoreButton()
  }
  @objc private func newFolderHere(_ sender: Any?) {
    owner?.activate(self)
    owner?.window?.makeFirstResponder(fileView)
    owner?.newFolder(sender)
  }
  @objc private func openCurrentFolderInGhostty(_ sender: Any?) {
    owner?.activate(self)
    owner?.openGhostty(at: url)
  }
  @objc private func openSelectionInGhostty(_ sender: Any?) {
    owner?.activate(self)
    let selected = selection
    if selected.count == 1 {
      let folder = selected[0].isDirectory ? selected[0].url : selected[0].url.deletingLastPathComponent()
      owner?.openGhostty(at: folder)
      return
    }
    guard !isVirtualLocation else { return }
    owner?.openGhostty(at: url)
  }
  func makeContextMenu() -> NSMenu {
    let menu = NSMenu()
    let putBackItem = NSMenuItem(title: L("元の場所に戻す"), action: #selector(putBackSelectedHere(_:)), keyEquivalent: "")
    putBackItem.target = self
    menu.addItem(putBackItem)

    let restoreOtherItem = NSMenuItem(title: L("対向ペインへ復元"), action: #selector(restoreSelectedToOtherPaneHere(_:)), keyEquivalent: "")
    restoreOtherItem.target = self
    menu.addItem(restoreOtherItem)

    let restoreFolderItem = NSMenuItem(title: L("指定フォルダへ復元…"), action: #selector(restoreSelectedToFolderHere(_:)), keyEquivalent: "")
    restoreFolderItem.target = self
    menu.addItem(restoreFolderItem)

    let trashSep = NSMenuItem.separator()
    trashSep.isHidden = !isShowingTrash
    trashContextSeparators.append(trashSep)
    menu.addItem(trashSep)

    let openItem = NSMenuItem(title: L("開く"), action: #selector(BrowserWindowController.openSelected(_:)), keyEquivalent: "")
    openItem.target = owner
    menu.addItem(openItem)

    let openNewTab = NSMenuItem(title: L("新しいタブで開く"), action: #selector(openSelectedFolderInNewTab(_:)), keyEquivalent: "")
    openNewTab.target = self
    menu.addItem(openNewTab)

    let openOtherPane = NSMenuItem(title: L("対向ペインで開く"), action: #selector(openSelectedFolderInOtherPane(_:)), keyEquivalent: "")
    openOtherPane.target = self
    menu.addItem(openOtherPane)

    let revealParent = NSMenuItem(title: L("親フォルダを開く"), action: #selector(revealSelectedParentFolder(_:)), keyEquivalent: "")
    revealParent.target = self
    menu.addItem(revealParent)

    let removeTag = NSMenuItem(title: L("このタグから外す"), action: #selector(removeSelectionFromActiveTag(_:)), keyEquivalent: "")
    removeTag.target = self
    menu.addItem(removeTag)

    let openWithItem = NSMenuItem(title: L("このアプリケーションで開く"), action: nil, keyEquivalent: "")
    let openWithMenu = NSMenu(title: L("このアプリケーションで開く"))
    openWithMenu.delegate = openWithMenuDelegate
    openWithItem.submenu = openWithMenu
    menu.addItem(openWithItem)

    let tagPickerItem = NSMenuItem(
      title: L("タグを付ける…"),
      action: #selector(BrowserWindowController.showTagPicker(_:)),
      keyEquivalent: "")
    tagPickerItem.target = owner
    menu.addItem(tagPickerItem)

    let tagItem = NSMenuItem(title: L("タグ"), action: nil, keyEquivalent: "")
    let tagMenu = NSMenu(title: L("タグ"))
    tagMenu.delegate = tagMenuDelegate
    tagItem.submenu = tagMenu
    menu.addItem(tagItem)

    let quickLookItem = NSMenuItem(title: "Quick Look", action: #selector(BrowserWindowController.quickLook(_:)), keyEquivalent: "")
    quickLookItem.target = owner
    menu.addItem(quickLookItem)

    let infoItem = NSMenuItem(title: L("情報を見る"), action: #selector(BrowserWindowController.showGetInfo(_:)), keyEquivalent: "")
    infoItem.target = owner
    menu.addItem(infoItem)

    let shareItem = NSMenuItem(title: L("共有"), action: nil, keyEquivalent: "")
    let shareMenu = NSMenu(title: L("共有"))
    shareMenu.delegate = shareMenuDelegate
    shareItem.submenu = shareMenu
    menu.addItem(shareItem)

    let airDropItem = NSMenuItem(
      title: L("AirDropで共有…"),
      action: #selector(BrowserWindowController.shareSelectedViaAirDrop(_:)),
      keyEquivalent: "")
    airDropItem.target = owner
    airDropItem.image = ShareServiceResolver.airDropMenuIcon()
    menu.addItem(airDropItem)

    menu.addItem(.separator())

    for (title, action) in [
      (L("コピー"), #selector(BrowserWindowController.copyFiles(_:))),
      (L("絶対パスをコピー"), #selector(BrowserWindowController.copyPaths(_:))),
      (L("対向ペインへコピー"), #selector(BrowserWindowController.copyToOther(_:))),
      (L("対向ペインへ移動…"), #selector(BrowserWindowController.moveToOther(_:))),
    ] {
      let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
      item.target = owner
      menu.addItem(item)
    }

    menu.addItem(.separator())

    for (title, action) in [
      (L("複製"), #selector(BrowserWindowController.duplicateSelected(_:))),
      (L("名前を変更…"), #selector(BrowserWindowController.renameSelected(_:))),
      (L("ゴミ箱に入れる…"), #selector(BrowserWindowController.trashSelected(_:))),
    ] {
      let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
      item.target = owner
      menu.addItem(item)
    }
    menu.addItem(.separator())
    let terminal = NSMenuItem(title: L("Ghosttyで開く"),
      action: #selector(openSelectionInGhostty(_:)), keyEquivalent: "")
    terminal.target = self
    menu.addItem(terminal)
    return menu
  }
  func focusPane() {
    let activeChanged = owner?.activePane !== self
    owner?.activate(self)
    view.window?.makeFirstResponder(fileView)
    if activeChanged { owner?.saveState() }
  }
  func setActive(_ active: Bool) {
    isActive = active
    header.active = active
    header.setAccessibilityValue(active ? L("アクティブ") : L("非アクティブ"))
    for tab in tabBar.arrangedSubviews.compactMap({ $0 as? BrowserTabView }) {
      tab.paneActive = active
    }
  }
  private static func nativeTrashIcon(full: Bool, size: CGFloat) -> NSImage {
    let name: NSImage.Name = full ? NSImage.trashFullName : NSImage.trashEmptyName
    if let base = NSImage(named: name)?.copy() as? NSImage {
      base.size = NSSize(width: size, height: size)
      return base
    }
    let fallback = NSImage(systemSymbolName: "trash", accessibilityDescription: L("ゴミ箱")) ?? NSImage()
    fallback.size = NSSize(width: size, height: size)
    return fallback
  }
  func rebuildTabs() {
    for v in tabBar.arrangedSubviews {
      tabBar.removeArrangedSubview(v)
      v.removeFromSuperview()
    }
    for (i, tab) in tabs.enumerated() {
      let badge: NSImage?
      if let tagID = tab.activeTagID {
        badge = TagStore.shared.tag(id: tagID)?.color.dotImage(diameter: 8)
      } else if tab.isTrash {
        badge = Self.nativeTrashIcon(full: trashHasItems, size: 14)
      } else {
        badge = nil
      }
      let item = BrowserTabView(name: tab.displayName, path: tab.displayPath, index: i,
                                selected: i == tabIndex, canClose: tabs.count > 1,
                                tagDot: badge, target: self)
      item.paneActive = isActive
      tabBar.addArrangedSubview(item)
    }
    tabBar.setFrameSize(NSSize(width: tabBar.fittingSize.width, height: 32))
    tabBar.layoutSubtreeIfNeeded()
    revealSelectedTab = true
    view.needsLayout = true
  }
  @objc func showTabMenu(_ sender: NSButton) {
    let menu = NSMenu()
    for (i, tab) in tabs.enumerated() {
      let item = NSMenuItem(title: tab.displayName,
                            action: #selector(selectTab(_:)), keyEquivalent: "")
      item.tag = i
      item.target = self
      item.state = i == tabIndex ? .on : .off
      item.toolTip = tab.displayPath
      if let tagID = tab.activeTagID, let tag = TagStore.shared.tag(id: tagID) {
        item.image = tag.color.dotImage(diameter: 8)
      } else if tab.isTrash {
        item.image = Self.nativeTrashIcon(full: trashHasItems, size: 16)
      }
      menu.addItem(item)
    }
    menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.minY), in: sender)
  }
  @objc func newTab() {
    if let tagID = activeTagID {
      openTagInNewTab(tagID)
    } else if isShowingTrash {
      openTrashInNewTab()
    } else {
      openInNewTab(url)
    }
  }
  func openTrash() {
    let hadLocationFocus = pathField.currentEditor() != nil || search.currentEditor() != nil
    if case .trash = target {
      setLocationMode(search.stringValue.isEmpty ? .breadcrumb : .search)
      if hadLocationFocus && locationMode == .breadcrumb { view.window?.makeFirstResponder(fileView) }
      owner?.activate(self)
      reload()
      return
    }
    tabs[tabIndex].navigateTrash()
    search.stringValue = ""
    setLocationMode(.breadcrumb)
    if hadLocationFocus { view.window?.makeFirstResponder(fileView) }
    clearFileRows()
    reloadFileViews()
    rebuildTabs()
    reload()
    owner?.activate(self)
    owner?.saveState()
  }
  func openTrashInNewTab() {
    tabs.append(BrowserTab(trashWithFallbackFolder: url))
    tabIndex = tabs.count - 1
    changeTab()
  }
  func openInNewTab(_ folder: URL) {
    tabs.append(BrowserTab(url: folder.standardizedFileURL))
    tabIndex = tabs.count - 1
    changeTab()
  }
  func openTag(_ id: UUID) {
    guard TagStore.shared.tag(id: id) != nil else { return }
    let hadLocationFocus = pathField.currentEditor() != nil || search.currentEditor() != nil
    if case .tag(let current) = target, current == id {
      setLocationMode(search.stringValue.isEmpty ? .breadcrumb : .search)
      if hadLocationFocus && locationMode == .breadcrumb { view.window?.makeFirstResponder(fileView) }
      owner?.activate(self)
      reload()
      return
    }
    tabs[tabIndex].navigateTag(id)
    search.stringValue = ""
    resetTagFilter()
    setLocationMode(.breadcrumb)
    if hadLocationFocus { view.window?.makeFirstResponder(fileView) }
    clearFileRows()
    reloadFileViews()
    rebuildTabs()
    reload()
    owner?.activate(self)
    owner?.saveState()
  }
  func openTagInNewTab(_ id: UUID) {
    guard TagStore.shared.tag(id: id) != nil else { return }
    tabs.append(BrowserTab(tagID: id, fallbackFolder: url))
    tabIndex = tabs.count - 1
    changeTab()
  }
  func duplicateTab(at index: Int) {
    guard tabs.indices.contains(index) else { return }
    let source = tabs[index]
    let copy: BrowserTab
    if let tagID = source.activeTagID {
      copy = BrowserTab(tagID: tagID, fallbackFolder: source.lastFolderURL)
    } else if source.isTrash {
      copy = BrowserTab(trashWithFallbackFolder: source.lastFolderURL)
    } else {
      copy = BrowserTab(url: source.url)
    }
    tabs.insert(copy, at: index + 1)
    tabIndex = index + 1
    changeTab()
  }
  func selectPreviousTab() {
    guard tabs.count > 1 else { return }
    tabIndex = (tabIndex - 1 + tabs.count) % tabs.count
    changeTab()
  }
  func selectNextTab() {
    guard tabs.count > 1 else { return }
    tabIndex = (tabIndex + 1) % tabs.count
    changeTab()
  }
  func closeOtherTabs(keeping index: Int) {
    guard tabs.count > 1, tabs.indices.contains(index) else { return }
    let kept = tabs[index]
    let selectedWasKept = tabIndex == index
    for (i, tab) in tabs.enumerated() where i != index {
      closedTabs.append(tab.target)
    }
    tabs = [kept]
    tabIndex = 0
    if selectedWasKept {
      rebuildTabs()
      owner?.saveState()
    } else {
      changeTab()
    }
  }
  @objc func closeTab() {
    closeTab(at: tabIndex)
  }
  @objc func closeTabButton(_ sender: NSButton) { closeTab(at: sender.tag) }
  func closeTabAtIndex(_ index: Int) { closeTab(at: index) }
  private func closeTab(at index: Int) {
    guard tabs.count > 1, tabs.indices.contains(index) else { return }
    let selected = tabIndex == index
    closedTabs.append(tabs[index].target)
    tabs.remove(at: index)
    if index < tabIndex { tabIndex -= 1 }
    tabIndex = min(tabIndex, tabs.count - 1)
    if selected { changeTab() } else {
      rebuildTabs()
      owner?.saveState()
    }
  }
  func setPendingSelection(_ urls: Set<URL>) {
    let normalized = Set(urls.map { URL(fileURLWithPath: $0.standardizedFileURL.path) })
    pendingSessionSelection = normalized.isEmpty ? nil : normalized
  }
  func selectByPrefix(_ prefix: String) {
    guard !prefix.isEmpty,
      let index = rows.firstIndex(where: {
        $0.name.range(of: prefix, options: [.anchored, .caseInsensitive, .diacriticInsensitive, .widthInsensitive]) != nil
      })
    else { return }
    if viewMode == .list {
      table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
      table.scrollRowToVisible(index)
    } else {
      grid.applyProgrammaticSelection([index])
      scrollToRow(index)
      gridSelectionChanged()
    }
  }
  func restoreTab() {
    guard let restored = closedTabs.popLast() else { return }
    switch restored {
    case .folder(let path):
      tabs.append(BrowserTab(url: path))
    case .tag(let id):
      if TagStore.shared.tag(id: id) != nil {
        tabs.append(BrowserTab(tagID: id, fallbackFolder: url))
      } else {
        tabs.append(BrowserTab(url: url))
      }
    case .trash:
      tabs.append(BrowserTab(trashWithFallbackFolder: url))
    }
    tabIndex = tabs.count - 1
    changeTab()
  }
  @objc func selectTab(_ sender: AnyObject) {
    guard let index = (sender as? NSButton)?.tag ?? (sender as? NSMenuItem)?.tag,
          tabs.indices.contains(index) else { return }
    guard index != tabIndex else {
      owner?.activate(self)
      return
    }
    tabIndex = index
    changeTab()
  }
  func changeTab() {
    let hadLocationFocus = pathField.currentEditor() != nil || search.currentEditor() != nil
    search.stringValue = ""
    setLocationMode(.breadcrumb)
    if hadLocationFocus { view.window?.makeFirstResponder(fileView) }
    clearFileRows()
    reloadFileViews()
    rebuildTabs()
    reload()
    owner?.activate(self)
    owner?.saveState()
  }
  func navigate(_ folder: URL) {
    let dest = URL(fileURLWithPath: folder.standardizedFileURL.path)
    let hadLocationFocus = pathField.currentEditor() != nil || search.currentEditor() != nil
    if case .folder(let current) = target, dest.path == current.standardizedFileURL.path {
      setLocationMode(search.stringValue.isEmpty ? .breadcrumb : .search)
      if hadLocationFocus && locationMode == .breadcrumb { view.window?.makeFirstResponder(fileView) }
      owner?.activate(self)
      if snapshotShowHidden != showHidden {
        reload()
      } else if pendingSessionSelection != nil {
        if !listingLoading { applyFilter() }
      } else {
        reload(background: true)
      }
      return
    }
    tabs[tabIndex].navigate(dest)
    search.stringValue = ""
    setLocationMode(.breadcrumb)
    if hadLocationFocus { view.window?.makeFirstResponder(fileView) }
    clearFileRows()
    reloadFileViews()
    rebuildTabs()
    reload()
    owner?.activate(self)
    owner?.didNavigate(self)
  }
  private func nextTagInTrail(from currentID: UUID) -> UUID? {
    guard let trailID = tabs[tabIndex].tagTrail else { return nil }
    let chain = TagStore.shared.lineage(of: trailID)
    guard let idx = chain.firstIndex(where: { $0.id == currentID }), idx + 1 < chain.count else {
      return nil
    }
    return chain[idx + 1].id
  }
  @objc func back() {
    guard tabs[tabIndex].index > 0 else { return }
    tabs[tabIndex].index -= 1
    tabs[tabIndex].syncBreadcrumbTrail()
    changeTab()
  }
  @objc func forward() {
    guard tabs[tabIndex].index + 1 < tabs[tabIndex].history.count else { return }
    tabs[tabIndex].index += 1
    tabs[tabIndex].syncBreadcrumbTrail()
    changeTab()
  }
  @objc func up() {
    guard canGoUp else { return }
    switch target {
    case .folder(let current):
      let leaving = URL(fileURLWithPath: current.standardizedFileURL.path)
      setPendingSelection([leaving])
      navigate(leaving.deletingLastPathComponent())
    case .tag(let id):
      if let parentID = TagStore.shared.tag(id: id)?.parentID {
        openTag(parentID)
      }
    case .trash:
      break
    }
  }
  @objc func breadcrumbLeft() {
    up()
  }
  @objc func breadcrumbRight() {
    switch target {
    case .folder(let current):
      let trail = tabs[tabIndex].breadcrumbTrail
      if let next = BreadcrumbTrail.nextSegment(from: current, along: trail) {
        if let deeper = BreadcrumbTrail.nextSegment(from: next, along: trail) {
          setPendingSelection([deeper])
        }
        navigate(next)
      } else if selection.count == 1, let folder = selection.first, folder.isDirectory {
        navigate(folder.url)
      }
    case .tag(let id):
      if let nextTag = nextTagInTrail(from: id) {
        openTag(nextTag)
      } else if selection.count == 1, let folder = selection.first, folder.isDirectory {
        navigate(folder.url)
      }
    case .trash:
      if selection.count == 1, let folder = selection.first, folder.isDirectory {
        navigate(folder.url)
      }
    }
  }
  func updateBreadcrumb() {
    if case .trash = target {
      breadcrumbTagIDs = []
      let item = NSPathControlItem()
      item.title = L("ゴミ箱")
      item.image = Self.nativeTrashIcon(full: trashHasItems, size: 16)
      item.attributedTitle = NSAttributedString(
        string: L("ゴミ箱"),
        attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.labelColor])
      breadcrumb.url = nil
      breadcrumb.pathItems = [item]
      breadcrumb.toolTip = L("ゴミ箱") + "\n" + DirectoryService.homeTrashURL().path
      return
    }
    if case .tag(let tagID) = target {
      let store = TagStore.shared
      let displayTrailID = tabs[tabIndex].tagTrail ?? tagID
      let chain = store.lineage(of: displayTrailID)
      let currentChain = store.lineage(of: tagID)
      let useTrail = breadcrumb.pathStyle == .standard && chain.contains(where: { $0.id == tagID })
      let shown = useTrail ? chain : currentChain
      breadcrumbTagIDs = shown.map(\.id)
      let currentIndex = shown.firstIndex(where: { $0.id == tagID }) ?? (shown.count - 1)
      let items: [NSPathControlItem] = shown.enumerated().map { index, tag in
        let item = TagPathControlItem()
        item.tagID = tag.id
        item.title = tag.name
        item.image = tag.color.dotImage(diameter: 10)
        let weight: NSFont.Weight = index == currentIndex ? .semibold : .regular
        let color: NSColor =
          index == currentIndex ? .labelColor
          : index < currentIndex ? .secondaryLabelColor
          : .tertiaryLabelColor
        item.attributedTitle = NSAttributedString(
          string: tag.name,
          attributes: [.font: NSFont.systemFont(ofSize: 12, weight: weight), .foregroundColor: color])
        return item
      }
      breadcrumb.url = nil
      breadcrumb.pathItems = items
      breadcrumb.toolTip = store.fullPathName(of: tagID) + L("\n⌘Lでパスを編集 ・ ⌥←／⌥→でパンくず移動")
      return
    }
    breadcrumbTagIDs = []
    let folder = BreadcrumbTrail.normalize(url)
    if let iphoneItems = IPhoneBrowser.shared.pathItems(for: folder), !iphoneItems.isEmpty {
      let current = folder.path
      breadcrumb.url = nil
      breadcrumb.pathItems = iphoneItems.enumerated().map { index, item in
        let control = IPhonePathControlItem()
        control.folderURL = item.url
        control.title = item.title
        let weight: NSFont.Weight = item.url.standardizedFileURL.path == current ? .semibold : .regular
        let color: NSColor = item.url.standardizedFileURL.path == current ? .labelColor
          : index < iphoneItems.count - 1 ? .secondaryLabelColor : .tertiaryLabelColor
        control.attributedTitle = NSAttributedString(
          string: item.title,
          attributes: [.font: NSFont.systemFont(ofSize: 12, weight: weight), .foregroundColor: color])
        return control
      }
      breadcrumb.toolTip = iphoneItems.map(\.title).joined(separator: " / ")
        + "\n" + folder.path + L("\n⌘Lでパスを編集 ・ ⌥←／⌥→でパンくず移動")
      return
    }
    let trail = BreadcrumbTrail.normalize(tabs[tabIndex].breadcrumbTrail)
    breadcrumb.toolTip = folder.path + L("\n⌘Lでパスを編集 ・ ⌥←／⌥→でパンくず移動")
    guard breadcrumb.pathStyle == .standard else {
      breadcrumb.url = folder
      return
    }
    breadcrumb.url = trail
    let trailItems = breadcrumb.pathItems
    if let currentIndex = trailItems.firstIndex(where: { $0.url?.standardizedFileURL.path == folder.path }) {
      for (index, item) in trailItems.enumerated() {
        let weight: NSFont.Weight = index == currentIndex ? .semibold : .regular
        let color: NSColor =
          index == currentIndex ? .labelColor
          : index < currentIndex ? .secondaryLabelColor
          : .tertiaryLabelColor
        item.attributedTitle = NSAttributedString(
          string: item.title,
          attributes: [.font: NSFont.systemFont(ofSize: 12, weight: weight), .foregroundColor: color])
      }
      breadcrumb.pathItems = trailItems
    } else {
      breadcrumb.url = folder
      let items = breadcrumb.pathItems
      let lastIndex = items.count - 1
      for (index, item) in items.enumerated() {
        let weight: NSFont.Weight = index == lastIndex ? .semibold : .regular
        let color: NSColor = index == lastIndex ? .labelColor : .secondaryLabelColor
        item.attributedTitle = NSAttributedString(
          string: item.title,
          attributes: [.font: NSFont.systemFont(ofSize: 12, weight: weight), .foregroundColor: color])
      }
      if !items.isEmpty { breadcrumb.pathItems = items }
    }
  }
  func focusPath() {
    resetPathCompletion()
    owner?.activate(self)
    if locationMode == .path, let editor = pathField.currentEditor() {
      editor.string = url.path
      pathField.stringValue = url.path
      editor.selectAll(nil)
      return
    }
    pathField.stringValue = url.path
    setLocationMode(.path)
    view.window?.makeFirstResponder(pathField)
    pathField.currentEditor()?.selectAll(nil)
  }
  @objc func focusSearch() {
    owner?.activate(self)
    if locationMode == .search, let editor = search.currentEditor() {
      editor.selectAll(nil)
      return
    }
    setLocationMode(.search)
    view.window?.makeFirstResponder(search)
    search.currentEditor()?.selectAll(nil)
  }
  @objc func toggleSearch() {
    if locationMode == .search { cancelLocationEditing() } else { focusSearch() }
  }
  @objc func finishSearch() { view.window?.makeFirstResponder(fileView) }
  override func cancelOperation(_ sender: Any?) {
    _ = cancelActiveLocationEditing()
  }
  @discardableResult
  func cancelActiveLocationEditing() -> Bool {
    guard locationMode != .breadcrumb else { return false }
    cancelLocationEditing()
    return true
  }
  private func setLocationMode(_ mode: LocationMode) {
    if mode != .path { resetPathCompletion() }
    locationMode = mode
    breadcrumb.isHidden = mode != .breadcrumb
    pathField.isHidden = mode != .path
    search.isHidden = mode != .search
    searchButton?.image = NSImage(systemSymbolName: mode == .search ? "xmark" : "magnifyingglass",
                                  accessibilityDescription: nil)
    let help = mode == .search ? L("検索を閉じる Esc") : L("このフォルダを検索 ⌘F")
    searchButton?.toolTip = help
    searchButton?.setAccessibilityLabel(help)
    searchButton?.contentTintColor = mode == .search ? .controlAccentColor : .secondaryLabelColor
  }
  private func cancelLocationEditing() {
    if locationMode == .path {
      pathField.stringValue = url.path
      setLocationMode(search.stringValue.isEmpty ? .breadcrumb : .search)
    } else {
      search.stringValue = ""
      setLocationMode(.breadcrumb)
      applyFilter()
    }
    view.window?.makeFirstResponder(fileView)
  }
  func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
    guard !textView.hasMarkedText() else { return false }
    if control === pathField,
      commandSelector == #selector(NSResponder.insertTab(_:)) || commandSelector == #selector(NSResponder.insertBacktab(_:)) {
      completePath(backwards: commandSelector == #selector(NSResponder.insertBacktab(_:)))
      return true
    }
    if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
      cancelLocationEditing()
      return true
    }
    if control === pathField, commandSelector == #selector(NSResponder.insertNewline(_:)) {
      goPath()
      return true
    }
    if control === search, commandSelector == #selector(NSResponder.insertNewline(_:)) {
      finishSearch()
      return true
    }
    return false
  }
  private func resetPathCompletion() {
    pathCompletionTask?.cancel()
    pathCompletionTask = nil
    pathCompletions = nil
  }
  private func completePath(backwards: Bool) {
    let input = pathField.stringValue
    if var session = pathCompletions, session.lastValue == input, session.values.count > 1 {
      session.index = session.index < 0 ? (backwards ? session.values.count - 1 : 0)
        : (session.index + (backwards ? session.values.count - 1 : 1)) % session.values.count
      session.lastValue = session.values[session.index]
      pathCompletions = session
      applyPathCompletion(session.lastValue)
      return
    }
    pathCompletionTask?.cancel()
    let folder = url
    pathCompletionTask = Task { [weak self] in
      guard let self else { return }
      do {
        let values = try await service.completePath(input, relativeTo: folder)
        guard !Task.isCancelled, locationMode == .path, pathField.stringValue == input, url == folder else { return }
        guard let first = values.first else { NSSound.beep(); return }
        let common = values.dropFirst().reduce(first) { $0.commonPrefix(with: $1) }
        let useCommon = !backwards && values.count > 1 && common.count > input.count
        let index = useCommon ? -1 : backwards ? values.count - 1 : 0
        let value = useCommon ? common : values[index]
        pathCompletions = (values, index, value)
        applyPathCompletion(value)
      } catch {
        if !Task.isCancelled { owner?.status(errorText(error)) }
      }
    }
  }
  private func applyPathCompletion(_ value: String) {
    pathField.stringValue = value
    if let editor = pathField.currentEditor() as? NSTextView {
      editor.string = value
      editor.setSelectedRange(NSRange(location: (value as NSString).length, length: 0))
    }
  }
  func openLocation(_ location: OpenLocation) {
    _ = view
    if let index = tabs.firstIndex(where: { !$0.isVirtual && $0.url.standardizedFileURL.path == location.folder.path }) { tabIndex = index }
    else { tabs.append(BrowserTab(url: location.folder)); tabIndex = tabs.count - 1 }
    if !location.selection.isEmpty {
      resetKindFilter()
      resetTagFilter()
      if location.selection.contains(where: { $0.lastPathComponent.hasPrefix(".") }) { showHidden = true }
    }
    pendingSessionSelection = location.selection.isEmpty ? nil : Set(location.selection)
    StateStore.shared.visit(location.folder)
    owner?.sidebar.refresh()
    changeTab()
  }
  @objc func goPath() {
    let trimmed = pathField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      cancelLocationEditing()
      return
    }
    let path = NSString(string: trimmed).expandingTildeInPath
    let target = (path.hasPrefix("/") ? URL(fileURLWithPath: path) : url.appendingPathComponent(path)).standardizedFileURL
    setLocationMode(.breadcrumb)
    view.window?.makeFirstResponder(fileView)
    openDirectPath(target)
  }
  func openDirectPath(_ target: URL) {
    let expectedTab = tabIndex
    let expectedTarget = self.target
    Task { [weak self] in
      guard let self else { return }
      if let locations = try? await service.openLocations(for: [target]),
         let first = locations.first, !first.selection.isEmpty
      {
        guard tabIndex == expectedTab, self.target == expectedTarget else { return }
        search.stringValue = ""
        resetKindFilter()
        resetTagFilter()
        if first.selection.contains(where: { $0.lastPathComponent.hasPrefix(".") }) { showHidden = true }
        pendingSessionSelection = Set(first.selection)
        navigate(first.folder)
      } else {
        guard tabIndex == expectedTab, self.target == expectedTarget else { return }
        navigate(target)
      }
    }
  }
  func pathControl(_ pathControl: NSPathControl, willPopUp menu: NSMenu) {
    guard pathControl === breadcrumb else { return }
    if case .trash = target {
      menu.removeAllItems()
      let item = NSMenuItem(title: L("ゴミ箱"), action: nil, keyEquivalent: "")
      item.image = NSImage(systemSymbolName: "trash", accessibilityDescription: L("ゴミ箱"))
      item.state = .on
      menu.addItem(item)
      return
    }
    if isIPhoneLocation {
      menu.removeAllItems()
      let current = url.standardizedFileURL.path
      for item in breadcrumb.pathItems {
        let menuItem = NSMenuItem(
          title: item.title,
          action: #selector(breadcrumbIPhoneMenuSelected(_:)),
          keyEquivalent: "")
        menuItem.target = self
        menuItem.representedObject = (item as? IPhonePathControlItem)?.folderURL
        menuItem.state = (item as? IPhonePathControlItem)?.folderURL?.standardizedFileURL.path == current ? .on : .off
        menu.addItem(menuItem)
      }
      return
    }
    if case .tag(let tagID) = target {
      menu.removeAllItems()
      let chain = TagStore.shared.lineage(of: tagID)
      for tag in chain.reversed() {
        let item = NSMenuItem(
          title: tag.name,
          action: #selector(breadcrumbTagMenuSelected(_:)),
          keyEquivalent: "")
        item.target = self
        item.representedObject = tag.id.uuidString
        item.image = tag.color.dotImage(diameter: 10)
        item.state = tag.id == tagID ? .on : .off
        menu.addItem(item)
      }
      return
    }
    let chooseSelector = NSSelectorFromString("_chooseClicked:")
    for item in menu.items where item.action == chooseSelector {
      menu.removeItem(item)
    }
  }
  @objc private func breadcrumbTagMenuSelected(_ sender: NSMenuItem) {
    guard let raw = sender.representedObject as? String, let id = UUID(uuidString: raw) else { return }
    openTag(id)
    view.window?.makeFirstResponder(fileView)
  }
  @objc private func breadcrumbIPhoneMenuSelected(_ sender: NSMenuItem) {
    guard let folder = sender.representedObject as? URL else { return }
    navigate(folder)
    view.window?.makeFirstResponder(fileView)
  }
  @objc func breadcrumbClicked() {
    guard let clicked = breadcrumb.clickedPathItem else { return }
    if isShowingTag {
      if let tagID = (clicked as? TagPathControlItem)?.tagID {
        openTag(tagID)
      } else if let index = breadcrumb.pathItems.firstIndex(where: { $0 === clicked })
        ?? breadcrumb.pathItems.firstIndex(where: { $0.title == clicked.title }),
        breadcrumbTagIDs.indices.contains(index) {
        openTag(breadcrumbTagIDs[index])
      }
    } else if let folder = (clicked as? IPhonePathControlItem)?.folderURL {
      navigate(folder)
    } else if let clickedURL = clicked.url {
      navigate(clickedURL)
    }
    view.window?.makeFirstResponder(fileView)
  }
  @objc func copyFolderPath() {
    owner?.activate(self)
    NSPasteboard.general.clearContents()
    let copied = NSPasteboard.general.setString(url.path, forType: .string)
    owner?.status(copied ? L("フォルダパスをコピーしました") : L("フォルダパスをコピーできませんでした"))
  }
  @objc func refresh() {
    clearFolderSizeCache()
    reload(invalidateFolderSizes: true)
  }
  func clearFolderSizeCache() {
    folderSizeTask?.cancel()
    folderSizeTask = nil
    folderSizeRevision += 1
    folderSizeResolved.removeAll()
    folderSizePending.removeAll()
  }
  func handleFolderSizePreferenceChanged() {
    guard isViewLoaded else { return }
    if StateStore.shared.state.showsFolderSizes {
      scheduleFolderSizeCalculation()
    } else {
      folderSizeTask?.cancel()
      folderSizeTask = nil
      folderSizeRevision += 1
      folderSizePending.removeAll()
      folderSizeResolved.removeAll()
      refreshAllFolderSizeDisplays()
      updateFooter()
      if currentSortKey == "size" {
        applyFilter()
      }
    }
  }
  func folderSize(for entry: FileEntry) -> FolderSizeResult? {
    guard StateStore.shared.state.showsFolderSizes, entry.isDirectory, !entry.isSymbolicLink else { return nil }
    guard let cached = folderSizeResolved[entry.url.path], cached.modified == entry.modified else { return nil }
    return cached.result
  }
  func isFolderSizePending(for entry: FileEntry) -> Bool {
    StateStore.shared.state.showsFolderSizes && entry.isDirectory && !entry.isSymbolicLink
      && folderSizePending.contains(entry.url.path)
  }
  private func scheduleFolderSizeCalculation() {
    folderSizeTask?.cancel()
    folderSizeTask = nil
    folderSizeRevision += 1
    let token = folderSizeRevision
    guard !folderIsEjecting else { return }

    guard StateStore.shared.state.showsFolderSizes else {
      if !folderSizePending.isEmpty {
        folderSizePending.removeAll()
        refreshAllFolderSizeDisplays()
      }
      return
    }
    let sizeColumnShown = table.tableColumn(withIdentifier: .init("size"))?.isHidden == false
    guard viewMode == .tiles || sizeColumnShown || currentSortKey == "size" else {
      if !folderSizePending.isEmpty {
        folderSizePending.removeAll()
      }
      return
    }

    let validPaths = Set(allEntries.map(\.url.path)).union(rowDepths.keys.map(\.path))
    folderSizeResolved = folderSizeResolved.filter { validPaths.contains($0.key) }

    var visibleIndices = IndexSet()
    if viewMode == .list {
      let range = table.rows(in: table.visibleRect)
      if range.length > 0 {
        visibleIndices = IndexSet(integersIn: range.location..<(range.location + range.length))
      }
    } else {
      for path in grid.indexPathsForVisibleItems() {
        visibleIndices.insert(path.item)
      }
    }

    var prioritized: [(url: URL, modified: Date?)] = []
    var deferred: [(url: URL, modified: Date?)] = []
    for (index, entry) in rows.enumerated() where entry.isDirectory && !entry.isSymbolicLink {
      let path = entry.url.path
      if let existing = folderSizeResolved[path], existing.modified == entry.modified {
        continue
      }
      let item = (url: entry.url, modified: entry.modified)
      if visibleIndices.contains(index) {
        prioritized.append(item)
      } else {
        deferred.append(item)
      }
    }
    let targets = prioritized + deferred
    guard !targets.isEmpty else {
      if !folderSizePending.isEmpty {
        folderSizePending.removeAll()
        refreshAllFolderSizeDisplays()
      }
      return
    }

    folderSizeTask = Task { [weak self] in
      let cached = await FolderSizeService.shared.cachedSizes(for: targets)
      guard let self, !Task.isCancelled, self.folderSizeRevision == token else { return }

      var updatedAny = false
      var uncached: [(url: URL, modified: Date?)] = []
      for item in targets {
        let path = item.url.path
        if let hit = cached[path] {
          self.folderSizeResolved[path] = (modified: item.modified, result: hit)
          self.folderSizePending.remove(path)
          updatedAny = true
        } else {
          uncached.append(item)
        }
      }
      self.folderSizePending = Set(uncached.map(\.url.path))
      self.refreshAllFolderSizeDisplays()
      if updatedAny {
        self.updateFooter()
      }

      if !uncached.isEmpty {
        var nextIndex = 0
        await withTaskGroup(of: (String, Date?, FolderSizeResult?).self) { group in
          let initial = min(3, uncached.count)
          for _ in 0..<initial {
            let item = uncached[nextIndex]
            nextIndex += 1
            let path = item.url.path
            let mod = item.modified
            let url = item.url
            group.addTask {
              let result = try? await FolderSizeService.shared.size(
                for: url, modified: mod, skipVolumeRoots: true)
              return (path, mod, result)
            }
          }
          for await (path, mod, result) in group {
            guard !Task.isCancelled, self.folderSizeRevision == token else {
              group.cancelAll()
              return
            }
            self.folderSizePending.remove(path)
            self.folderSizeResolved[path] = (modified: mod, result: result)
            if result != nil { updatedAny = true }
            self.refreshFolderSizeDisplay(forPath: path)
            if self.selection.contains(where: { $0.url.path == path }) {
              self.updateFooter()
            }
            if nextIndex < uncached.count {
              let item = uncached[nextIndex]
              nextIndex += 1
              let nextPath = item.url.path
              let nextMod = item.modified
              let nextURL = item.url
              group.addTask {
                let nextResult = try? await FolderSizeService.shared.size(
                  for: nextURL, modified: nextMod, skipVolumeRoots: true)
                return (nextPath, nextMod, nextResult)
              }
            }
          }
        }
      }
      guard !Task.isCancelled, self.folderSizeRevision == token else { return }
      self.folderSizeTask = nil
      if updatedAny && self.currentSortKey == "size" {
        self.applyFilter()
      }
    }
  }
  private func refreshFolderSizeDisplay(forPath path: String) {
    guard let index = rows.firstIndex(where: { $0.url.path == path }) else { return }
    if viewMode == .list {
      let colIndex = table.column(withIdentifier: .init("size"))
      if colIndex >= 0 {
        table.reloadData(forRowIndexes: IndexSet(integer: index), columnIndexes: IndexSet(integer: colIndex))
      }
    } else if let tile = grid.item(at: IndexPath(item: index, section: 0)) as? FileTile {
      let entry = rows[index]
      tile.updateFolderSize(folderSize(for: entry), pending: isFolderSizePending(for: entry))
    }
  }
  private func refreshAllFolderSizeDisplays() {
    guard !rows.isEmpty else { return }
    if viewMode == .list {
      let colIndex = table.column(withIdentifier: .init("size"))
      if colIndex >= 0 {
        let dirIndices = IndexSet(rows.indices.filter { rows[$0].isDirectory && !rows[$0].isSymbolicLink })
        if !dirIndices.isEmpty {
          table.reloadData(forRowIndexes: dirIndices, columnIndexes: IndexSet(integer: colIndex))
        }
      }
    } else {
      for item in grid.visibleItems() {
        guard let tile = item as? FileTile,
              let path = grid.indexPath(for: tile),
              rows.indices.contains(path.item) else { continue }
        let entry = rows[path.item]
        if entry.isDirectory && !entry.isSymbolicLink {
          tile.updateFolderSize(folderSize(for: entry), pending: isFolderSizePending(for: entry))
        }
      }
    }
  }
  private func scheduleWatchRefresh() {
    if listingLoading { pendingWatchRefresh = true; return }
    guard watchRefreshTask == nil else { return }
    watchRefreshTask = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
      guard let self, !Task.isCancelled else { return }
      watchRefreshTask = nil
      reload(background: true)
    }
  }
  private func finishWatchRefresh() {
    listingLoading = false
    backgroundRefreshing = false
    activity.stopAnimation(nil)
    if pendingWatchRefresh {
      pendingWatchRefresh = false
      scheduleWatchRefresh()
    }
  }
  @discardableResult func stopMonitoring() -> Task<Void, Never> {
    trashPutBackTask?.cancel()
    trashPutBackTask = nil
    folderSizeTask?.cancel()
    folderSizeTask = nil
    watchRefreshTask?.cancel()
    watchRefreshTask = nil
    pendingWatchRefresh = false
    monitorTask?.cancel()
    monitorTask = nil
    let monitor = monitor
    return Task { await monitor.stop() }
  }
  func reload(background: Bool = false, invalidateFolderSizes: Bool = false) {
    // Collapsed panes create their controls lazily when first shown.
    guard isViewLoaded, !folderIsEjecting else { return }
    if background, listingLoading { pendingWatchRefresh = true; return }
    watchRefreshTask?.cancel()
    watchRefreshTask = nil
    pendingWatchRefresh = false
    loadTask?.cancel()
    if case .trash = target {
      let invalidateTargets = invalidateFolderSizes
        ? allEntries.filter { $0.isDirectory && !$0.isSymbolicLink }.map(\.url) : []
      missingTaggedCount = 0
      loadedTagPaths = []
      snapshotFolder = nil
      searchTask?.cancel()
      revision += 1
      let token = revision
      let hidden = showHidden
      updateBreadcrumb()
      updateActionButtons()
      backButton.isEnabled = tabs[tabIndex].index > 0
      forwardButton.isEnabled = tabs[tabIndex].index + 1 < tabs[tabIndex].history.count
      listingLoading = true
      backgroundRefreshing = background && !allEntries.isEmpty
      if !backgroundRefreshing {
        activity.startAnimation(nil)
        emptyOverlay.isHidden = true
        trashActionRow.isHidden = true
        footer.stringValue = L("読み込み中…")
      }
      loadTask = Task { [weak self] in
        guard let self else { return }
        do {
          if !invalidateTargets.isEmpty {
            await FolderSizeService.shared.invalidate(affecting: invalidateTargets)
            guard !Task.isCancelled && token == revision else { return }
          }
          let snapshot = try await DirectoryService().trashEntries(includingHidden: hidden)
          guard !Task.isCancelled && token == revision else { return }
          trashPermissionDenied = snapshot.permissionDenied
          trashInaccessibleCount = snapshot.inaccessibleDirectories.count
          finishWatchRefresh()
          if snapshot.permissionDenied {
            stopMonitoring()
            clearFileRows()
            reloadFileViews()
            emptyIcon.image = NSImage(systemSymbolName: "lock.shield", accessibilityDescription: nil)
            emptyLabel.stringValue = L("ゴミ箱を表示するには、システム設定の「フルディスクアクセス」左下の「＋」からCove.appを追加して許可し、再起動してください。")
            clearFilterButton.isHidden = true
            trashActionRow.isHidden = false
            emptyOverlay.isHidden = false
            updateActionButtons()
            footer.stringValue = L("フルディスクアクセスが必要です")
            footer.toolTip = footer.stringValue
            return
          }
          trashActionRow.isHidden = true
          let wasFull = trashHasItems
          trashHasItems = !snapshot.entries.isEmpty
          allEntries = snapshot.entries
          if wasFull != trashHasItems {
            updateBreadcrumb()
            rebuildTabs()
          }
          refreshTrashPutBackState()
          updateActionButtons()
          applyFilter()
          let homeTrash = DirectoryService.homeTrashURL()
          if snapshot.scannedDirectories.contains(where: { $0.standardizedFileURL.path == homeTrash.path }) {
            monitorTask?.cancel()
            let monitor = monitor
            monitorTask = Task { [weak self] in
              do {
                try await monitor.watch(homeTrash) { [weak self] in
                  Task { @MainActor [weak self] in
                    guard let self, self.isShowingTrash else { return }
                    self.scheduleWatchRefresh()
                  }
                }
              } catch {
                // Best-effort live watch for Trash.
              }
            }
          } else {
            stopMonitoring()
          }
        } catch {
          guard !Task.isCancelled && token == revision else { return }
          stopMonitoring()
          finishWatchRefresh()
          clearFileRows()
          reloadFileViews()
          emptyIcon.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
          emptyLabel.stringValue = L("ゴミ箱を読み込めません")
          clearFilterButton.isHidden = true
          trashActionRow.isHidden = false
          emptyOverlay.isHidden = false
          footer.stringValue = errorText(error)
          footer.toolTip = errorText(error)
        }
      }
      return
    }
    if case .tag(let tagID) = target {
      trashPermissionDenied = false
      trashInaccessibleCount = 0
      trashActionRow.isHidden = true
      stopMonitoring()
      snapshotFolder = nil
      searchTask?.cancel()
      revision += 1
      let token = revision
      updateBreadcrumb()
      updateActionButtons()
      backButton.isEnabled = tabs[tabIndex].index > 0
      forwardButton.isEnabled = tabs[tabIndex].index + 1 < tabs[tabIndex].history.count
      listingLoading = true
      backgroundRefreshing = false
      activity.startAnimation(nil)
      emptyOverlay.isHidden = true
      footer.stringValue = L("読み込み中…")
      let taggedPaths = TagStore.shared.paths(matching: tagID)
      let invalidateTargets = invalidateFolderSizes
        ? allEntries.filter { $0.isDirectory && !$0.isSymbolicLink }.map(\.url) : []
      loadedTagPaths = taggedPaths
      loadTask = Task { [weak self] in
        guard let self else { return }
        do {
          if !invalidateTargets.isEmpty {
            await FolderSizeService.shared.invalidate(affecting: invalidateTargets)
            guard !Task.isCancelled && token == revision else { return }
          }
          let snapshot = try await DirectoryService().taggedEntries(forPaths: taggedPaths)
          guard !Task.isCancelled && token == revision else { return }
          missingTaggedCount = snapshot.missingPaths.count
          finishWatchRefresh()
          allEntries = snapshot.entries
          applyFilter()
        } catch {
          guard !Task.isCancelled && token == revision else { return }
          finishWatchRefresh()
          clearFileRows()
          reloadFileViews()
          footer.stringValue = errorText(error)
        }
      }
      return
    }
    missingTaggedCount = 0
    loadedTagPaths = []
    trashPermissionDenied = false
    trashInaccessibleCount = 0
    trashActionRow.isHidden = true
    updateActionButtons()
    let folder = url
    let hidden = showHidden
    let quiet = background && snapshotFolder == folder && snapshotShowHidden == hidden
    if !quiet { searchTask?.cancel() }
    revision += 1
    let token = revision
    let previous = allEntries
    if locationMode != .path { pathField.stringValue = folder.path }
    updateBreadcrumb()
    copyPathButton.toolTip = L("現在のフォルダパスをコピー\n") + folder.path
    backButton.isEnabled = tabs[tabIndex].index > 0
    forwardButton.isEnabled = tabs[tabIndex].index + 1 < tabs[tabIndex].history.count
    listingLoading = true
    backgroundRefreshing = quiet
    if !quiet {
      activity.startAnimation(nil)
      emptyOverlay.isHidden = true
      footer.stringValue = L("読み込み中…")
    }
    monitorTask?.cancel()
    let monitor = monitor
    let watchesFileSystem = !IPhoneBrowser.shared.isManaged(folder)
    let watchedChildFolders = watchedChildFolders
    monitorTask = watchesFileSystem ? Task { [weak self] in
      do {
        try await monitor.watch(folder, expandedRelativePaths: { watchedChildFolders.withLock { $0 } }) { [weak self] in
          Task { @MainActor [weak self] in
            guard let self, case .folder(let current) = self.target, current == folder else { return }
            self.scheduleWatchRefresh()
          }
        }
      } catch {
        guard !Task.isCancelled else { return }
        self?.owner?.status(L("監視: %@", errorText(error)))
      }
    } : nil
    let invalidateTargets = invalidateFolderSizes
      ? ([folder] + allEntries.filter { $0.isDirectory && !$0.isSymbolicLink }.map(\.url) + Array(expandedFolders))
      : []
    loadTask = Task { [weak self] in
      guard let self else { return }
      do {
        if !invalidateTargets.isEmpty {
          await FolderSizeService.shared.invalidate(affecting: invalidateTargets)
          guard !Task.isCancelled && token == revision else { return }
        }
        let service = DirectoryService()
        let entries: [FileEntry]?
        if quiet {
          entries = try await service.changedEntries(at: folder, includingHidden: hidden, previous: previous)
        } else {
          entries = try await service.entries(at: folder, includingHidden: hidden)
        }
        guard !Task.isCancelled && token == revision else { return }
        if !expandedFolders.isEmpty {
          await FolderSizeService.shared.invalidate(affecting: [folder])
          guard !Task.isCancelled && token == revision else { return }
          clearFolderSizeCache()
        } else if quiet, entries != nil {
          await FolderSizeService.shared.invalidate(affecting: [folder])
          guard !Task.isCancelled && token == revision else { return }
        }
        snapshotFolder = folder
        snapshotShowHidden = hidden
        finishWatchRefresh()
        if let entries { allEntries = entries }
        childListings.removeAll()
        if entries != nil || !expandedFolders.isEmpty || pendingTagFilterRefresh {
          pendingTagFilterRefresh = false
          applyFilter()
        } else {
          updateFooter()
        }
      } catch {
        guard !Task.isCancelled && token == revision else { return }
        snapshotFolder = nil
        finishWatchRefresh()
        clearFileRows()
        reloadFileViews()
        let trashDenied = DirectoryService.isPathInTrash(folder) && DirectoryService.isTrashPermissionError(error)
        emptyIcon.image = NSImage(
          systemSymbolName: trashDenied ? "lock.shield" : "exclamationmark.triangle",
          accessibilityDescription: nil)
        emptyLabel.stringValue = trashDenied
          ? L("ゴミ箱を表示するには、システム設定の「フルディスクアクセス」左下の「＋」からCove.appを追加して許可し、再起動してください。")
          : L("このフォルダを読み込めません")
        clearFilterButton.isHidden = true
        trashActionRow.isHidden = !trashDenied
        emptyOverlay.isHidden = false
        footer.stringValue = trashDenied ? L("フルディスクアクセスが必要です") : errorText(error)
        footer.toolTip = errorText(error)
      }
    }
  }
  func controlTextDidBeginEditing(_ obj: Notification) { owner?.activate(self) }
  func controlTextDidEndEditing(_ obj: Notification) {
    if obj.object as? NSTextField === pathField, locationMode == .path {
      pathField.stringValue = url.path
      setLocationMode(search.stringValue.isEmpty ? .breadcrumb : .search)
    }
  }
  func controlTextDidChange(_ obj: Notification) {
    if obj.object as? NSTextField === pathField { resetPathCompletion() }
    if obj.object as? NSSearchField === search {
      pendingExcludedSelectionFallback = nil
      applyFilter(debounce: allEntries.count > 2000)
    }
  }
  func applyFilter(debounce: Bool = false) {
    searchTask?.cancel()
    pendingTagFilterRefresh = false
    filterRevision += 1
    let token = filterRevision
    let entries = allEntries
    let query = search.stringValue
    let kind = kindFilter
    let tagMatcher = currentTagFilterMatcher()
    let sortKey = table.sortDescriptors.first?.key
    let ascending = table.sortDescriptors.first?.ascending ?? true
    let showTree = showsFolderDisclosure
    let expanded = showTree ? expandedFolders : []
    let cached = childListings
    let rootFolder = url
    let hidden = showHidden
    let sizesForSort: [String: Int64] = StateStore.shared.state.showsFolderSizes
      ? folderSizeResults.mapValues(\.bytes) : [:]
    searchTask = Task { [weak self] in
      if debounce {
        do { try await Task.sleep(for: .milliseconds(70)) } catch { return }
      }
      guard let self else { return }
      do {
        let filtered = showTree
          ? entries
          : try await service.filtered(in: entries, query: query, kind: kind, tag: tagMatcher)
        let sorted: [FileEntry]
        if let sortKey, !(sortKey == "name" && ascending) {
          sorted = try await service.sorted(
            entries: filtered, by: sortKey, ascending: ascending, folderSizes: sizesForSort)
        } else {
          sorted = filtered
        }
        var tree = try await InlineFolderRows.build(
          roots: sorted, rootFolder: rootFolder, expanded: expanded, cached: cached, service: service,
          includingHidden: hidden, sortKey: sortKey, ascending: ascending, folderSizes: sizesForSort)
        var counts: (matches: Int, total: Int)?
        if showTree, kind != .all || tagMatcher.isActive {
          let total = tree.entries.count
          counts = (try tree.retainMatches(kind, tag: tagMatcher), total)
        }
        guard !Task.isCancelled && token == filterRevision else { return }
        inlineFilterCounts = counts
        if showTree {
          expandedFolders = Set(tree.listings.keys)
          childListings = tree.listings
          if let folder = requestedDisclosure, let listing = tree.listings[folder] {
            if let status = listing.statusKey { owner?.status(folder.lastPathComponent + " · " + L(status)) }
            requestedDisclosure = nil
          }
        }
        let stillInitialLoading = listingLoading && !backgroundRefreshing
        let hadPendingSessionSelection = !stillInitialLoading && pendingSessionSelection != nil
        let fallback = stillInitialLoading ? nil : pendingExcludedSelectionFallback
        let selected = stillInitialLoading ? Set(selection.map(\.url)) : (pendingSessionSelection ?? Set(selection.map(\.url)))
        if !stillInitialLoading {
          pendingSessionSelection = nil
          pendingExcludedSelectionFallback = nil
        }
        let hadFileViewFocus = isFileViewOrDescendant(view.window?.firstResponder)
        rows = tree.entries
        rowDepths = tree.depths
        var resolvedSelection = selected
        var revealIndex: Int?
        let survivingIndices = rows.indices.filter { resolvedSelection.contains(rows[$0].url) }
        if survivingIndices.isEmpty,
           !hadPendingSessionSelection,
           let fallback,
           let nextIndex = Self.fallbackSelectionIndex(
             previousRowURLs: fallback.previousRowURLs,
             anchorIndex: fallback.anchorIndex,
             newRowURLs: rows.map(\.url))
        {
          resolvedSelection = [rows[nextIndex].url]
          revealIndex = nextIndex
        } else if hadPendingSessionSelection, let index = survivingIndices.first {
          revealIndex = index
        }
        reloadFileViews(preserving: resolvedSelection)
        if let revealIndex {
          scrollToRow(revealIndex)
        }
        if !stillInitialLoading,
           hadFileViewFocus || (fallback?.restoreFocus == true && shouldRestoreFileViewFocusAfterTagMutation())
        {
          if view.window?.firstResponder !== fileView {
            view.window?.makeFirstResponder(fileView)
          }
        }
        let isFiltered = !query.isEmpty || kind != .all || tagMatcher.isActive
        trashActionRow.isHidden = true
        if isShowingTag && !isFiltered && rows.isEmpty && missingTaggedCount > 0 {
          emptyIcon.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
          emptyLabel.stringValue = L("タグ付けされた%@件の項目が見つかりません", String(missingTaggedCount))
        } else if isShowingTrash && !isFiltered && rows.isEmpty {
          emptyIcon.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
          emptyLabel.stringValue = L("ゴミ箱は空です")
        } else {
          emptyIcon.image = NSImage(
            systemSymbolName: isFiltered ? "line.3.horizontal.decrease.circle" : (isShowingTag ? "tag" : "folder"),
            accessibilityDescription: nil)
          emptyLabel.stringValue = isFiltered ? L("一致する項目がありません")
            : (isShowingTag ? L("このタグに項目がありません") : L("このフォルダは空です"))
        }
        clearFilterButton.isHidden = !isFiltered
        emptyOverlay.isHidden = stillInitialLoading || !rows.isEmpty
        updateFooter()
        if isShowingTrash { updateTrashRestoreButton() }
        owner?.selectionChanged(self)
        if !stillInitialLoading {
          scheduleFolderSizeCalculation()
        }
      } catch { if !Task.isCancelled { footer.stringValue = errorText(error) } }
    }
  }
  func updateFooter() {
    if listingLoading && !backgroundRefreshing { footer.stringValue = L("読み込み中…"); return }
    let items = selection
    let topLevel = topLevelSelection
    let selectedDirs = topLevel.filter { $0.isDirectory && !$0.isSymbolicLink }
    let includeFolders = StateStore.shared.state.showsFolderSizes
      && !selectedDirs.isEmpty
      && selectedDirs.allSatisfy { folderSize(for: $0) != nil }
    let sizeItems = includeFolders ? topLevel : items
    let bytes = sizeItems.reduce(Int64(0)) { total, item in
      if item.isSymbolicLink { return total }
      if item.isDirectory {
        return total + (includeFolders ? (folderSize(for: item)?.bytes ?? 0) : 0)
      }
      return total + item.size
    }
    let isFiltered = !search.stringValue.isEmpty || kindFilter != .all || tagFilter != .all
    let matches = inlineFilterCounts?.matches ?? rows.count
    let total = inlineFilterCounts?.total ?? allEntries.count
    let countText = isFiltered && matches != total
      ? L("%@ / %@項目", matches.formatted(), total.formatted())
      : L("%@項目", matches.formatted())
    let tagFilterSuffix: String
    switch tagFilter {
    case .all:
      tagFilterSuffix = ""
    case .untagged:
      tagFilterSuffix = " · " + L("タグなし項目")
    case .tag(let filterID):
      tagFilterSuffix = TagStore.shared.tag(id: filterID).map { " · " + L("タグ: %@", $0.name) } ?? ""
    }
    let tagSuffix: String
    if let tagID = activeTagID, let tag = TagStore.shared.tag(id: tagID) {
      let missing = missingTaggedCount > 0 ? L(" ・ %@件見つかりません", String(missingTaggedCount)) : ""
      tagSuffix = " · " + L("タグ: %@", tag.name) + missing
    } else if isShowingTrash {
      let extra = trashInaccessibleCount > 0
        ? L(" ・ %@ボリューム読取不可", String(trashInaccessibleCount)) : ""
      tagSuffix = " · " + L("ゴミ箱") + extra
    } else {
      tagSuffix = ""
    }
    footer.stringValue =
      countText
      + (items.isEmpty
        ? ""
        : L(" ・ %@選択 ・ %@", String(items.count), ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)))
      + (showHidden && !isShowingTag ? L(" ・ 隠し項目表示") : "")
      + (kindFilter == .all ? "" : " · " + L(kindFilter.title))
      + tagFilterSuffix
      + tagSuffix
    footer.toolTip = footer.stringValue
  }
  func handleTagsChanged(isVisible: Bool = true) {
    guard isViewLoaded else { return }
    let store = TagStore.shared
    var tagFilterReset = false
    if case .tag(let filteredID) = tagFilter, store.tag(id: filteredID) == nil {
      tagFilter = .all
      tagFilterReset = true
    }
    syncTagFilterControl()
    var activeTargetChanged = false
    var anyTabChanged = false
    for (i, tab) in tabs.enumerated() {
      if tab.pruneDeletedTags(using: store) {
        anyTabChanged = true
        if i == tabIndex { activeTargetChanged = true }
      }
    }
    if activeTargetChanged {
      search.stringValue = ""
      setLocationMode(.breadcrumb)
      clearFileRows()
      reloadFileViews()
      rebuildTabs()
      if isVisible { reload() } else { stopMonitoring() }
      if owner?.activePane === self { owner?.activate(self) }
      owner?.saveState()
      return
    }
    if let tagID = activeTagID {
      rebuildTabs()
      updateBreadcrumb()
      let nextPaths = store.paths(matching: tagID)
      if nextPaths != loadedTagPaths {
        captureExcludedSelectionFallbackIfNeeded()
        if isVisible { reload() }
      } else if tagFilter != .all || tagFilterReset {
        if tagFilter != .all { captureExcludedSelectionFallbackIfNeeded() }
        if isVisible { applyFilter() } else { pendingTagFilterRefresh = true }
      } else {
        updateFooter()
        refreshVisibleTagDots()
      }
      if tagFilterReset { owner?.saveState() }
      return
    }
    if anyTabChanged || tabs.contains(where: { $0.activeTagID != nil }) { rebuildTabs() }
    if tagFilter != .all || tagFilterReset {
      if tagFilter != .all { captureExcludedSelectionFallbackIfNeeded() }
      if isVisible {
        applyFilter()
      } else {
        pendingTagFilterRefresh = true
      }
      if tagFilterReset { owner?.saveState() }
    } else if isVisible {
      refreshVisibleTagDots()
    }
  }
  private func refreshVisibleTagDots() {
    let store = TagStore.shared
    table.enumerateAvailableRowViews { [weak self] rowView, row in
      guard let self, self.rows.indices.contains(row) else { return }
      let entry = self.rows[row]
      let itemTags = store.tags(forPath: entry.url.path)
      for cell in rowView.subviews.compactMap({ $0 as? NameTableCellView }) {
        cell.tagDots.colors = itemTags.map(\.color)
        cell.toolTip = itemTags.isEmpty
          ? entry.url.path
          : entry.url.path + "\n" + itemTags.map { store.fullPathName(of: $0.id) }.joined(separator: ", ")
      }
    }
    for item in grid.visibleItems() {
      (item as? FileTile)?.refreshTags()
    }
  }
  private func clearFileRows() {
    searchTask?.cancel()
    pendingExcludedSelectionFallback = nil
    allEntries = []
    rows = []
    resetDisclosure()
  }
  private func resetDisclosure() {
    expandedFolders.removeAll()
    childListings.removeAll()
    rowDepths.removeAll()
    inlineFilterCounts = nil
    requestedDisclosure = nil
  }
  func canRevealListedItem(_ item: URL) -> Bool {
    guard !isVirtualLocation else { return false }
    let parent = item.deletingLastPathComponent().path
    return parent == url.standardizedFileURL.path
      || (showsFolderDisclosure && expandedFolders.contains { $0.path == parent })
  }
  func migrateExpandedFolders(from oldURL: URL, to newURL: URL) {
    guard !expandedFolders.isEmpty else { return }
    let oldPath = oldURL.standardizedFileURL.path
    let newPath = newURL.standardizedFileURL.path
    guard oldPath != newPath else { return }
    let prefix = oldPath == "/" ? "/" : oldPath + "/"
    var updated = Set<URL>()
    var changed = false
    for folder in expandedFolders {
      let path = folder.standardizedFileURL.path
      if path == oldPath {
        updated.insert(URL(fileURLWithPath: newPath))
        changed = true
      } else if path.hasPrefix(prefix) {
        let rel = String(path.dropFirst(prefix.count))
        let dest = newPath == "/" ? "/" + rel : newPath + "/" + rel
        updated.insert(URL(fileURLWithPath: dest))
        changed = true
      } else {
        updated.insert(folder)
      }
    }
    if changed {
      expandedFolders = updated
      childListings.removeAll()
    }
  }
  private func selectListedRow(_ index: Int) {
    table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
    table.scrollRowToVisible(index)
  }
  private func navigateDisclosure(expand: Bool) -> Bool {
    guard showsFolderDisclosure else { return false }
    if !expand, table.selectedRowIndexes.isEmpty, !expandedFolders.isEmpty {
      let matcher = currentTagFilterMatcher()
      rows.removeAll {
        rowDepths[$0.url] != nil
          || (kindFilter != .all && !kindFilter.includes($0))
          || (matcher.isActive && !matcher.includes($0))
      }
      resetDisclosure()
      pendingSessionSelection = nil
      reloadFileViews()
      updateFooter()
      applyFilter()
      return true
    }
    guard table.selectedRowIndexes.count == 1, rows.indices.contains(table.selectedRow) else { return false }
    let index = table.selectedRow
    let entry = rows[index]
    let depth = rowDepths[entry.url] ?? 0
    if expand {
      guard entry.isDirectory, !entry.isSymbolicLink else { return false }
      if !expandedFolders.contains(entry.url) {
        toggleDisclosure(entry.url)
      } else if rows.indices.contains(index + 1), rowDepths[rows[index + 1].url] == depth + 1 {
        selectListedRow(index + 1)
      }
    } else if expandedFolders.contains(entry.url) {
      toggleDisclosure(entry.url)
    } else {
      let parentPath = entry.url.deletingLastPathComponent().path
      guard depth > 0, let parent = rows[..<index].lastIndex(where: { $0.url.path == parentPath }) else { return false }
      selectListedRow(parent)
    }
    return true
  }
  private func toggleDisclosure(_ folder: URL) {
    guard showsFolderDisclosure, !folderIsEjecting,
          let index = rows.firstIndex(where: { $0.url == folder && $0.isDirectory && !$0.isSymbolicLink }) else { return }
    view.window?.makeFirstResponder(table)
    if expandedFolders.remove(folder) != nil {
      let prefix = folder.path + "/"
      expandedFolders = expandedFolders.filter { !$0.path.hasPrefix(prefix) }
      childListings = childListings.filter { $0.key != folder && !$0.key.path.hasPrefix(prefix) }
      requestedDisclosure = nil
      let end = rows[(index + 1)...].firstIndex { (rowDepths[$0.url] ?? 0) <= (rowDepths[folder] ?? 0) } ?? rows.endIndex
      if index + 1 < end {
        var selected = Set(selection.map(\.url))
        let selectedCount = selected.count
        for row in rows[(index + 1)..<end] {
          selected.remove(row.url)
          rowDepths.removeValue(forKey: row.url)
        }
        if selected.count < selectedCount { selected.insert(folder) }
        rows.removeSubrange((index + 1)..<end)
        reloadFileViews(preserving: selected)
        updateFooter()
        owner?.selectionChanged(self)
      }
    } else {
      expandedFolders.insert(folder)
      requestedDisclosure = folder
    }
    if let column = table.tableColumns.firstIndex(where: { $0.identifier.rawValue == "name" }),
       let cell = table.view(atColumn: column, row: index, makeIfNecessary: false) as? NameTableCellView {
      configureDisclosure(cell, entry: rows[index])
    }
    applyFilter()
  }
  private func configureDisclosure(_ cell: NameTableCellView, entry: FileEntry) {
    let expandable = showsFolderDisclosure && entry.isDirectory && !entry.isSymbolicLink
    let expanded = expandable && expandedFolders.contains(entry.url)
    let label = expanded ? L("フォルダを閉じる: %@", entry.name) : L("フォルダを展開: %@", entry.name)
    let loading = expanded && childListings[entry.url] == nil
    let status = loading ? "読み込み中…" : expanded ? childListings[entry.url]?.statusKey : nil
    cell.disclosureInset?.constant = showsFolderDisclosure ? CGFloat(2 + min(rowDepths[entry.url] ?? 0, 5) * 12) : -14
    cell.disclosure.isHidden = !expandable
    let symbol = loading ? "ellipsis" : expanded ? "chevron.down" : "chevron.right"
    cell.disclosure.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    cell.disclosure.setAccessibilityLabel(label)
    cell.disclosure.toolTip = status.map { L($0) } ?? label
    cell.disclosure.setAccessibilityHelp(cell.disclosure.toolTip)
    cell.toggleDisclosure = expandable ? { [weak self] in self?.toggleDisclosure(entry.url) } : nil
  }
  func tableView(
    _ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]
  ) {
    guard !updatingSortDescriptors else { return }
    pendingExcludedSelectionFallback = nil
    applyFilter()
    owner?.saveState()
  }
  func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
  func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
    let identifier = NSUserInterfaceItemIdentifier("FileRow")
    let view = (tableView.makeView(withIdentifier: identifier, owner: self) as? FileRowView) ?? FileRowView()
    view.identifier = identifier
    return view
  }
  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView?
  {
    guard rows.indices.contains(row), let id = tableColumn?.identifier else { return nil }
    let e = rows[row]
    let cell = (table.makeView(withIdentifier: id, owner: self) as? NSTableCellView) ?? makeCell(id)
    let nameSize: CGFloat = density < 30 ? 12 : density > 30 ? 15 : 13
    let detailSize = nameSize - 1
    let monospaced = id.rawValue == "size" || id.rawValue == "created" || id.rawValue == "modified"
    cell.textField?.font = id.rawValue == "name" ? .systemFont(ofSize: nameSize)
      : monospaced ? .monospacedDigitSystemFont(ofSize: detailSize, weight: .regular)
      : .systemFont(ofSize: detailSize)
    let itemTags = id.rawValue == "name" ? TagStore.shared.tags(forPath: e.url.path) : []
    switch id.rawValue {
    case "name":
      cell.textField?.stringValue = e.name
      if let nameCell = cell as? NameTableCellView {
        let iconSize: CGFloat = density < 30 ? 16 : density > 30 ? 26 : 20
        nameCell.setIconSize(iconSize)
        configureDisclosure(nameCell, entry: e)
        nameCell.tagDots.colors = itemTags.map(\.color)
      }
      (cell.imageView as? ThumbnailImageView)?.configure(e)
    case "size":
      if e.isSymbolicLink {
        cell.textField?.stringValue = "—"
        cell.textField?.textColor = .secondaryLabelColor
      } else if e.isDirectory {
        if let measured = folderSize(for: e) {
          let formatted = ByteCountFormatter.string(fromByteCount: measured.bytes, countStyle: .file)
          cell.textField?.stringValue = measured.isPartial ? "≥ " + formatted : formatted
          cell.textField?.textColor = .secondaryLabelColor
        } else if isFolderSizePending(for: e) {
          cell.textField?.stringValue = "…"
          cell.textField?.textColor = .tertiaryLabelColor
        } else {
          cell.textField?.stringValue = "—"
          cell.textField?.textColor = .secondaryLabelColor
        }
      } else {
        cell.textField?.stringValue = ByteCountFormatter.string(fromByteCount: e.size, countStyle: .file)
        cell.textField?.textColor = .secondaryLabelColor
      }
    case "kind": cell.textField?.stringValue = L(e.kind)
    case "created":
      cell.textField?.stringValue = e.created.map { Self.dateFormatter.string(from: $0) } ?? "—"
    default:
      cell.textField?.stringValue = e.modified.map { Self.dateFormatter.string(from: $0) } ?? "—"
    }
    if id.rawValue == "created" || id.rawValue == "modified" {
      cell.toolTip = "\(id.rawValue == "created" ? L("作成日時") : L("更新日時")): \(cell.textField?.stringValue ?? "—")\n\(e.url.path)"
    } else if id.rawValue == "size", e.isDirectory, !e.isSymbolicLink, let measured = folderSize(for: e) {
      let exact = L("%@ バイト", measured.bytes.formatted())
      var tip = L("%@（%@ファイル）", exact, measured.fileCount.formatted())
      if measured.isPartial {
        tip += "\n" + L("一部のサブフォルダは読み取れませんでした")
      }
      cell.toolTip = tip + "\n" + e.url.path
    } else if !itemTags.isEmpty {
      let names = itemTags.map { TagStore.shared.fullPathName(of: $0.id) }.joined(separator: ", ")
      cell.toolTip = e.url.path + "\n" + names
    } else { cell.toolTip = e.url.path }
    return cell
  }
  static let dateFormatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "yyyy/MM/dd HH:mm"
    return f
  }()
  func makeCell(_ id: NSUserInterfaceItemIdentifier) -> NSTableCellView {
    let cell = id.rawValue == "name" ? NameTableCellView() : NSTableCellView()
    cell.clipsToBounds = true
    cell.identifier = id
    let label = NSTextField(labelWithString: "")
    label.font = .systemFont(ofSize: 13)
    label.lineBreakMode = .byTruncatingMiddle
    label.maximumNumberOfLines = 1
    label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    label.translatesAutoresizingMaskIntoConstraints = false
    cell.textField = label
    cell.addSubview(label)
    if let nameCell = cell as? NameTableCellView {
      let icon = ThumbnailImageView()
      icon.translatesAutoresizingMaskIntoConstraints = false
      icon.imageScaling = .scaleProportionallyDown
      icon.wantsLayer = true
      icon.layer?.cornerRadius = 3
      icon.layer?.masksToBounds = true
      cell.imageView = icon
      cell.addSubview(icon)
      let width = icon.widthAnchor.constraint(equalToConstant: 20)
      let height = icon.heightAnchor.constraint(equalToConstant: 20)
      nameCell.iconWidth = width
      nameCell.iconHeight = height
      let disclosure = nameCell.disclosure
      disclosure.translatesAutoresizingMaskIntoConstraints = false
      cell.addSubview(disclosure)
      let inset = disclosure.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2)
      nameCell.disclosureInset = inset
      let dots = nameCell.tagDots
      dots.translatesAutoresizingMaskIntoConstraints = false
      dots.setContentHuggingPriority(.required, for: .horizontal)
      dots.setContentCompressionResistancePriority(.required, for: .horizontal)
      cell.addSubview(dots)
      NSLayoutConstraint.activate([
        inset,
        disclosure.widthAnchor.constraint(equalToConstant: 16),
        disclosure.heightAnchor.constraint(equalToConstant: 16),
        disclosure.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        icon.leadingAnchor.constraint(equalTo: disclosure.trailingAnchor),
        width,
        height,
        icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
        dots.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 4),
        dots.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
        dots.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
      ])
    } else {
      label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2).isActive = true
      label.textColor = .secondaryLabelColor
      if id.rawValue == "size" {
        label.alignment = .right
        label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
      } else { label.font = .systemFont(ofSize: 12) }
      NSLayoutConstraint.activate([
        label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
        label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
      ])
    }
    return cell
  }
  func tableViewSelectionDidChange(_ notification: Notification) {
    guard viewMode == .list, !restoringSelection else { return }
    updateFooter()
    updateTrashRestoreButton()
    owner?.selectionChanged(self)
  }
  func tableView(_ tableView: NSTableView, didRemove rowView: NSTableRowView, forRow row: Int) {
    for cell in rowView.subviews.compactMap({ $0 as? NSTableCellView }) {
      (cell.imageView as? ThumbnailImageView)?.suspend()
    }
  }
  @objc func tableDoubleClicked() {
    guard table.clickedRow >= 0 else { return }
    openSelected()
  }
  @objc func openSelected() {
    if let first = selection.first, selection.count == 1, first.isDirectory {
      navigate(first.url)
    } else if let owner {
      owner.openEntries(selection)
    } else {
      for entry in selection { NSWorkspace.shared.open(entry.url) }
    }
  }
  func copyToPasteboard() {
    let urls = topLevelSelection.map(\.url)
    guard !urls.isEmpty else { return }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.writeObjects(urls as [NSURL])
    owner?.status(L("%@項目をコピーしました", String(urls.count)))
  }
  func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
    rows.indices.contains(row) ? rows[row].name : nil
  }
  func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting?
  { rows.indices.contains(row) ? rows[row].url as NSURL : nil }
  func shouldAcceptDrop(_ urls: [URL], into target: URL) -> Bool {
    guard owner?.busy != true, !urls.isEmpty else { return false }
    if IPhoneBrowser.shared.isManaged(target) { return false }
    if isShowingTag { return true }
    if isShowingTrash { return !urls.allSatisfy { DirectoryService.isPathInTrash($0) } }
    let destinationPath = target.standardizedFileURL.path
    // Refuse drops onto self, into a dragged folder's own descendant, or when every item already lives there.
    let standardized = urls.map(\.standardizedFileURL)
    if standardized.contains(where: {
      let p = $0.path
      return destinationPath == p || (p != "/" && destinationPath.hasPrefix(p + "/"))
    }) { return false }
    if standardized.allSatisfy({ $0.deletingLastPathComponent().path == destinationPath }) { return false }
    return true
  }
  private func assignDroppedURLs(_ urls: [URL], toTag tagID: UUID) {
    guard let tag = TagStore.shared.tag(id: tagID) else { return }
    let added = TagStore.shared.assign(tagID: tagID, to: urls.map(\.path))
    if added > 0 {
      owner?.status(L("タグ「%@」を%@項目に付与しました", tag.name, String(added)))
    } else {
      owner?.status(L("選択項目にはすでにタグ「%@」が付与されています", tag.name))
    }
  }
  func tableView(
    _ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int,
    proposedDropOperation dropOperation: NSTableView.DropOperation
  ) -> NSDragOperation {
    guard let urls = info.draggingPasteboard.readObjects(
      forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty
    else { return [] }
    if isShowingTag {
      tableView.setDropRow(-1, dropOperation: .above)
      return owner?.busy == true ? [] : .copy
    }
    if isShowingTrash {
      tableView.setDropRow(-1, dropOperation: .above)
      let ok = owner?.busy != true && !urls.allSatisfy { DirectoryService.isPathInTrash($0) }
      return ok ? .copy : []
    }
    if dropOperation == .on, rows.indices.contains(row), rows[row].isDirectory {
      return shouldAcceptDrop(urls, into: rows[row].url) ? .copy : []
    }
    tableView.setDropRow(-1, dropOperation: .above)
    return shouldAcceptDrop(urls, into: url) ? .copy : []
  }
  func tableView(
    _ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int,
    dropOperation: NSTableView.DropOperation
  ) -> Bool {
    guard
      let urls = info.draggingPasteboard.readObjects(
        forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty
    else { return false }
    if let tagID = activeTagID {
      owner?.activate(self)
      assignDroppedURLs(urls, toTag: tagID)
      return true
    }
    if isShowingTrash {
      guard owner?.busy != true, !urls.allSatisfy({ DirectoryService.isPathInTrash($0) }) else { return false }
      owner?.activate(self)
      owner?.trashDroppedURLs(urls)
      return true
    }
    let destination =
      (dropOperation == .on && rows.indices.contains(row) && rows[row].isDirectory)
      ? rows[row].url : url
    guard shouldAcceptDrop(urls, into: destination) else { return false }
    owner?.activate(self)
    owner?.transfer(urls, to: destination, moving: false)
    return true
  }
  func setDensity(_ requested: Double) {
    let height = [24.0, 30.0, 38.0].contains(requested) ? requested : 30
    let selected = Set(selection.map(\.url))
    // The density also sets typography and tile size and is persisted in workspaces.
    density = height
    table.rowHeight = height == 24 ? 20 : height == 38 ? 31 : 24
    if let layout = grid.collectionViewLayout as? LeadingGridLayout {
      layout.itemSize = LeadingGridLayout.tileSize(for: height)
      layout.invalidateLayout()
    }
    reloadFileViews(preserving: selected)
    if let first = rows.firstIndex(where: { selected.contains($0.url) }) {
      scrollToRow(first)
    }
  }
  private func restoreDisplay(_ saved: SavedPane) {
    setDensity(saved.rowHeight ?? 30)
    if let visible = saved.visibleColumns {
      for column in table.tableColumns {
        column.isHidden = column.identifier.rawValue != "name" && !visible.contains(column.identifier.rawValue)
      }
    } else {
      for column in table.tableColumns { column.isHidden = !["name", "size"].contains(column.identifier.rawValue) }
    }
    if let key = saved.sortKey, BrowserColumn(rawValue: key) != nil {
      setSortDescriptorsQuietly([NSSortDescriptor(key: key, ascending: saved.sortAscending ?? true)])
    } else {
      setSortDescriptorsQuietly([NSSortDescriptor(key: "name", ascending: true)])
    }
  }
  func suspendWhenHidden() {
    loadTask?.cancel()
    loadTask = nil
    searchTask?.cancel()
    searchTask = nil
    pathCompletionTask?.cancel()
    pathCompletionTask = nil
    stopMonitoring()
    pendingWatchRefresh = false
    finishWatchRefresh()
    if isViewLoaded { suspendVisibleThumbnails() }
  }
  func escapeEjectedVolume(to fallback: URL) {
    let dest = URL(fileURLWithPath: fallback.standardizedFileURL.path)
    tabs[tabIndex].navigate(dest)
    snapshotFolder = nil
    guard isViewLoaded else { return }
    suspendWhenHidden()
    search.stringValue = ""
    setLocationMode(.breadcrumb)
    clearFileRows()
    reloadFileViews()
    rebuildTabs()
    updateBreadcrumb()
    updateActionButtons()
  }
  func teardown() {
    suspendWhenHidden()
  }
  private var folderIsEjecting: Bool {
    !isVirtualLocation && owner?.isOnEjectingVolume(url) == true
  }

  func releaseVolumeHandles() -> Task<Void, Never> {
    let reads = [loadTask, searchTask, pathCompletionTask, monitorTask, folderSizeTask]
    for task in reads { task?.cancel() }
    let stopped = stopMonitoring()
    finishWatchRefresh()
    suspendVisibleThumbnails()
    return Task {
      await stopped.value
      for task in reads { await task?.value }
    }
  }
  func restoreSession(from old: PaneController, isVisible: Bool = true) {
    tabs = old.tabs
    tabIndex = min(max(0, old.tabIndex), max(0, tabs.count - 1))
    closedTabs = old.closedTabs
    guard old.isViewLoaded else { return }
    _ = view
    search.stringValue = old.search.stringValue
    let oldSelection = Set(old.selection.map(\.url))
    pendingSessionSelection = oldSelection.isEmpty ? nil : oldSelection
    setLocationMode(old.locationMode == .search ? .search : .breadcrumb)
    rebuildTabs()
    if isVisible {
      reload()
    } else {
      suspendWhenHidden()
      snapshotFolder = nil
      updateBreadcrumb()
      updateActionButtons()
    }
  }
  func applySaved(_ saved: SavedPane, loadIfHidden: Bool = true) {
    let fallback = FileManager.default.homeDirectoryForCurrentUser
    let restoredTabs = saved.paths.isEmpty ? [BrowserTab(url: fallback)] : saved.paths.map { BrowserTab(url: URL(fileURLWithPath: $0)) }
    let restoredIndex = min(max(0, saved.selectedTab), restoredTabs.count - 1)
    let restoredViewMode = saved.viewMode.flatMap(BrowserViewMode.init(rawValue:)) ?? .list
    let restoredKind = saved.kindFilter.flatMap(FileKindFilter.init(rawValue:)) ?? .all
    let restoredTag = Self.resolvedTagFilter(from: saved.tagFilter)
    if !isViewLoaded && !loadIfHidden {
      initialDisplay = saved
      tabs = restoredTabs
      tabIndex = restoredIndex
      closedTabs = []
      showHidden = saved.showHidden
      viewMode = restoredViewMode
      kindFilter = restoredKind
      tagFilter = restoredTag
      return
    }
    loadViewIfNeeded()
    suspendVisibleThumbnails()
    searchTask?.cancel()
    filterRevision += 1
    clearFileRows()
    tabs = restoredTabs
    tabIndex = restoredIndex
    closedTabs = []
    showHidden = saved.showHidden
    viewMode = restoredViewMode
    kindFilter = restoredKind
    tagFilter = restoredTag
    viewModeControl.selectedSegment = viewMode == .list ? 0 : 1
    kindFilterControl.selectItem(at: FileKindFilter.allCases.firstIndex(of: kindFilter) ?? 0)
    kindFilterControl.contentTintColor = kindFilter == .all ? nil : .controlAccentColor
    syncTagFilterControl()
    search.stringValue = ""
    setLocationMode(.breadcrumb)
    restoreDisplay(saved)
    contentScroll.hasHorizontalScroller = viewMode == .list
    contentScroll.documentView = fileView
    if viewMode == .tiles {
      grid.setFrameSize(NSSize(width: contentScroll.contentSize.width, height: contentScroll.contentSize.height))
      grid.collectionViewLayout?.invalidateLayout()
    } else {
      table.sizeLastColumnToFit()
    }
    reloadFileViews()
    rebuildTabs()
    if loadIfHidden {
      reload()
    } else {
      suspendWhenHidden()
      snapshotFolder = nil
      updateBreadcrumb()
      updateActionButtons()
    }
  }
  var saved: SavedPane {
    SavedPane(paths: tabs.map { $0.url.path }, selectedTab: tabIndex, showHidden: showHidden,
      viewMode: viewMode.rawValue, kindFilter: kindFilter.rawValue,
      rowHeight: isViewLoaded ? density : initialDisplay?.rowHeight,
      sortKey: isViewLoaded ? table.sortDescriptors.first?.key : initialDisplay?.sortKey,
      sortAscending: isViewLoaded ? table.sortDescriptors.first?.ascending : initialDisplay?.sortAscending,
      visibleColumns: isViewLoaded ? table.tableColumns.filter { !$0.isHidden }.map { $0.identifier.rawValue }
        : initialDisplay?.visibleColumns,
      tagFilter: tagFilter == .all ? nil : tagFilter.storageValue)
  }
}

@MainActor private final class TagPathControlItem: NSPathControlItem {
  var tagID: UUID?
}

@MainActor private final class IPhonePathControlItem: NSPathControlItem {
  var folderURL: URL?
}

@MainActor private final class NameTableCellView: NSTableCellView {
  let tagDots = TagDotsView()
  let disclosure = NSButton()
  var disclosureInset: NSLayoutConstraint?
  var toggleDisclosure: (() -> Void)?
  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    disclosure.isBordered = false
    disclosure.imagePosition = .imageOnly
    disclosure.symbolConfiguration = .init(pointSize: 9, weight: .semibold)
    disclosure.target = self
    disclosure.action = #selector(toggleFolder)
  }
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
  @objc private func toggleFolder() { toggleDisclosure?() }
  var iconWidth: NSLayoutConstraint?
  var iconHeight: NSLayoutConstraint?
  func setIconSize(_ size: CGFloat) {
    if iconWidth?.constant != size { iconWidth?.constant = size }
    if iconHeight?.constant != size { iconHeight?.constant = size }
  }
}

/// Creating/stopping an FSEvents stream may wait on filesystem access. Keep it off MainActor
/// and retain the same stream when only the directory contents change.
private actor PaneFolderMonitor {
  private var folder: URL?
  private var watcher: FolderWatcher?

  func watch(
    _ url: URL, expandedRelativePaths: @escaping @Sendable () -> Set<String> = { [] },
    onChange: @escaping @Sendable () -> Void
  ) throws {
    try Task.checkCancellation()
    if folder == url, watcher != nil { return }
    watcher = nil
    folder = nil
    watcher = try FolderWatcher(url: url, expandedRelativePaths: expandedRelativePaths, onChange: onChange)
    folder = url
  }

  func stop() {
    watcher = nil
    folder = nil
  }
}
