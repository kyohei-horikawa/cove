import AppKit
import CoveCore

@MainActor private final class SidebarTable: NSTableView {
  var openSelected: (() -> Void)?
  var adjustSelectedTagExpansion: ((Bool) -> Bool)?
  override func keyDown(with event: NSEvent) {
    let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
    if (event.keyCode == 36 || event.keyCode == 76) && mods.isEmpty {
      openSelected?()
      return
    }
    if mods.isEmpty, event.keyCode == 124, adjustSelectedTagExpansion?(true) == true {
      return
    }
    if mods.isEmpty, event.keyCode == 123, adjustSelectedTagExpansion?(false) == true {
      return
    }
    super.keyDown(with: event)
  }
}

@MainActor private final class SidebarTagRowView: NSTableRowView {
  var tagAccentColor: NSColor?
  override var interiorBackgroundStyle: NSView.BackgroundStyle {
    tagAccentColor != nil ? .normal : super.interiorBackgroundStyle
  }
  override func drawSelection(in dirtyRect: NSRect) {
    guard isSelected else { return }
    if let color = tagAccentColor {
      color.withAlphaComponent(0.22).setFill()
      NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 1), xRadius: 6, yRadius: 6).fill()
      return
    }
    super.drawSelection(in: dirtyRect)
  }
}

