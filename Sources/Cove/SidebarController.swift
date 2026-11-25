import AppKit

@MainActor private final class SidebarTable: NSTableView {
  var openSelected: (() -> Void)?
  override func keyDown(with event: NSEvent) {
    let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
    if (event.keyCode == 36 || event.keyCode == 76) && mods.isEmpty {
      openSelected?()
      return
    }
    super.keyDown(with: event)
  }
}

@MainActor
final class SidebarController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
  struct Row {
    var title: String
    var symbol: String
    var url: URL?
    var offersFavoriteAddition = false
    var favoritePath: String?
    var isRecent = false
  }
  weak var owner: BrowserWindowController?
  let table: NSTableView = SidebarTable()
  var rows: [Row] = []
  override func loadView() {
    let effect = NSVisualEffectView()
    effect.material = .sidebar
    effect.blendingMode = .behindWindow
    view = effect
    let scroll = NSScrollView()
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.drawsBackground = false
    scroll.translatesAutoresizingMaskIntoConstraints = false
    table.headerView = nil
    table.style = .sourceList
    table.backgroundColor = .clear
    table.rowHeight = 32
    table.focusRingType = .none
    let column = NSTableColumn(identifier: .init("location"))
    table.addTableColumn(column)
    table.dataSource = self
    table.delegate = self
    table.target = self
    table.action = #selector(go)
    (table as? SidebarTable)?.openSelected = { [weak self] in self?.go() }
    table.registerForDraggedTypes([.fileURL])
    table.menu = NSMenu()
    table.menu?.delegate = self
    table.setAccessibilityLabel(L("場所"))
    scroll.documentView = table
    view.addSubview(scroll)
    NSLayoutConstraint.activate([
      scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4),
      scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -4),
      scroll.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
      scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -8),
    ])
    refresh()
  }
  func refresh() {
    let home = FileManager.default.homeDirectoryForCurrentUser
    rows = [
      Row(title: L("よく使う項目"), symbol: "", url: nil), Row(title: L("ホーム"), symbol: "house", url: home),
    ]
    for (name, folder, symbol) in [
      (L("デスクトップ"), "Desktop", "menubar.dock.rectangle"), (L("書類"), "Documents", "doc"),
      (L("ダウンロード"), "Downloads", "arrow.down.circle"), (L("ピクチャ"), "Pictures", "photo.on.rectangle"),
    ] {
      rows.append(Row(title: name, symbol: symbol, url: home.appendingPathComponent(folder)))
    }
    rows.append(Row(title: L("お気に入り"), symbol: "", url: nil, offersFavoriteAddition: true))
    for path in StateStore.shared.state.favorites {
      let url = URL(fileURLWithPath: path)
      rows.append(Row(title: url.lastPathComponent.isEmpty ? "/" : url.lastPathComponent,
                      symbol: "star", url: url, favoritePath: path))
    }
    rows.append(Row(title: L("場所"), symbol: "", url: nil))
    for volume in FileManager.default.mountedVolumeURLs(
      includingResourceValuesForKeys: [.volumeNameKey, .volumeIsInternalKey],
      options: [.skipHiddenVolumes]) ?? []
    {
      let values = try? volume.resourceValues(forKeys: [.volumeNameKey, .volumeIsInternalKey])
      rows.append(
        Row(
          title: values?.volumeName ?? volume.lastPathComponent,
          symbol: values?.volumeIsInternal == false ? "externaldrive" : "internaldrive", url: volume
        ))
    }
    if !StateStore.shared.state.recent.isEmpty {
      rows.append(Row(title: L("最近のフォルダ"), symbol: "", url: nil, isRecent: true))
      for path in StateStore.shared.state.recent.prefix(6) {
        let url = URL(fileURLWithPath: path)
        rows.append(
          Row(
            title: url.lastPathComponent.isEmpty ? "/" : url.lastPathComponent, symbol: "clock",
            url: url, isRecent: true))
      }
    }
    table.reloadData()
    if let url = owner?.activePane.url { selectLocation(url) }
  }
  func selectLocation(_ url: URL) {
    let targetPath = url.standardizedFileURL.path
    let index = rows.firstIndex { $0.url?.standardizedFileURL.path == targetPath }
    table.selectRowIndexes(index.map { IndexSet(integer: $0) } ?? [], byExtendingSelection: false)
  }
  func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
  func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { rows[row].url == nil }
  func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
    rows[row].url != nil
  }
  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView?
  {
    let data = rows[row]
    if data.url == nil {
      let text = NSTextField(labelWithString: data.title)
      text.font = .systemFont(ofSize: 11, weight: .semibold)
      text.textColor = .secondaryLabelColor
      if data.offersFavoriteAddition {
        text.toolTip = L("フォルダをここへドロップして追加")
        let add = symbolButton("plus", L("お気に入りフォルダを追加"), target: self, action: #selector(addFavoriteFolder))
        add.bezelStyle = .inline
        add.showsBorderOnlyWhileMouseInside = true
        add.symbolConfiguration = .init(pointSize: 11, weight: .medium)
        add.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
          add.widthAnchor.constraint(equalToConstant: 22),
          add.heightAnchor.constraint(equalToConstant: 22),
        ])
        text.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        return horizontal([text, NSView(), add], spacing: 4)
      }
      return text
    }
    let cell = NSTableCellView()
    cell.toolTip = data.url?.path
    let icon = NSImageView(
      image: NSImage(systemSymbolName: data.symbol, accessibilityDescription: nil) ?? NSImage())
    icon.contentTintColor = .controlAccentColor
    icon.translatesAutoresizingMaskIntoConstraints = false
    let text = NSTextField(labelWithString: data.title)
    text.font = .systemFont(ofSize: 13)
    text.lineBreakMode = .byTruncatingMiddle
    text.translatesAutoresizingMaskIntoConstraints = false
    cell.addSubview(icon)
    cell.addSubview(text)
    var textTrailing = cell.trailingAnchor
    if let path = data.favoritePath {
      let remove = FavoriteRemoveButton(
        image: NSImage(systemSymbolName: "xmark", accessibilityDescription: L("お気に入りから削除")) ?? NSImage(),
        target: self, action: #selector(removeFavoriteButton(_:)))
      remove.favoritePath = path
      remove.toolTip = L("お気に入りから削除")
      remove.setAccessibilityLabel(L("お気に入りから削除") + ": " + data.title)
      remove.bezelStyle = .inline
      remove.isBordered = true
      remove.showsBorderOnlyWhileMouseInside = true
      remove.symbolConfiguration = .init(pointSize: 9, weight: .medium)
      remove.contentTintColor = .secondaryLabelColor
      remove.translatesAutoresizingMaskIntoConstraints = false
      cell.addSubview(remove)
      NSLayoutConstraint.activate([
        remove.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
        remove.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        remove.widthAnchor.constraint(equalToConstant: 20),
        remove.heightAnchor.constraint(equalToConstant: 22),
      ])
      textTrailing = remove.leadingAnchor
    }
    NSLayoutConstraint.activate([
      icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
      icon.widthAnchor.constraint(equalToConstant: 16),
      icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
      text.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
      text.trailingAnchor.constraint(equalTo: textTrailing, constant: -4),
      text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
    ])
    return cell
  }
  @objc func go() {
    let i = table.selectedRow
    if rows.indices.contains(i), let url = rows[i].url {
      owner?.activePane.navigate(url)
      if let pane = owner?.activePane { owner?.window?.makeFirstResponder(pane.fileView) }
    }
  }
  @objc private func openRowInNewTab(_ sender: NSMenuItem) {
    guard let url = sender.representedObject as? URL, let owner else { return }
    owner.activePane.openInNewTab(url)
    owner.window?.makeFirstResponder(owner.activePane.fileView)
  }
  @objc private func openRowInGhostty(_ sender: NSMenuItem) {
    guard let url = sender.representedObject as? URL else { return }
    owner?.openGhostty(at: url)
  }
  @objc private func copyRowPath(_ sender: NSMenuItem) {
    guard let url = sender.representedObject as? URL else { return }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(url.path, forType: .string)
    owner?.status(L("フォルダパスをコピーしました"))
  }
  @objc private func clearRecentFolders(_ sender: Any?) {
    StateStore.shared.state.recent = []
    StateStore.shared.save()
    refresh()
    owner?.status(L("最近のフォルダをクリアしました"))
  }
  @objc private func addFavoriteFolder() { owner?.chooseFavoriteFolders(nil) }
  @objc private func removeFavoriteButton(_ sender: FavoriteRemoveButton) { removeFavorite(path: sender.favoritePath) }
  @objc private func removeFavoriteMenuItem(_ sender: NSMenuItem) {
    if let path = sender.representedObject as? String { removeFavorite(path: path) }
  }
  private func removeFavorite(path: String) {
    let store = StateStore.shared
    guard store.state.favorites.contains(path) else { return }
    store.state.favorites.removeAll { $0 == path }
    store.save()
    refresh()
    owner?.updateToolbar()
    owner?.status(L("お気に入りから削除しました"))
  }

  private var favoriteDropRows: ClosedRange<Int>? {
    guard let first = rows.firstIndex(where: { $0.offersFavoriteAddition }) else { return nil }
    let end = rows[(first + 1)...].firstIndex(where: { $0.url == nil }) ?? rows.count
    return first...end
  }
  func tableView(_ tableView: NSTableView, validateDrop info: any NSDraggingInfo,
                 proposedRow row: Int, proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
    guard let range = favoriteDropRows,
          favoriteDropURLs(info.draggingPasteboard, sourceOperations: info.draggingSourceOperationMask,
            row: row, operation: operation) != nil else { return [] }
    tableView.setDropRow(range.upperBound, dropOperation: .above)
    return .copy
  }
  func favoriteDropURLs(_ pasteboard: NSPasteboard, sourceOperations: NSDragOperation,
                       row: Int, operation: NSTableView.DropOperation) -> [URL]? {
    guard let range = favoriteDropRows, range.contains(row),
          operation == .above || row < range.upperBound,
          sourceOperations.contains(.copy),
          let urls = pasteboard.readObjects(forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty else { return nil }
    return urls
  }
  func tableView(_ tableView: NSTableView, acceptDrop info: any NSDraggingInfo,
                 row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
    guard let owner,
          let urls = favoriteDropURLs(info.draggingPasteboard, sourceOperations: info.draggingSourceOperationMask,
            row: row, operation: dropOperation) else { return false }
    owner.addFavoriteFolders(urls)
    return true
  }
}

