import AppKit
import CoveCore

@MainActor final class BrowserTab {
  var history: [URL]
  var index: Int = 0
  var url: URL { history[index] }
  init(url: URL) { history = [url] }
  func navigate(_ url: URL) {
    if self.url == url { return }
    history = Array(history.prefix(index + 1))
    history.append(url)
    index += 1
  }
}
@MainActor
final class PaneController: NSViewController, NSTableViewDataSource, NSTableViewDelegate,
  NSSearchFieldDelegate, NSTextFieldDelegate
{
  weak var owner: BrowserWindowController?
  let number: Int
  var tabs: [BrowserTab]
  var tabIndex: Int
  var closedTabs: [URL] = []
  var showHidden: Bool
  var url: URL { tabs[tabIndex].url }
  var selection: [FileEntry] {
    table.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0] : nil }
  }
  var allEntries: [FileEntry] = []
  var rows: [FileEntry] = []
  var revision = 0
  var filterRevision = 0
  let table = FileTable()
  let pathField = NSTextField()
  let search = NSSearchField()
  let breadcrumb = NSPathControl()
  let footer = NSTextField(labelWithString: "読み込み中…")
  let emptyLabel = NSTextField(labelWithString: "")
  let activity = NSProgressIndicator()
  let tabBar = NSStackView()
  let activeStrip = NSView()
  private var watcher: FolderWatcher?
  private var loadTask: Task<Void, Never>?
  private var searchTask: Task<Void, Never>?
  private let service = DirectoryService()
  private var backButton: NSButton!
  private var forwardButton: NSButton!
  private var upButton: NSButton!
  init(number: Int, saved: SavedPane?, initial: URL) {
    self.number = number
    let paths = saved?.paths ?? []
    tabs =
      paths.isEmpty
      ? [BrowserTab(url: initial)] : paths.map { BrowserTab(url: URL(fileURLWithPath: $0)) }
    tabIndex = min(max(0, saved?.selectedTab ?? 0), tabs.count - 1)
    showHidden = saved?.showHidden ?? false
    super.init(nibName: nil, bundle: nil)
  }
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
  override func loadView() {
    view = NSView()
    view.wantsLayer = true
    activeStrip.wantsLayer = true
    activeStrip.translatesAutoresizingMaskIntoConstraints = false
    tabBar.orientation = .horizontal
    tabBar.spacing = 2
    tabBar.alignment = .centerY
    tabBar.distribution = .fill
    backButton = symbolButton("chevron.left", "戻る ⌘[", target: self, action: #selector(back))
    forwardButton = symbolButton("chevron.right", "進む ⌘]", target: self, action: #selector(forward))
    upButton = symbolButton("arrow.up", "親フォルダ ⌘↑", target: self, action: #selector(up))
    pathField.placeholderString = "フォルダパスを入力 ⌘L"
    pathField.font = .systemFont(ofSize: 12)
    pathField.target = self
    pathField.action = #selector(goPath)
    pathField.setAccessibilityLabel("フォルダパス ペイン\(number)")
    let refresh = symbolButton(
      "arrow.clockwise", "再読み込み ⌘R", target: self, action: #selector(refresh))
    let nav = horizontal([backButton, forwardButton, upButton, pathField, refresh], spacing: 4)
    pathField.setContentHuggingPriority(.defaultLow, for: .horizontal)
    search.placeholderString = "名前で検索"
    search.delegate = self
    search.sendsSearchStringImmediately = true
    search.setAccessibilityLabel("名前検索 ペイン\(number)")
    breadcrumb.pathStyle = .standard
    breadcrumb.target = self
    breadcrumb.action = #selector(breadcrumbClicked)
    breadcrumb.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    search.widthAnchor.constraint(equalToConstant: 150).isActive = true
    let pathRow = horizontal([breadcrumb, search], spacing: 10)
    breadcrumb.setContentHuggingPriority(.defaultLow, for: .horizontal)
    let scroll = NSScrollView()
    scroll.hasVerticalScroller = true
    scroll.hasHorizontalScroller = true
    scroll.autohidesScrollers = true
    scroll.borderType = .noBorder
    table.headerView = NSTableHeaderView()
    table.usesAlternatingRowBackgroundColors = true
    table.style = .fullWidth
    table.rowHeight = 28
    table.intercellSpacing = NSSize(width: 10, height: 2)
    table.allowsMultipleSelection = true
    table.allowsEmptySelection = true
    table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
    table.allowsColumnReordering = true
    table.allowsColumnResizing = true
    let columns: [(String, String, CGFloat)] = [
      ("name", "名前", 190), ("size", "容量", 85), ("kind", "種類", 75), ("modified", "更新日時", 135),
    ]
    for (id, title, width) in columns {
      let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
      c.title = title
      c.width = width
      c.minWidth = id == "name" ? 160 : 60
      c.sortDescriptorPrototype = NSSortDescriptor(key: id, ascending: true)
      c.isHidden = ["kind", "modified"].contains(id)
      table.addTableColumn(c)
    }
    table.dataSource = self
    table.delegate = self
    table.target = self
    table.doubleAction = #selector(openSelected)
    table.setAccessibilityLabel("ファイル一覧 ペイン\(number)")
    table.activate = { [weak self] in if let self { self.owner?.activate(self) } }
    table.preview = { [weak self] in self?.owner?.quickLook(nil) }
    table.renameItem = { [weak self] in self?.owner?.renameSelected(nil) }
    table.openItem = { [weak self] in self?.openSelected() }
    table.copyFiles = { [weak self] in self?.copyToPasteboard() }
    table.pasteFiles = { [weak self] in self?.owner?.pasteFiles(nil) }
    table.trashFiles = { [weak self] in self?.owner?.trashSelected(nil) }
    table.parent = { [weak self] in self?.up() }
    table.registerForDraggedTypes([.fileURL])
    table.setDraggingSourceOperationMask(.copy, forLocal: true)
    table.setDraggingSourceOperationMask(.copy, forLocal: false)
    table.menu = makeContextMenu()
    scroll.documentView = table
    footer.font = .systemFont(ofSize: 11)
    footer.textColor = .secondaryLabelColor
    footer.lineBreakMode = .byTruncatingMiddle
    activity.style = .spinning
    activity.controlSize = .small
    activity.isDisplayedWhenStopped = false
    let footerRow = horizontal([footer, activity])
    footer.setContentHuggingPriority(.defaultLow, for: .horizontal)
    let stack = NSStackView(views: [tabBar, nav, pathRow, scroll, footerRow])
    stack.orientation = .vertical
    stack.alignment = .width
    stack.spacing = 8
    stack.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(stack)
    view.addSubview(activeStrip)
    emptyLabel.textColor = .secondaryLabelColor
    emptyLabel.font = .systemFont(ofSize: 13)
    emptyLabel.translatesAutoresizingMaskIntoConstraints = false
    emptyLabel.isHidden = true
    view.addSubview(emptyLabel)
    NSLayoutConstraint.activate([
      activeStrip.topAnchor.constraint(equalTo: view.topAnchor),
      activeStrip.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      activeStrip.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      activeStrip.heightAnchor.constraint(equalToConstant: 2),
      stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 10),
      stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
      stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
      stack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -8),
      tabBar.heightAnchor.constraint(equalToConstant: 28),
      nav.heightAnchor.constraint(equalToConstant: 28),
      pathRow.heightAnchor.constraint(equalToConstant: 24),
      footerRow.heightAnchor.constraint(equalToConstant: 20),
      emptyLabel.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
      emptyLabel.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
    ])
    rebuildTabs()
    reload()
  }
  func makeContextMenu() -> NSMenu {
    let menu = NSMenu()
    let items: [(String, Selector)] = [
      ("開く", #selector(BrowserWindowController.openSelected(_:))),
      ("このアプリケーションで開く…", #selector(BrowserWindowController.openWith(_:))),
      ("Quick Look", #selector(BrowserWindowController.quickLook(_:))),
      ("絶対パスをコピー", #selector(BrowserWindowController.copyPaths(_:))),
      ("コピー", #selector(BrowserWindowController.copyFiles(_:))),
      ("対向ペインへコピー", #selector(BrowserWindowController.copyToOther(_:))),
      ("複製", #selector(BrowserWindowController.duplicateSelected(_:))),
      ("名前を変更…", #selector(BrowserWindowController.renameSelected(_:))),
      ("ゴミ箱に入れる…", #selector(BrowserWindowController.trashSelected(_:))),
    ]
    for (title, action) in items {
      let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
      item.target = owner
      menu.addItem(item)
    }
    return menu
  }
  func setActive(_ active: Bool) {
    activeStrip.layer?.backgroundColor =
      (active ? NSColor.controlAccentColor : NSColor.separatorColor).cgColor
  }
  func rebuildTabs() {
    for v in tabBar.arrangedSubviews {
      tabBar.removeArrangedSubview(v)
      v.removeFromSuperview()
    }
    for (i, tab) in tabs.enumerated() {
      let name = tab.url.lastPathComponent.isEmpty ? "/" : tab.url.lastPathComponent
      let button = NSButton(title: name, target: self, action: #selector(selectTab(_:)))
      button.tag = i
      button.bezelStyle = .texturedRounded
      button.state = i == tabIndex ? .on : .off
      button.setButtonType(.pushOnPushOff)
      button.font = .systemFont(ofSize: 11, weight: i == tabIndex ? .semibold : .regular)
      button.lineBreakMode = .byTruncatingMiddle
      button.toolTip = tab.url.path
      button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      tabBar.addArrangedSubview(button)
    }
    tabBar.addArrangedSubview(
      symbolButton("plus", "新規タブ ⌘T", target: self, action: #selector(newTab)))
    if tabs.count > 1 {
      tabBar.addArrangedSubview(
        symbolButton("xmark", "タブを閉じる ⌘W", target: self, action: #selector(closeTab)))
    }
    let spacer = NSView()
    spacer.setContentHuggingPriority(.init(1), for: .horizontal)
    tabBar.addArrangedSubview(spacer)
  }
  @objc func newTab() {
    tabs.append(BrowserTab(url: url))
    tabIndex = tabs.count - 1
    changeTab()
  }
  @objc func closeTab() {
    guard tabs.count > 1 else { return }
    closedTabs.append(url)
    tabs.remove(at: tabIndex)
    tabIndex = min(tabIndex, tabs.count - 1)
    changeTab()
  }
  func restoreTab() {
    guard let path = closedTabs.popLast() else { return }
    tabs.append(BrowserTab(url: path))
    tabIndex = tabs.count - 1
    changeTab()
  }
  @objc func selectTab(_ sender: NSButton) {
    tabIndex = sender.tag
    changeTab()
  }
  func changeTab() {
    search.stringValue = ""
    allEntries = []
    rows = []
    table.reloadData()
    rebuildTabs()
    reload()
    owner?.activate(self)
    owner?.saveState()
  }
  func navigate(_ folder: URL) {
    tabs[tabIndex].navigate(folder.standardizedFileURL)
    search.stringValue = ""
    allEntries = []
    rows = []
    table.reloadData()
    rebuildTabs()
    reload()
    owner?.activate(self)
    owner?.didNavigate(self)
  }
  @objc func back() {
    guard tabs[tabIndex].index > 0 else { return }
    tabs[tabIndex].index -= 1
    changeTab()
  }
  @objc func forward() {
    guard tabs[tabIndex].index + 1 < tabs[tabIndex].history.count else { return }
    tabs[tabIndex].index += 1
    changeTab()
  }
  @objc func up() { navigate(url.deletingLastPathComponent()) }
  @objc func goPath() {
    let path = NSString(string: pathField.stringValue).expandingTildeInPath
    let target = path.hasPrefix("/") ? URL(fileURLWithPath: path) : url.appendingPathComponent(path)
    navigate(target)
    view.window?.makeFirstResponder(table)
  }
  @objc func breadcrumbClicked() {
    if let path = breadcrumb.clickedPathItem?.url { navigate(path) }
  }
  @objc func refresh() { reload() }
  func reload() {
    loadTask?.cancel()
    searchTask?.cancel()
    revision += 1
    let token = revision
    let folder = url
    let hidden = showHidden
    pathField.stringValue = folder.path
    breadcrumb.url = folder
    backButton.isEnabled = tabs[tabIndex].index > 0
    forwardButton.isEnabled = tabs[tabIndex].index + 1 < tabs[tabIndex].history.count
    activity.startAnimation(nil)
    emptyLabel.isHidden = true
    footer.stringValue = "読み込み中…"
    watcher = nil
    do {
      watcher = try FolderWatcher(url: folder) { [weak self] in
        Task { @MainActor [weak self] in self?.reload() }
      }
    } catch { owner?.status("監視: \(error.localizedDescription)") }
    loadTask = Task { [weak self] in
      guard let self else { return }
      do {
        let entries = try await service.entries(at: folder, includingHidden: hidden)
        guard !Task.isCancelled && token == revision else { return }
        allEntries = entries
        activity.stopAnimation(nil)
        applyFilter()
      } catch {
        guard !Task.isCancelled && token == revision else { return }
        allEntries = []
        rows = []
        table.reloadData()
        activity.stopAnimation(nil)
        emptyLabel.stringValue = "このフォルダを読み込めません"
        emptyLabel.isHidden = false
        footer.stringValue = error.localizedDescription
        footer.toolTip = error.localizedDescription
      }
    }
  }
  func controlTextDidBeginEditing(_ obj: Notification) { owner?.activate(self) }
  func controlTextDidChange(_ obj: Notification) {
    if obj.object as? NSSearchField === search { applyFilter() }
  }
  func applyFilter() {
    searchTask?.cancel()
    filterRevision += 1
    let token = filterRevision
    let entries = allEntries
    let query = search.stringValue
    let selected = Set(selection.map(\.url))
    let sortKey = table.sortDescriptors.first?.key
    let ascending = table.sortDescriptors.first?.ascending ?? true
    searchTask = Task { [weak self] in
      guard let self else { return }
      do {
        let filtered = try await service.search(in: entries, query: query)
        let sorted: [FileEntry]
        if let sortKey {
          sorted = try await service.sorted(entries: filtered, by: sortKey, ascending: ascending)
        } else {
          sorted = filtered
        }
        guard !Task.isCancelled && token == filterRevision else { return }
        rows = sorted
        table.reloadData()
        table.selectRowIndexes(
          IndexSet(rows.indices.filter { selected.contains(rows[$0].url) }),
          byExtendingSelection: false)
        emptyLabel.stringValue = query.isEmpty ? "このフォルダは空です" : "一致する項目がありません"
        emptyLabel.isHidden = !rows.isEmpty
        updateFooter()
        owner?.selectionChanged(self)
      } catch { if !Task.isCancelled { footer.stringValue = error.localizedDescription } }
    }
  }
  func updateFooter() {
    let items = selection
    let bytes = items.reduce(Int64(0)) { $0 + ($1.isDirectory ? 0 : $1.size) }
    footer.stringValue =
      "\(rows.count.formatted())項目"
      + (items.isEmpty
        ? ""
        : " ・ \(items.count)選択 ・ \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))")
      + (showHidden ? " ・ 隠し項目表示" : "")
  }
  func tableView(
    _ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]
  ) { applyFilter() }
  func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView?
  {
    guard rows.indices.contains(row), let id = tableColumn?.identifier else { return nil }
    let e = rows[row]
    let cell = (table.makeView(withIdentifier: id, owner: self) as? NSTableCellView) ?? makeCell(id)
    switch id.rawValue {
    case "name":
      cell.textField?.stringValue = e.name
      cell.imageView?.image = NSWorkspace.shared.icon(forFile: e.url.path)
    case "size":
      cell.textField?.stringValue =
        e.isDirectory ? "—" : ByteCountFormatter.string(fromByteCount: e.size, countStyle: .file)
    case "kind": cell.textField?.stringValue = e.kind
    default:
      cell.textField?.stringValue = e.modified.map { Self.dateFormatter.string(from: $0) } ?? "—"
    }
    cell.toolTip = e.url.path
    return cell
  }
  static let dateFormatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "yyyy/MM/dd HH:mm"
    return f
  }()
  func makeCell(_ id: NSUserInterfaceItemIdentifier) -> NSTableCellView {
    let cell = NSTableCellView()
    cell.identifier = id
    let label = NSTextField(labelWithString: "")
    label.font = .systemFont(ofSize: 12)
    label.lineBreakMode = .byTruncatingMiddle
    label.translatesAutoresizingMaskIntoConstraints = false
    cell.textField = label
    cell.addSubview(label)
    if id.rawValue == "name" {
      let icon = NSImageView()
      icon.translatesAutoresizingMaskIntoConstraints = false
      icon.imageScaling = .scaleProportionallyDown
      cell.imageView = icon
      cell.addSubview(icon)
      NSLayoutConstraint.activate([
        icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
        icon.widthAnchor.constraint(equalToConstant: 20),
        icon.heightAnchor.constraint(equalToConstant: 20),
        icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
      ])
    } else {
      label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2).isActive = true
      label.textColor = .secondaryLabelColor
    }
    NSLayoutConstraint.activate([
      label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
      label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
    ])
    return cell
  }
  func tableViewSelectionDidChange(_ notification: Notification) {
    updateFooter()
    owner?.selectionChanged(self)
  }
  @objc func openSelected() {
    if let first = selection.first, selection.count == 1, first.isDirectory {
      navigate(first.url)
    } else {
      for entry in selection { NSWorkspace.shared.open(entry.url) }
    }
  }
  func copyToPasteboard() {
    let urls = selection.map(\.url)
    guard !urls.isEmpty else { return }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.writeObjects(urls as [NSURL])
    owner?.status("\(urls.count)項目をコピーしました")
  }
  func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting?
  { rows[row].url as NSURL }
  func tableView(
    _ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int,
    proposedDropOperation dropOperation: NSTableView.DropOperation
  ) -> NSDragOperation {
    tableView.setDropRow(-1, dropOperation: .above)
    return info.draggingPasteboard.canReadObject(
      forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) ? .copy : []
  }
  func tableView(
    _ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int,
    dropOperation: NSTableView.DropOperation
  ) -> Bool {
    guard
      let urls = info.draggingPasteboard.readObjects(
        forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty
    else { return false }
    owner?.activate(self)
    owner?.transfer(urls, to: url, moving: false)
    return true
  }
  var saved: SavedPane {
    SavedPane(paths: tabs.map { $0.url.path }, selectedTab: tabIndex, showHidden: showHidden)
  }
}
