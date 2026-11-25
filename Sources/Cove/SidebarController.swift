import AppKit

@MainActor
final class SidebarController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
  struct Row {
    var title: String
    var symbol: String
    var url: URL?
    var offersFavoriteAddition = false
  }
  weak var owner: BrowserWindowController?
  let table = NSTableView()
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
    table.registerForDraggedTypes([.fileURL])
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
      rows.append(Row(title: url.lastPathComponent.isEmpty ? "/" : url.lastPathComponent, symbol: "star", url: url))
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
      rows.append(Row(title: L("最近のフォルダ"), symbol: "", url: nil))
      for path in StateStore.shared.state.recent.prefix(6) {
        let url = URL(fileURLWithPath: path)
        rows.append(
          Row(
            title: url.lastPathComponent.isEmpty ? "/" : url.lastPathComponent, symbol: "clock",
            url: url))
      }
    }
    table.reloadData()
    if let url = owner?.activePane.url { selectLocation(url) }
  }
  func selectLocation(_ url: URL) {
    let index = rows.firstIndex { $0.url?.standardizedFileURL == url.standardizedFileURL }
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
    NSLayoutConstraint.activate([
      icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
      icon.widthAnchor.constraint(equalToConstant: 16),
      icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
      text.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
      text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
      text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
    ])
    return cell
  }
  @objc func go() {
    let i = table.selectedRow
    if rows.indices.contains(i), let url = rows[i].url { owner?.activePane.navigate(url) }
  }
  @objc private func addFavoriteFolder() { owner?.chooseFavoriteFolders(nil) }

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