@MainActor
final class SidebarController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
  struct Row {
    var title: String
    var symbol: String
    var url: URL?
    var customToolTip: String?
    var offersFavoriteAddition = false
    var favoritePath: String?
    var isRecent = false
    var isTrash = false
    var isEjectableVolume = false
    var volumeCapacity: (used: String, total: String)?
    var offersPresetAddition = false
    var preset: PanePreset?
    var offersTagHeader = false
    var tagRow: FlattenedTagRow?
    var isGroup: Bool { url == nil && tagRow == nil && preset == nil && !isTrash }
  }
  weak var owner: BrowserWindowController?
  let table: NSTableView = SidebarTable()
  var rows: [Row] = []
  private struct CachedVolume: Sendable {
    let title: String
    let symbol: String
    let url: URL
    let format: String?
    let totalBytes: Int64?
    let availableBytes: Int64?
    let usedBytes: Int64?
    let isEjectable: Bool
  }
  private var cachedVolumes: [CachedVolume] = []
  private var cachedIPhones: [IPhoneVolume] = []
  private var volumeRefreshTask: Task<Void, Never>?
  private var iPhoneRefreshTask: Task<Void, Never>?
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
    table.floatsGroupRows = false
    table.backgroundColor = .clear
    table.rowHeight = 32
    table.focusRingType = .none
    let column = NSTableColumn(identifier: .init("location"))
    table.addTableColumn(column)
    table.dataSource = self
    table.delegate = self
    table.target = self
    table.action = #selector(rowClicked)
    (table as? SidebarTable)?.openSelected = { [weak self] in self?.go() }
    (table as? SidebarTable)?.adjustSelectedTagExpansion = { [weak self] expand in
      guard let self else { return false }
      let i = table.selectedRow
      guard rows.indices.contains(i), let tagRow = rows[i].tagRow else { return false }
      if expand {
        if tagRow.hasChildren && !tagRow.isExpanded {
          TagStore.shared.setExpanded(true, for: tagRow.tag.id)
          return true
        }
        return false
      } else {
        if tagRow.hasChildren && tagRow.isExpanded {
          TagStore.shared.setExpanded(false, for: tagRow.tag.id)
          return true
        }
        if let parentID = tagRow.tag.parentID,
           let parentIdx = rows.firstIndex(where: { $0.tagRow?.tag.id == parentID }) {
          table.selectRowIndexes(IndexSet(integer: parentIdx), byExtendingSelection: false)
          table.scrollRowToVisible(parentIdx)
          return true
        }
        return false
      }
    }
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
    refreshVolumes()
    refreshIPhones()
  }
  func refreshVolumes() {
    volumeRefreshTask?.cancel()
    volumeRefreshTask = Task { [weak self] in
      let volumes = await Task.detached(priority: .utility) { () -> [CachedVolume] in
        let keys: [URLResourceKey] = [
          .volumeNameKey, .volumeIsInternalKey, .volumeIsEjectableKey, .volumeIsRemovableKey,
          .volumeIsLocalKey, .volumeIsRootFileSystemKey, .volumeLocalizedFormatDescriptionKey,
          .volumeTotalCapacityKey, .volumeAvailableCapacityKey,
          .volumeAvailableCapacityForImportantUsageKey,
        ]
        let urls = FileManager.default.mountedVolumeURLs(
          includingResourceValuesForKeys: keys,
          options: [.skipHiddenVolumes]) ?? []
        return urls.map { volume in
          let values = try? volume.resourceValues(forKeys: Set(keys))
          let total = values?.volumeTotalCapacity.map(Int64.init)
          let rawAvail = values?.volumeAvailableCapacity.map(Int64.init)
          var available: Int64?
          var used: Int64?
          if let total, let rawAvail {
            let capacities = VolumeInfo.computeCapacities(
              total: total, rawAvailable: rawAvail,
              importantAvailable: values?.volumeAvailableCapacityForImportantUsage)
            available = capacities.available
            if total > 0, (0...total).contains(rawAvail) {
              used = capacities.used
            }
          }
          let ejectable = VolumeInfo.canEject(
            mountURL: volume,
            isRootFileSystem: values?.volumeIsRootFileSystem,
            isEjectable: values?.volumeIsEjectable,
            isRemovable: values?.volumeIsRemovable,
            isInternal: values?.volumeIsInternal,
            isLocal: values?.volumeIsLocal)
          let symbol: String
          if values?.volumeIsLocal == false {
            symbol = "externaldrive.connected.to.line.below"
          } else if values?.volumeIsInternal == false || values?.volumeIsRemovable == true {
            symbol = "externaldrive"
          } else {
            symbol = "internaldrive"
          }
          return CachedVolume(
            title: values?.volumeName ?? volume.lastPathComponent,
            symbol: symbol,
            url: volume,
            format: values?.volumeLocalizedFormatDescription,
            totalBytes: total,
            availableBytes: available,
            usedBytes: symbol == "externaldrive" && ejectable ? used : nil,
            isEjectable: ejectable)
        }
      }.value
      guard let self, !Task.isCancelled else { return }
      cachedVolumes = volumes
      refresh()
    }
  }
  func refreshIPhones() {
    iPhoneRefreshTask?.cancel()
    iPhoneRefreshTask = Task { [weak self] in
      let phones = await Task.detached(priority: .utility) {
        IPhoneBrowser.shared.connectedVolumes()
      }.value
      guard let self, !Task.isCancelled else { return }
      cachedIPhones = phones
      refresh()
    }
  }
  func updateEjectControl(for volumeURL: URL) {
    let targetPath = volumeURL.standardizedFileURL.path
    guard let row = rows.firstIndex(where: {
      $0.isEjectableVolume && $0.url?.standardizedFileURL.path == targetPath
    }) else { return }
    table.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: IndexSet(integer: 0))
  }
  func updateEjectControls() {
    guard isViewLoaded else { return }
    func updateButtons(in view: NSView, enabled: Bool) {
      for subview in view.subviews {
        if let button = subview as? VolumeEjectButton {
          button.isEnabled = enabled
        } else {
          updateButtons(in: subview, enabled: enabled)
        }
      }
    }
    table.enumerateAvailableRowViews { [weak self] rowView, row in
      guard let self, self.rows.indices.contains(row),
            self.rows[row].isEjectableVolume,
            let url = self.rows[row].url else { return }
      let enabled = self.owner?.canEjectVolume(url) ?? true
      updateButtons(in: rowView, enabled: enabled)
    }
  }
  func removeEjectedVolume(at volumeURL: URL) {
    let targetPath = volumeURL.standardizedFileURL.path
    cachedVolumes.removeAll { $0.url.standardizedFileURL.path == targetPath }
    refresh(preserveKeyboardSelection: true)
    refreshVolumes()
  }
  func refresh(preserveKeyboardSelection: Bool = false) {
    let sidebarFocused = view.window?.firstResponder === table
    let previousSelectedRow: Row? = (preserveKeyboardSelection || sidebarFocused) && rows.indices.contains(table.selectedRow)
      ? rows[table.selectedRow] : nil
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
    rows.append(Row(
      title: L("ゴミ箱"), symbol: "trash", url: nil,
      customToolTip: L("ゴミ箱") + "\n" + L("ファイルをドロップしてゴミ箱へ移動"),
      isTrash: true))
    rows.append(Row(title: L("お気に入り"), symbol: "", url: nil, offersFavoriteAddition: true))
    for path in StateStore.shared.state.favorites {
      let url = URL(fileURLWithPath: path)
      rows.append(Row(title: url.lastPathComponent.isEmpty ? "/" : url.lastPathComponent,
                      symbol: "star", url: url, favoritePath: path))
    }
    rows.append(Row(title: L("プリセット"), symbol: "", url: nil, offersPresetAddition: true))
    for preset in PresetStore.shared.presets {
      rows.append(Row(title: preset.name, symbol: preset.layout.symbol, url: nil, preset: preset))
    }
    rows.append(Row(title: L("タグ"), symbol: "", url: nil, offersTagHeader: true))
    for tagRow in TagStore.shared.flattenedRows(respectingExpansion: true) {
      rows.append(Row(title: tagRow.tag.name, symbol: "", url: nil, tagRow: tagRow))
    }
    rows.append(Row(title: L("場所"), symbol: "", url: nil))
    for volume in cachedVolumes {
      var tipLines: [String] = [
        volume.format.map { "\(volume.title) (\($0))" } ?? volume.title
      ]
      if let avail = volume.availableBytes, let total = volume.totalBytes {
        tipLines.append(L("空き: %@ / %@", GetInfoModel.formatCompactBytes(avail), GetInfoModel.formatCompactBytes(total)))
      }
      var capacity: (used: String, total: String)?
      if let used = volume.usedBytes, let total = volume.totalBytes {
        let usedText = GetInfoModel.formatCompactBytes(used)
        let totalText = GetInfoModel.formatCompactBytes(total)
        capacity = (usedText, totalText)
        tipLines.append(L("使用済み %@、総容量 %@", usedText, totalText))
      }
      tipLines.append(volume.url.path)
      rows.append(Row(
        title: volume.title, symbol: volume.symbol, url: volume.url,
        customToolTip: tipLines.joined(separator: "\n"),
        isEjectableVolume: volume.isEjectable,
        volumeCapacity: capacity))
    }
    for phone in cachedIPhones {
      let tip = phone.network
        ? L("iPhone（ネットワーク）\n%@", phone.title)
        : L("iPhone\n%@", phone.title)
      rows.append(Row(title: phone.title, symbol: "iphone", url: phone.url, customToolTip: tip))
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
    if let prev = previousSelectedRow {
      if let tagID = prev.tagRow?.tag.id,
         let idx = rows.firstIndex(where: { $0.tagRow?.tag.id == tagID }) {
        table.selectRowIndexes(IndexSet(integer: idx), byExtendingSelection: false)
        return
      }
      if let presetID = prev.preset?.id,
         let idx = rows.firstIndex(where: { $0.preset?.id == presetID }) {
        table.selectRowIndexes(IndexSet(integer: idx), byExtendingSelection: false)
        return
      }
      if prev.isTrash, let idx = rows.firstIndex(where: { $0.isTrash }) {
        table.selectRowIndexes(IndexSet(integer: idx), byExtendingSelection: false)
        return
      }
      if let urlPath = prev.url?.standardizedFileURL.path,
         let idx = rows.firstIndex(where: { $0.url?.standardizedFileURL.path == urlPath }) {
        table.selectRowIndexes(IndexSet(integer: idx), byExtendingSelection: false)
        return
      }
    }
    if let pane = owner?.activePane {
      selectTarget(pane.target)
    }
  }
  func selectLocation(_ url: URL) {
    let targetPath = url.standardizedFileURL.path
    let index = rows.firstIndex { $0.url?.standardizedFileURL.path == targetPath }
    table.selectRowIndexes(index.map { IndexSet(integer: $0) } ?? [], byExtendingSelection: false)
  }
  func selectTag(_ tagID: UUID) {
    let index = rows.firstIndex { $0.tagRow?.tag.id == tagID }
    table.selectRowIndexes(index.map { IndexSet(integer: $0) } ?? [], byExtendingSelection: false)
  }
  func selectTarget(_ target: PaneTarget) {
    switch target {
    case .folder(let url): selectLocation(url)
    case .tag(let id): selectTag(id)
    case .trash:
      let index = rows.firstIndex { $0.isTrash }
      table.selectRowIndexes(index.map { IndexSet(integer: $0) } ?? [], byExtendingSelection: false)
    }
  }
  func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
  func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
    rows.indices.contains(row) ? rows[row].isGroup : false
  }
  func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
    rows.indices.contains(row) ? !rows[row].isGroup : false
  }
  func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
    let rowView = SidebarTagRowView()
    if rows.indices.contains(row), let tagRow = rows[row].tagRow {
      rowView.tagAccentColor = tagRow.tag.color.nsColor
    }
    return rowView
  }
  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView?
  {
    guard rows.indices.contains(row) else { return nil }
    let data = rows[row]
    if data.isGroup {
      let text = NSTextField(labelWithString: data.title)
      text.font = .systemFont(ofSize: 11, weight: .semibold)
      text.textColor = .secondaryLabelColor
      if data.offersFavoriteAddition {
        text.toolTip = L("フォルダをここへドロップして追加")
        let add = symbolButton("plus", L("お気に入りフォルダを追加"), target: self, action: #selector(addFavoriteFolder))
        add.bezelStyle = .inline
        add.showsBorderOnlyWhileMouseInside = true
        add.symbolConfiguration = .init(pointSize: 11, weight: .medium)
        add.contentTintColor = .secondaryLabelColor
        add.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
          add.widthAnchor.constraint(equalToConstant: 22),
          add.heightAnchor.constraint(equalToConstant: 22),
        ])
        text.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        return horizontal([text, NSView(), add], spacing: 4)
      }
      if data.offersPresetAddition {
        let add = symbolButton("plus", L("現在のペインをプリセットに保存…"), target: self, action: #selector(saveCurrentPreset))
        add.bezelStyle = .inline
        add.showsBorderOnlyWhileMouseInside = true
        add.symbolConfiguration = .init(pointSize: 11, weight: .medium)
        add.contentTintColor = .secondaryLabelColor
        add.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
          add.widthAnchor.constraint(equalToConstant: 22),
          add.heightAnchor.constraint(equalToConstant: 22),
        ])
        text.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        return horizontal([text, NSView(), add], spacing: 4)
      }
      if data.offersTagHeader {
        let add = symbolButton("plus", L("新しいタグを作成…"), target: self, action: #selector(createRootTag))
        let more = symbolButton("ellipsis.circle", L("タグのオプション"), target: self, action: #selector(showTagOptionsMenu(_:)))
        for button in [add, more] {
          button.bezelStyle = .inline
          button.showsBorderOnlyWhileMouseInside = true
          button.symbolConfiguration = .init(pointSize: 11, weight: .medium)
          button.contentTintColor = .secondaryLabelColor
          button.translatesAutoresizingMaskIntoConstraints = false
          NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 22),
            button.heightAnchor.constraint(equalToConstant: 22),
          ])
        }
        text.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        return horizontal([text, NSView(), add, more], spacing: 2)
      }
      return text
    }
    if let preset = data.preset {
      return makePresetCell(preset)
    }
    if let tagRow = data.tagRow {
      return makeTagCell(tagRow)
    }
    let cell = SidebarCellView()
    cell.toolTip = data.customToolTip ?? data.url?.path
    let icon = NSImageView(
      image: NSImage(systemSymbolName: data.symbol, accessibilityDescription: nil) ?? NSImage())
    icon.symbolConfiguration = .init(pointSize: 13, weight: .regular)
    icon.imageScaling = .scaleProportionallyDown
    icon.contentTintColor = .controlAccentColor
    icon.translatesAutoresizingMaskIntoConstraints = false
    let text = NSTextField(labelWithString: data.title)
    text.font = .systemFont(ofSize: 13)
    text.lineBreakMode = .byTruncatingMiddle
    text.translatesAutoresizingMaskIntoConstraints = false
    cell.imageView = icon
    cell.textField = text
    var textTrailing = cell.trailingAnchor
    var volumeAccessory: NSView?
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
      cell.accessoryButton = remove
      NSLayoutConstraint.activate([
        remove.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
        remove.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        remove.widthAnchor.constraint(equalToConstant: 20),
        remove.heightAnchor.constraint(equalToConstant: 22),
      ])
      textTrailing = remove.leadingAnchor
    } else if data.isEjectableVolume, let volumeURL = data.url {
      let accessory: NSView
      if owner?.isEjectingVolume(volumeURL) == true {
        let progress = NSProgressIndicator()
        let label = L("「%@」を取り出しています…", data.title)
        progress.style = .spinning
        progress.controlSize = .small
        progress.isIndeterminate = true
        progress.toolTip = label
        progress.setAccessibilityElement(true)
        progress.setAccessibilityLabel(label)
        accessory = progress
      } else {
        let label = L("%@を取り出す", data.title)
        let eject = VolumeEjectButton(
          image: NSImage(systemSymbolName: "eject.fill", accessibilityDescription: label) ?? NSImage(),
          target: self, action: #selector(ejectVolumeButton(_:)))
        eject.volumeURL = volumeURL
        eject.volumeName = data.title
        eject.toolTip = label
        eject.setAccessibilityLabel(label)
        eject.bezelStyle = .inline
        eject.isBordered = true
        eject.showsBorderOnlyWhileMouseInside = true
        eject.symbolConfiguration = .init(pointSize: 10, weight: .medium)
        eject.contentTintColor = .secondaryLabelColor
        eject.isEnabled = owner?.canEjectVolume(volumeURL) ?? true
        cell.accessoryButton = eject
        accessory = eject
      }
      volumeAccessory = accessory
      if data.volumeCapacity == nil {
        accessory.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(accessory)
        NSLayoutConstraint.activate([
          accessory.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
          accessory.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
          accessory.widthAnchor.constraint(equalToConstant: 22),
          accessory.heightAnchor.constraint(equalToConstant: 22),
        ])
        textTrailing = accessory.leadingAnchor
      }
    }
    let content: NSView
    let contentLeading: NSLayoutConstraint
    if let capacity = data.volumeCapacity {
      let label = NSTextField(labelWithString: "\(capacity.used) / \(capacity.total)")
      label.font = .systemFont(ofSize: 10)
      label.textColor = .secondaryLabelColor
      label.setAccessibilityElement(false)
      text.setAccessibilityLabel(L("%@、使用済み %@、総容量 %@", data.title, capacity.used, capacity.total))
      cell.capacityLabel = label
      content = SidebarVolumeContent(icon: icon, title: text, capacity: label, accessory: volumeAccessory)
      contentLeading = content.leadingAnchor.constraint(equalTo: cell.leadingAnchor)
    } else {
      cell.addSubview(icon)
      NSLayoutConstraint.activate([
        icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
        icon.widthAnchor.constraint(equalToConstant: 16),
        icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
      ])
      content = text
      contentLeading = text.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8)
    }
    content.translatesAutoresizingMaskIntoConstraints = false
    cell.addSubview(
      content, positioned: .below,
      relativeTo: data.volumeCapacity == nil ? (volumeAccessory ?? cell.accessoryButton) : nil)
    NSLayoutConstraint.activate([
      contentLeading,
      content.trailingAnchor.constraint(equalTo: textTrailing, constant: data.volumeCapacity == nil ? -4 : 0),
      content.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
    ])
    if data.volumeCapacity != nil {
      content.heightAnchor.constraint(equalTo: cell.heightAnchor).isActive = true
    }
    (volumeAccessory as? NSProgressIndicator)?.startAnimation(nil)
    return cell
  }
  private func makePresetCell(_ preset: PanePreset) -> NSView {
    let cell = SidebarCellView()
    cell.toolTip = preset.detailedToolTip
    let icon = NSImageView(
      image: NSImage(systemSymbolName: preset.layout.symbol, accessibilityDescription: preset.layout.localizedTitle) ?? NSImage())
    icon.contentTintColor = .controlAccentColor
    icon.translatesAutoresizingMaskIntoConstraints = false

    let text = NSTextField(labelWithString: preset.name)
    text.font = .systemFont(ofSize: 13)
    text.lineBreakMode = .byTruncatingTail
    text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    text.translatesAutoresizingMaskIntoConstraints = false

    let count = NSTextField(labelWithString: "\(preset.layout.paneCount)")
    count.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    count.textColor = .tertiaryLabelColor
    count.alignment = .right
    count.setContentHuggingPriority(.required, for: .horizontal)
    count.setContentCompressionResistancePriority(.required, for: .horizontal)
    count.translatesAutoresizingMaskIntoConstraints = false

    cell.addSubview(icon)
    cell.addSubview(text)
    cell.addSubview(count)
    NSLayoutConstraint.activate([
      icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
      icon.widthAnchor.constraint(equalToConstant: 16),
      icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
      text.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
      text.trailingAnchor.constraint(lessThanOrEqualTo: count.leadingAnchor, constant: -6),
      text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
      count.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
      count.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
    ])
    cell.imageView = icon
    cell.textField = text
    cell.secondaryLabel = count
    cell.setAccessibilityLabel("\(preset.name), \(preset.layout.localizedTitle), \(preset.folderSummary)")
    return cell
  }
  private func makeTagCell(_ tagRow: FlattenedTagRow) -> NSView {
    let cell = NSTableCellView()
    let fullPath = TagStore.shared.fullPathName(of: tagRow.tag.id)
    cell.toolTip = fullPath + "\n" + L("ファイルをドロップしてタグを付与")
    let indent: CGFloat = 4 + CGFloat(min(tagRow.depth, 5)) * 14

    let dot = NSImageView(image: tagRow.tag.color.dotImage(diameter: 9))
    dot.translatesAutoresizingMaskIntoConstraints = false
    cell.addSubview(dot)

    if tagRow.hasChildren {
      let chevron = TagActionButton(
        image: NSImage(
          systemSymbolName: tagRow.isExpanded ? "chevron.down" : "chevron.right",
          accessibilityDescription: tagRow.isExpanded ? L("折りたたむ") : L("展開")) ?? NSImage(),
        target: self, action: #selector(toggleTagDisclosure(_:)))
      chevron.tagID = tagRow.tag.id
      chevron.isBordered = false
      chevron.symbolConfiguration = .init(pointSize: 9, weight: .semibold)
      chevron.contentTintColor = .secondaryLabelColor
      chevron.translatesAutoresizingMaskIntoConstraints = false
      cell.addSubview(chevron)
      NSLayoutConstraint.activate([
        chevron.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: indent),
        chevron.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        chevron.widthAnchor.constraint(equalToConstant: 14),
        chevron.heightAnchor.constraint(equalToConstant: 18),
      ])
    }

    let text = NSTextField(labelWithString: tagRow.tag.name)
    text.font = .systemFont(ofSize: 13)
    text.lineBreakMode = .byTruncatingTail
    text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    text.translatesAutoresizingMaskIntoConstraints = false
    cell.addSubview(text)

    let count = NSTextField(labelWithString: tagRow.itemCount.formatted())
    count.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
    count.textColor = tagRow.itemCount > 0 ? .secondaryLabelColor : .tertiaryLabelColor
    count.alignment = .right
    count.setContentHuggingPriority(.required, for: .horizontal)
    count.setContentCompressionResistancePriority(.required, for: .horizontal)
    count.translatesAutoresizingMaskIntoConstraints = false
    cell.addSubview(count)

    NSLayoutConstraint.activate([
      dot.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: indent + 16),
      dot.widthAnchor.constraint(equalToConstant: 11),
      dot.heightAnchor.constraint(equalToConstant: 11),
      dot.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
      text.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 7),
      text.trailingAnchor.constraint(lessThanOrEqualTo: count.leadingAnchor, constant: -6),
      text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
      count.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
      count.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
    ])
    cell.textField = text
    cell.setAccessibilityLabel("\(fullPath), \(tagRow.itemCount)")
    return cell
  }
  @objc private func rowClicked() {
    let i = table.clickedRow
    guard rows.indices.contains(i), !rows[i].isGroup else { return }
    openRow(at: i)
  }
  @objc func go() {
    let i = table.selectedRow
    guard rows.indices.contains(i), !rows[i].isGroup else { return }
    openRow(at: i)
  }
  private func openRow(at i: Int) {
    if let url = rows[i].url {
      owner?.activePane.navigate(url)
      if let pane = owner?.activePane { owner?.window?.makeFirstResponder(pane.fileView) }
    } else if rows[i].isTrash {
      owner?.activePane.openTrash()
      if let pane = owner?.activePane { owner?.window?.makeFirstResponder(pane.fileView) }
    } else if let preset = rows[i].preset {
      owner?.applyPreset(preset, openInNewTabs: false)
    } else if let tagRow = rows[i].tagRow {
      owner?.activePane.openTag(tagRow.tag.id)
      if let pane = owner?.activePane { owner?.window?.makeFirstResponder(pane.fileView) }
    }
  }
  @objc private func saveCurrentPreset() {
    owner?.saveCurrentPanesAsPreset(nil)
  }
  @objc private func createNewPresetFromSidebar() {
    owner?.createNewPreset(nil)
  }
  @objc private func openPresetMenuItem(_ sender: NSMenuItem) {
    guard let id = (sender.representedObject as? String).flatMap(UUID.init(uuidString:)),
          let preset = PresetStore.shared.preset(id: id) else { return }
    owner?.applyPreset(preset, openInNewTabs: false)
  }
  @objc private func openPresetInNewTabsMenuItem(_ sender: NSMenuItem) {
    guard let id = (sender.representedObject as? String).flatMap(UUID.init(uuidString:)),
          let preset = PresetStore.shared.preset(id: id) else { return }
    owner?.applyPreset(preset, openInNewTabs: true)
  }
  @objc private func editPresetMenuItem(_ sender: NSMenuItem) {
    guard let id = (sender.representedObject as? String).flatMap(UUID.init(uuidString:)) else { return }
    owner?.editPreset(id: id)
  }
  @objc private func updatePresetMenuItem(_ sender: NSMenuItem) {
    guard let id = (sender.representedObject as? String).flatMap(UUID.init(uuidString:)) else { return }
    owner?.updatePresetFromCurrentPanes(id: id)
  }
  @objc private func duplicatePresetMenuItem(_ sender: NSMenuItem) {
    guard let id = (sender.representedObject as? String).flatMap(UUID.init(uuidString:)) else { return }
    owner?.duplicatePreset(id: id)
  }
  @objc private func movePresetUpMenuItem(_ sender: NSMenuItem) {
    guard let id = (sender.representedObject as? String).flatMap(UUID.init(uuidString:)) else { return }
    owner?.movePreset(id: id, by: -1)
  }
  @objc private func movePresetDownMenuItem(_ sender: NSMenuItem) {
    guard let id = (sender.representedObject as? String).flatMap(UUID.init(uuidString:)) else { return }
    owner?.movePreset(id: id, by: 1)
  }
  @objc private func deletePresetMenuItem(_ sender: NSMenuItem) {
    guard let id = (sender.representedObject as? String).flatMap(UUID.init(uuidString:)) else { return }
    owner?.deletePreset(id: id)
  }
  @objc private func createRootTag() {
    owner?.createTag(parentID: nil)
  }
  @objc private func toggleTagDisclosure(_ sender: TagActionButton) {
    guard let id = sender.tagID else { return }
    TagStore.shared.toggleExpanded(for: id)
  }
  @objc private func showTagOptionsMenu(_ sender: NSButton) {
    let menu = NSMenu()
    let create = NSMenuItem(title: L("新しいタグを作成…"), action: #selector(createRootTag), keyEquivalent: "")
    create.target = self
    menu.addItem(create)

    menu.addItem(.separator())

    let expandAll = NSMenuItem(title: L("すべて展開"), action: #selector(expandAllTags), keyEquivalent: "")
    expandAll.target = self
    menu.addItem(expandAll)

    let collapseAll = NSMenuItem(title: L("すべて折りたたむ"), action: #selector(collapseAllTags), keyEquivalent: "")
    collapseAll.target = self
    menu.addItem(collapseAll)

    menu.addItem(.separator())

    let includeSub = NSMenuItem(title: L("子タグの項目も含める"), action: #selector(toggleIncludeSubtagItems), keyEquivalent: "")
    includeSub.target = self
    includeSub.state = TagStore.shared.catalog.includeSubtagItems ? .on : .off
    menu.addItem(includeSub)

    menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.minY), in: sender)
  }
  @objc private func expandAllTags() { TagStore.shared.expandAll() }
  @objc private func collapseAllTags() { TagStore.shared.collapseAll() }
  @objc private func toggleIncludeSubtagItems() {
    TagStore.shared.setIncludeSubtagItems(!TagStore.shared.catalog.includeSubtagItems)
  }
  @objc private func openTagInNewTab(_ sender: NSMenuItem) {
    guard let id = (sender.representedObject as? String).flatMap(UUID.init(uuidString:)),
          let owner else { return }
    owner.activePane.openTagInNewTab(id)
    owner.window?.makeFirstResponder(owner.activePane.fileView)
  }
  @objc private func addSubtagMenuItem(_ sender: NSMenuItem) {
    guard let id = (sender.representedObject as? String).flatMap(UUID.init(uuidString:)) else { return }
    owner?.createTag(parentID: id)
  }
  @objc private func editTagMenuItem(_ sender: NSMenuItem) {
    guard let id = (sender.representedObject as? String).flatMap(UUID.init(uuidString:)) else { return }
    owner?.editTag(id: id)
  }
  @objc private func recolorTagMenuItem(_ sender: NSMenuItem) {
    guard let payload = sender.representedObject as? (UUID, TagColor) else { return }
    do { try TagStore.shared.recolorTag(id: payload.0, to: payload.1) }
    catch { owner?.showError(error) }
  }
  @objc private func moveTagMenuItem(_ sender: NSMenuItem) {
    guard let payload = sender.representedObject as? (UUID, UUID?) else { return }
    do {
      try TagStore.shared.moveTag(id: payload.0, toParent: payload.1)
      owner?.status(L("タグの階層を変更しました"))
    } catch { owner?.showError(error) }
  }
  @objc private func deleteTagMenuItem(_ sender: NSMenuItem) {
    guard let id = (sender.representedObject as? String).flatMap(UUID.init(uuidString:)) else { return }
    owner?.deleteTag(id: id)
  }
  @objc private func openRowInNewTab(_ sender: NSMenuItem) {
    guard let url = sender.representedObject as? URL, let owner else { return }
    owner.activePane.openInNewTab(url)
    owner.window?.makeFirstResponder(owner.activePane.fileView)
  }
  @objc private func openTrashMenuItem(_ sender: Any?) {
    owner?.openTrash(sender)
  }
  @objc private func openTrashInNewTabMenuItem(_ sender: Any?) {
    guard let owner else { return }
    owner.activePane.openTrashInNewTab()
    owner.window?.makeFirstResponder(owner.activePane.fileView)
  }
  @objc private func openTrashInFinderMenuItem(_ sender: Any?) {
    owner?.openTrashInFinder(sender)
  }
  @objc private func emptyTrashMenuItem(_ sender: Any?) {
    owner?.emptyTrash(sender)
  }
  @objc private func showRowInfo(_ sender: NSMenuItem) {
    guard let url = sender.representedObject as? URL else { return }
    owner?.showGetInfo(for: url)
  }
  @objc private func ejectVolumeButton(_ sender: VolumeEjectButton) {
    guard let url = sender.volumeURL else { return }
    owner?.ejectVolume(at: url, name: sender.volumeName)
  }
  @objc private func ejectVolumeMenuItem(_ sender: NSMenuItem) {
    guard let payload = sender.representedObject as? (URL, String) else { return }
    owner?.ejectVolume(at: payload.0, name: payload.1)
  }
  func selectedEjectableVolume() -> (url: URL, name: String)? {
    let idx = table.selectedRow
    guard rows.indices.contains(idx), rows[idx].isEjectableVolume, let url = rows[idx].url else {
      return nil
    }
    return (url, rows[idx].title)
  }
  func ejectableVolume(containing url: URL) -> (url: URL, name: String)? {
    let targetPath = url.standardizedFileURL.path
    // Pick the longest matching mount point in case of nested mounts.
    let matches = cachedVolumes.filter { vol in
      guard vol.isEjectable else { return false }
      let mount = vol.url.standardizedFileURL.path
      return targetPath == mount || targetPath.hasPrefix(mount + "/")
    }
    guard let best = matches.max(by: { $0.url.path.count < $1.url.path.count }) else { return nil }
    return (best.url, best.title)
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
    let end = rows[(first + 1)...].firstIndex(where: { $0.isGroup }) ?? rows.count
    return first...end
  }
  func tagDropTarget(pasteboard: NSPasteboard, sourceOperations: NSDragOperation,
                     row: Int, operation: NSTableView.DropOperation) -> (tag: TagItem, urls: [URL])? {
    guard owner?.busy != true, operation == .on, rows.indices.contains(row), let tagRow = rows[row].tagRow,
          sourceOperations.contains(.copy),
          let urls = pasteboard.readObjects(forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty else { return nil }
    return (tagRow.tag, urls)
  }
  func trashDropURLs(pasteboard: NSPasteboard, sourceOperations: NSDragOperation,
                     row: Int, operation: NSTableView.DropOperation) -> [URL]? {
    guard owner?.busy != true, operation == .on, rows.indices.contains(row), rows[row].isTrash,
          sourceOperations.contains(.copy),
          let urls = pasteboard.readObjects(forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty,
          !urls.allSatisfy({ DirectoryService.isPathInTrash($0) }) else { return nil }
    return urls
  }
  func tableView(_ tableView: NSTableView, validateDrop info: any NSDraggingInfo,
                 proposedRow row: Int, proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
    if trashDropURLs(pasteboard: info.draggingPasteboard, sourceOperations: info.draggingSourceOperationMask,
                     row: row, operation: operation) != nil {
      return .copy
    }
    if tagDropTarget(pasteboard: info.draggingPasteboard, sourceOperations: info.draggingSourceOperationMask,
                     row: row, operation: operation) != nil {
      return .copy
    }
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
    guard let owner else { return false }
    if let urls = trashDropURLs(pasteboard: info.draggingPasteboard, sourceOperations: info.draggingSourceOperationMask,
                                row: row, operation: dropOperation) {
      owner.trashDroppedURLs(urls)
      return true
    }
    if let drop = tagDropTarget(pasteboard: info.draggingPasteboard, sourceOperations: info.draggingSourceOperationMask,
                                row: row, operation: dropOperation) {
      let added = TagStore.shared.assign(tagID: drop.tag.id, to: drop.urls.map(\.path))
      if added > 0 {
        owner.status(L("タグ「%@」を%@項目に付与しました", drop.tag.name, String(added)))
      } else {
        owner.status(L("選択項目にはすでにタグ「%@」が付与されています", drop.tag.name))
      }
      return true
    }
    guard let urls = favoriteDropURLs(info.draggingPasteboard, sourceOperations: info.draggingSourceOperationMask,
            row: row, operation: dropOperation) else { return false }
    owner.addFavoriteFolders(urls)
    return true
  }
}

extension SidebarController: NSMenuDelegate, NSMenuItemValidation {
  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    guard item.action == #selector(ejectVolumeMenuItem(_:)) else { return item.isEnabled }
    guard let (url, _) = item.representedObject as? (URL, String) else { return false }
    return owner?.canEjectVolume(url) ?? false
  }

  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()
    let row = table.clickedRow
    guard rows.indices.contains(row) else { return }
    let data = rows[row]
    if data.isTrash {
      let open = NSMenuItem(title: L("ゴミ箱を開く"), action: #selector(openTrashMenuItem(_:)), keyEquivalent: "")
      open.target = self
      menu.addItem(open)

      let openTab = NSMenuItem(title: L("新しいタブで開く"), action: #selector(openTrashInNewTabMenuItem(_:)), keyEquivalent: "")
      openTab.target = self
      menu.addItem(openTab)

      menu.addItem(.separator())

      let finder = NSMenuItem(title: L("Finderでゴミ箱を開く"), action: #selector(openTrashInFinderMenuItem(_:)), keyEquivalent: "")
      finder.target = self
      menu.addItem(finder)

      menu.addItem(.separator())

      let empty = NSMenuItem(title: L("ゴミ箱を空にする…"), action: #selector(emptyTrashMenuItem(_:)), keyEquivalent: "")
      empty.target = self
      empty.isEnabled = owner?.busy != true
      menu.addItem(empty)
      return
    }
    if data.offersPresetAddition {
      let save = NSMenuItem(title: L("現在のペインをプリセットに保存…"), action: #selector(saveCurrentPreset), keyEquivalent: "")
      save.target = self
      menu.addItem(save)
      let create = NSMenuItem(title: L("新しいプリセットを作成…"), action: #selector(createNewPresetFromSidebar), keyEquivalent: "")
      create.target = self
      menu.addItem(create)
      return
    }
    if let preset = data.preset {
      let open = NSMenuItem(title: L("プリセットを開く"), action: #selector(openPresetMenuItem(_:)), keyEquivalent: "")
      open.target = self
      open.representedObject = preset.id.uuidString
      menu.addItem(open)

      let openTabs = NSMenuItem(title: L("新しいタブで開く"), action: #selector(openPresetInNewTabsMenuItem(_:)), keyEquivalent: "")
      openTabs.target = self
      openTabs.representedObject = preset.id.uuidString
      menu.addItem(openTabs)

      menu.addItem(.separator())

      let edit = NSMenuItem(title: L("プリセットを編集…"), action: #selector(editPresetMenuItem(_:)), keyEquivalent: "")
      edit.target = self
      edit.representedObject = preset.id.uuidString
      menu.addItem(edit)

      let update = NSMenuItem(title: L("現在のペインで更新"), action: #selector(updatePresetMenuItem(_:)), keyEquivalent: "")
      update.target = self
      update.representedObject = preset.id.uuidString
      menu.addItem(update)

      let duplicate = NSMenuItem(title: L("複製"), action: #selector(duplicatePresetMenuItem(_:)), keyEquivalent: "")
      duplicate.target = self
      duplicate.representedObject = preset.id.uuidString
      menu.addItem(duplicate)

      let all = PresetStore.shared.presets
      if let idx = all.firstIndex(where: { $0.id == preset.id }), all.count > 1 {
        if idx > 0 {
          let up = NSMenuItem(title: L("上へ移動"), action: #selector(movePresetUpMenuItem(_:)), keyEquivalent: "")
          up.target = self
          up.representedObject = preset.id.uuidString
          menu.addItem(up)
        }
        if idx + 1 < all.count {
          let down = NSMenuItem(title: L("下へ移動"), action: #selector(movePresetDownMenuItem(_:)), keyEquivalent: "")
          down.target = self
          down.representedObject = preset.id.uuidString
          menu.addItem(down)
        }
      }

      menu.addItem(.separator())

      let del = NSMenuItem(title: L("プリセットを削除…"), action: #selector(deletePresetMenuItem(_:)), keyEquivalent: "")
      del.target = self
      del.representedObject = preset.id.uuidString
      menu.addItem(del)
      return
    }
    if data.offersTagHeader {
      let create = NSMenuItem(title: L("新しいタグを作成…"), action: #selector(createRootTag), keyEquivalent: "")
      create.target = self
      menu.addItem(create)
      menu.addItem(.separator())
      let expandAll = NSMenuItem(title: L("すべて展開"), action: #selector(expandAllTags), keyEquivalent: "")
      expandAll.target = self
      menu.addItem(expandAll)
      let collapseAll = NSMenuItem(title: L("すべて折りたたむ"), action: #selector(collapseAllTags), keyEquivalent: "")
      collapseAll.target = self
      menu.addItem(collapseAll)
      menu.addItem(.separator())
      let includeSub = NSMenuItem(title: L("子タグの項目も含める"), action: #selector(toggleIncludeSubtagItems), keyEquivalent: "")
      includeSub.target = self
      includeSub.state = TagStore.shared.catalog.includeSubtagItems ? .on : .off
      menu.addItem(includeSub)
      return
    }
    if data.offersFavoriteAddition {
      let addFav = NSMenuItem(title: L("お気に入りにフォルダを追加…"), action: #selector(addFavoriteFolder), keyEquivalent: "")
      addFav.target = self
      menu.addItem(addFav)
      return
    }
    if let tagRow = data.tagRow {
      let tag = tagRow.tag
      let openTab = NSMenuItem(title: L("新しいタブで開く"), action: #selector(openTagInNewTab(_:)), keyEquivalent: "")
      openTab.target = self
      openTab.representedObject = tag.id.uuidString
      menu.addItem(openTab)

      let addChild = NSMenuItem(title: L("子タグを追加…"), action: #selector(addSubtagMenuItem(_:)), keyEquivalent: "")
      addChild.target = self
      addChild.representedObject = tag.id.uuidString
      menu.addItem(addChild)

      menu.addItem(.separator())

      let edit = NSMenuItem(title: L("タグを編集…"), action: #selector(editTagMenuItem(_:)), keyEquivalent: "")
      edit.target = self
      edit.representedObject = tag.id.uuidString
      menu.addItem(edit)

      let colorRoot = NSMenuItem(title: L("色を変更"), action: nil, keyEquivalent: "")
      let colorMenu = NSMenu(title: L("色を変更"))
      for color in TagColor.allCases {
        let item = NSMenuItem(title: color.title, action: #selector(recolorTagMenuItem(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = (tag.id, color)
        item.image = color.dotImage(diameter: 9)
        item.state = tag.color == color ? .on : .off
        colorMenu.addItem(item)
      }
      colorRoot.submenu = colorMenu
      menu.addItem(colorRoot)

      let moveRoot = NSMenuItem(title: L("親タグを変更"), action: nil, keyEquivalent: "")
      let moveMenu = NSMenu(title: L("親タグを変更"))
      let toRoot = NSMenuItem(title: L("なし（トップレベル）"), action: #selector(moveTagMenuItem(_:)), keyEquivalent: "")
      toRoot.target = self
      toRoot.representedObject = (tag.id, Optional<UUID>.none)
      toRoot.state = tag.parentID == nil ? .on : .off
      moveMenu.addItem(toRoot)
      let store = TagStore.shared
      let subtree = store.catalog.subtreeIDs(of: tag.id)
      for candidate in store.flattenedRows(respectingExpansion: false) where !subtree.contains(candidate.tag.id) {
        let indent = String(repeating: "   ", count: candidate.depth)
        let item = NSMenuItem(title: indent + candidate.tag.name, action: #selector(moveTagMenuItem(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = (tag.id, Optional(candidate.tag.id))
        item.image = candidate.tag.color.dotImage(diameter: 8)
        item.state = tag.parentID == candidate.tag.id ? .on : .off
        moveMenu.addItem(item)
      }
      moveRoot.submenu = moveMenu
      menu.addItem(moveRoot)

      menu.addItem(.separator())

      let del = NSMenuItem(title: L("タグを削除…"), action: #selector(deleteTagMenuItem(_:)), keyEquivalent: "")
      del.target = self
      del.representedObject = tag.id.uuidString
      menu.addItem(del)
      return
    }
    if let url = data.url {
      let info = NSMenuItem(title: L("情報を見る"), action: #selector(showRowInfo(_:)), keyEquivalent: "")
      info.target = self
      info.representedObject = url
      menu.addItem(info)

      let openTab = NSMenuItem(title: L("新しいタブで開く"), action: #selector(openRowInNewTab(_:)), keyEquivalent: "")
      openTab.target = self
      openTab.representedObject = url
      menu.addItem(openTab)

      if !IPhoneBrowser.shared.isManaged(url) {
        let terminal = NSMenuItem(title: L("Ghosttyで開く"), action: #selector(openRowInGhostty(_:)), keyEquivalent: "")
        terminal.target = self
        terminal.representedObject = url
        menu.addItem(terminal)
      }

      let copyPath = NSMenuItem(title: L("パスをコピー"), action: #selector(copyRowPath(_:)), keyEquivalent: "")
      copyPath.target = self
      copyPath.representedObject = url
      menu.addItem(copyPath)

      if data.isEjectableVolume {
        menu.addItem(.separator())
        let eject = NSMenuItem(
          title: L("「%@」を取り出す", data.title),
          action: #selector(ejectVolumeMenuItem(_:)),
          keyEquivalent: "")
        eject.target = self
        eject.representedObject = (url, data.title)
        eject.isEnabled = validateMenuItem(eject)
        menu.addItem(eject)
      }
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

@MainActor private final class SidebarVolumeContent: NSView {
  private let icon: NSImageView
  private let title: NSTextField
  private let capacity: NSTextField
  private let accessory: NSView?

  init(icon: NSImageView, title: NSTextField, capacity: NSTextField, accessory: NSView?) {
    self.icon = icon
    self.title = title
    self.capacity = capacity
    self.accessory = accessory
    super.init(frame: .zero)
    icon.translatesAutoresizingMaskIntoConstraints = true
    title.translatesAutoresizingMaskIntoConstraints = true
    capacity.translatesAutoresizingMaskIntoConstraints = true
    accessory?.translatesAutoresizingMaskIntoConstraints = true
    addSubview(icon)
    addSubview(title)
    addSubview(capacity)
    if let accessory { addSubview(accessory) }
  }

  required init?(coder: NSCoder) { nil }

  private static func labelSize(_ field: NSTextField) -> NSSize {
    let fitting = field.fittingSize
    let cellSize = field.cell?.cellSize ?? .zero
    let intrinsic = field.intrinsicContentSize
    return NSSize(
      width: ceil(max(fitting.width, cellSize.width, intrinsic.width)),
      height: ceil(max(fitting.height, cellSize.height, intrinsic.height)))
  }

  override func layout() {
    super.layout()
    let titleSize = Self.labelSize(title)
    let capacitySize = Self.labelSize(capacity)
    let titleInset: CGFloat = 30
    let spacing: CGFloat = 6
    let ejectWidth: CGFloat = 22
    let ejectTrailing = bounds.maxX - 2
    let titleTrailing = accessory == nil ? bounds.maxX - 4 : ejectTrailing - ejectWidth - 4
    let titleWidth = max(0, titleTrailing - titleInset)
    let inline = titleWidth >= titleSize.width + spacing + capacitySize.width
    let stacked = !inline && bounds.width >= spacing + capacitySize.width + 4
      && bounds.height >= titleSize.height + capacitySize.height
    let titleY = stacked ? (bounds.height - titleSize.height + capacitySize.height) / 2
                         : (bounds.height - titleSize.height) / 2
    let iconY = titleY + (titleSize.height - 16) / 2
    icon.frame = NSRect(x: 6, y: iconY, width: 16, height: 16)
    title.frame = NSRect(x: titleInset, y: titleY, width: min(titleWidth, titleSize.width), height: titleSize.height)
    capacity.isHidden = !inline && !stacked
    let stackedCapacityWidth = max(capacitySize.width, bounds.width - spacing - 4)
    capacity.frame = NSRect(
      x: inline ? title.frame.maxX + spacing : spacing,
      y: inline ? (bounds.height - capacitySize.height) / 2 : titleY - capacitySize.height,
      width: inline ? capacitySize.width : stackedCapacityWidth, height: capacitySize.height)
    let ejectHeight = stacked ? min(22, bounds.maxY - capacity.frame.maxY) : 22
    accessory?.frame = NSRect(
      x: ejectTrailing - ejectWidth, y: stacked ? bounds.maxY - ejectHeight : (bounds.height - ejectHeight) / 2,
      width: ejectWidth, height: ejectHeight)
  }
}

@MainActor private final class SidebarCellView: NSTableCellView {
  weak var secondaryLabel: NSTextField?
  weak var capacityLabel: NSTextField?
  weak var accessoryButton: NSButton?
  override var backgroundStyle: NSView.BackgroundStyle {
    didSet {
      let emphasized = backgroundStyle == .emphasized
      imageView?.contentTintColor = emphasized ? .alternateSelectedControlTextColor : .controlAccentColor
      secondaryLabel?.textColor = emphasized
        ? NSColor.alternateSelectedControlTextColor.withAlphaComponent(0.85) : .tertiaryLabelColor
      capacityLabel?.textColor = emphasized
        ? NSColor.alternateSelectedControlTextColor.withAlphaComponent(0.85) : .secondaryLabelColor
      accessoryButton?.contentTintColor = emphasized ? .alternateSelectedControlTextColor : .secondaryLabelColor
    }
  }
}

@MainActor private final class FavoriteRemoveButton: NSButton {
  var favoritePath = ""
}

@MainActor private final class VolumeEjectButton: NSButton {
  var volumeURL: URL?
  var volumeName = ""
}

@MainActor private final class TagActionButton: NSButton {
  var tagID: UUID?
}