extension SidebarController: NSMenuDelegate {
  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()
    let row = table.clickedRow
    guard rows.indices.contains(row) else { return }
    let data = rows[row]
    if let url = data.url {
      let openTab = NSMenuItem(title: L("新しいタブで開く"), action: #selector(openRowInNewTab(_:)), keyEquivalent: "")
      openTab.target = self
      openTab.representedObject = url
      menu.addItem(openTab)

      let terminal = NSMenuItem(title: L("Ghosttyで開く"), action: #selector(openRowInGhostty(_:)), keyEquivalent: "")
      terminal.target = self
      terminal.representedObject = url
      menu.addItem(terminal)

      let copyPath = NSMenuItem(title: L("パスをコピー"), action: #selector(copyRowPath(_:)), keyEquivalent: "")
      copyPath.target = self
      copyPath.representedObject = url
      menu.addItem(copyPath)
    }
    if let path = data.favoritePath {
      if !menu.items.isEmpty { menu.addItem(.separator()) }
      let item = NSMenuItem(title: L("お気に入りから削除"), action: #selector(removeFavoriteMenuItem(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = path
      menu.addItem(item)
    }
    if data.isRecent && !StateStore.shared.state.recent.isEmpty {
      if !menu.items.isEmpty { menu.addItem(.separator()) }
      let clear = NSMenuItem(title: L("最近のフォルダをクリア"), action: #selector(clearRecentFolders(_:)), keyEquivalent: "")
      clear.target = self
      menu.addItem(clear)
    }
  }
}

@MainActor private final class FavoriteRemoveButton: NSButton {
  var favoritePath = ""
}
