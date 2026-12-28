import AppKit
import CoveCore

@MainActor struct PaletteEntry {
  var title: String
  var detail: String
  var symbol: String
  var keywords: String = ""
  var run: () -> Void
}

@MainActor private final class PaletteTable: NSTableView {
  var execute: (() -> Void)?
  var dismiss: (() -> Void)?
  override func keyDown(with event: NSEvent) {
    if event.keyCode == 36 || event.keyCode == 76 { execute?() }
    else if event.keyCode == 53 { dismiss?() }
    else { super.keyDown(with: event) }
  }
}

enum PaletteMatcher {
  private static let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
  static func score(title: String, detail: String, keywords: String, query: String, tokens: [String]) -> Int? {
    guard !tokens.isEmpty else { return 0 }
    let haystack = title + " " + detail + " " + keywords
    guard tokens.allSatisfy({ haystack.range(of: $0, options: options) != nil }) else { return nil }
    var score = 0
    if title.compare(query, options: options) == .orderedSame { score += 1000 }
    else if title.range(of: query, options: options.union(.anchored)) != nil { score += 500 }
    else if title.range(of: query, options: options) != nil { score += 250 }
    for token in tokens {
      if title.range(of: token, options: options.union(.anchored)) != nil { score += 120 }
      else if title.range(of: token, options: options) != nil { score += 80 }
      else if keywords.range(of: token, options: options) != nil { score += 40 }
      else { score += 10 }
    }
    return score
  }
}

/// Searches a small in-memory catalog, without indexing or reading files.
@MainActor final class CommandPalette: NSWindowController, NSSearchFieldDelegate,
  NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate
{
  private let search = NSSearchField()
  private let table = PaletteTable()
  private let empty = NSTextField(labelWithString: L("一致する項目がありません"))
  private let count = NSTextField(labelWithString: "")
  let entries: [PaletteEntry]
  private var matches: [PaletteEntry] = []
  private let allowPaths: Bool
  private let openPath: (URL) -> Void
  var onClose: (() -> Void)?
  init(title: String, entries: [PaletteEntry], allowPaths: Bool, openPath: @escaping (URL) -> Void) {
    self.entries = entries; self.allowPaths = allowPaths; self.openPath = openPath
    let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 620, height: 460),
      styleMask: [.titled, .closable], backing: .buffered, defer: false)
    panel.title = title
    panel.isReleasedWhenClosed = false
    panel.isFloatingPanel = true
    panel.level = .floating
    super.init(window: panel)
    panel.delegate = self
    let content = NSView()
    panel.contentView = content
    search.placeholderString = allowPaths ? L("名前・操作・フォルダパスを入力") : L("操作名を入力")
    search.controlSize = .large
    search.font = .systemFont(ofSize: 15)
    search.sendsSearchStringImmediately = true
    search.delegate = self
    search.setAccessibilityLabel(title + L("の検索"))
    let scroll = NSScrollView()
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.borderType = .noBorder
    table.headerView = nil
    table.style = .inset
    table.rowHeight = 50
    table.intercellSpacing = NSSize(width: 0, height: 2)
    table.addTableColumn(NSTableColumn(identifier: .init("result")))
    table.dataSource = self; table.delegate = self
    table.target = self; table.doubleAction = #selector(tableDoubleClicked)
    table.setAccessibilityLabel(L("候補"))
    table.execute = { [weak self] in self?.executeSelected() }
    table.dismiss = { [weak self] in self?.close() }
    scroll.documentView = table
    let hint = NSTextField(labelWithString: L("↑↓ 選択    ↩ 実行    esc 閉じる"))
    for text in [hint, count, empty] {
      text.font = .systemFont(ofSize: 11)
      text.textColor = .secondaryLabelColor
    }
    count.alignment = .right
    for child in [search, scroll, hint, count, empty] {
      child.translatesAutoresizingMaskIntoConstraints = false
      content.addSubview(child)
    }
    NSLayoutConstraint.activate([
      search.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
      search.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
      search.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
      search.heightAnchor.constraint(equalToConstant: 34),
      scroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 12),
      scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 8),
      scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -8),
      scroll.bottomAnchor.constraint(equalTo: hint.topAnchor, constant: -10),
      hint.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18),
      hint.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
      count.centerYAnchor.constraint(equalTo: hint.centerYAnchor),
      count.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -18),
      empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
      empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
    ])
    filter()
  }
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
  func present(relativeTo parent: NSWindow?) {
    if let parent, let window {
      let screen = parent.screen?.visibleFrame ?? parent.frame
      window.setFrameOrigin(NSPoint(
        x: max(screen.minX + 12, min(parent.frame.midX - window.frame.width / 2, screen.maxX - window.frame.width - 12)),
        y: max(screen.minY + 12, min(parent.frame.maxY - window.frame.height - 90, screen.maxY - window.frame.height - 12))))
      parent.addChildWindow(window, ordered: .above)
    } else { window?.center() }
    showWindow(nil)
    window?.makeKeyAndOrderFront(nil)
    window?.makeFirstResponder(search)
  }
  func windowDidResignKey(_ notification: Notification) { close() }
  func windowWillClose(_ notification: Notification) {
    if let window, let parent = window.parent { parent.removeChildWindow(window) }
    onClose?()
  }
  override func cancelOperation(_ sender: Any?) { close() }
  func controlTextDidChange(_ obj: Notification) { filter() }
  private func filter() {
    let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    let tokens = query.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    if tokens.isEmpty {
      matches = entries
    } else {
      matches = entries.enumerated().compactMap { index, entry -> (Int, Int, PaletteEntry)? in
        guard let score = PaletteMatcher.score(
          title: entry.title, detail: entry.detail, keywords: entry.keywords, query: query, tokens: tokens)
        else { return nil }
        return (score, index, entry)
      }.sorted { a, b in a.0 != b.0 ? a.0 > b.0 : a.1 < b.1 }.map(\.2)
    }
    if allowPaths, query == "~" || query.hasPrefix("/") || query.hasPrefix("~/") {
      let url = URL(fileURLWithPath: NSString(string: query).expandingTildeInPath).standardizedFileURL
      matches.insert(PaletteEntry(title: L("このパスを開く"), detail: url.path, symbol: "folder",
        run: { [openPath] in openPath(url) }), at: 0)
    }
    table.reloadData()
    table.selectRowIndexes(matches.isEmpty ? [] : IndexSet(integer: 0), byExtendingSelection: false)
    if !matches.isEmpty { table.scrollRowToVisible(0) }
    empty.isHidden = !matches.isEmpty
    count.stringValue = L("%@件", String(matches.count))
  }
  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    guard !textView.hasMarkedText() else { return false }
    if selector == #selector(NSResponder.cancelOperation(_:)) { close(); return true }
    if selector == #selector(NSResponder.insertNewline(_:)) { executeSelected(); return true }
    if selector == #selector(NSResponder.moveDown(_:)) || selector == #selector(NSResponder.moveUp(_:)) {
      guard !matches.isEmpty else { return true }
      let step = selector == #selector(NSResponder.moveDown(_:)) ? 1 : -1
      let row = min(max(0, table.selectedRow + step), matches.count - 1)
      table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
      table.scrollRowToVisible(row)
      return true
    }
    return false
  }
  @objc private func tableDoubleClicked() {
    guard table.clickedRow >= 0 else { return }
    executeSelected()
  }
  @objc private func executeSelected() {
    guard matches.indices.contains(table.selectedRow) else { NSSound.beep(); return }
    let entry = matches[table.selectedRow]
    let parentWindow = window?.parent
    close()
    parentWindow?.makeKey()
    DispatchQueue.main.async { entry.run() }
  }
  func numberOfRows(in tableView: NSTableView) -> Int { matches.count }
  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    guard matches.indices.contains(row) else { return nil }
    let entry = matches[row]
    let cell = NSTableCellView()
    let icon = NSImageView(image: NSImage(systemSymbolName: entry.symbol, accessibilityDescription: nil) ?? NSImage())
    icon.contentTintColor = .secondaryLabelColor
    let title = NSTextField(labelWithString: entry.title)
    title.font = .systemFont(ofSize: 13, weight: .medium)
    let detail = NSTextField(labelWithString: entry.detail)
    detail.font = .systemFont(ofSize: 11); detail.textColor = .secondaryLabelColor
    detail.lineBreakMode = .byTruncatingMiddle; title.lineBreakMode = .byTruncatingTail
    let labels = NSStackView(views: [title, detail])
    labels.orientation = .vertical; labels.alignment = .leading; labels.spacing = 3
    for child in [icon, labels] { child.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(child) }
    NSLayoutConstraint.activate([
      icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 12),
      icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
      icon.widthAnchor.constraint(equalToConstant: 20), icon.heightAnchor.constraint(equalToConstant: 20),
      labels.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 12),
      labels.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
      labels.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -12),
      title.widthAnchor.constraint(lessThanOrEqualTo: labels.widthAnchor),
      detail.widthAnchor.constraint(lessThanOrEqualTo: labels.widthAnchor),
    ])
    cell.textField = title; cell.imageView = icon
    cell.toolTip = entry.detail
    cell.setAccessibilityLabel(entry.title + ", " + entry.detail)
    return cell
  }
}

extension BrowserWindowController {
  @objc func showCommandPalette(_ sender: Any?) { presentPalette(locationsOnly: false) }
  @objc func showLocationPalette(_ sender: Any?) { presentPalette(locationsOnly: true) }
  private func presentPalette(locationsOnly: Bool) {
    palette?.close()
    tagPicker?.close()
    var entries: [PaletteEntry] = []
    if !locationsOnly {
      let commands: [(String, String, String, String, Selector)] = [
        (L("カード取り込み…"), "ARW", "sdcard", "card ingest import photo dcim ssd hdd カード 取り込み 写真", #selector(showCardIngest(_:))),
        (L("フォルダを開く…"), "⌘O", "folder", "open folder choose", #selector(openFolder(_:))),
        (L("表示を拡大"), "⌘+", "plus.magnifyingglass", "zoom size larger", #selector(increaseDisplaySize(_:))),
        (L("表示を縮小"), "⌘−", "minus.magnifyingglass", "zoom size smaller", #selector(decreaseDisplaySize(_:))),
        (L("標準の表示サイズ"), "⌘0", "1.magnifyingglass", "zoom size reset", #selector(resetDisplaySize(_:))),
        (L("作成日時・更新日時の列を表示"), L("日時の列で並べ替え可能"), "calendar", "date created modified creation 日付 作成日 更新日", #selector(showDateColumns(_:))),
        (L("フォルダサイズを計算を切り替え"), L("一覧・タイルにフォルダ容量を表示"), "folder", "folder size calculate bytes フォルダ サイズ 容量 計算", #selector(toggleFolderSizes(_:))),
        (L("コピーの照合を切り替え"), L("オフにすると照合せずコピーし、移動元は残します"), "checkmark.shield", "verify copy hash checksum 照合 検証 コピー", #selector(toggleCopyVerification(_:))),
        (L("タイル表示"), "⌥⌘2", "square.grid.2x2", "tiles grid thumbnail サムネイル", #selector(showTiles(_:))),
        (L("リスト表示"), "⌥⌘1", "list.bullet", "list table", #selector(showList(_:))),
        (L("このフォルダを検索"), "⌘F", "magnifyingglass", "search filter 名前", #selector(focusSearch(_:))),
        (L("パスを入力"), "⌘L", "text.cursor", "path location address url パス 場所", #selector(focusPath(_:))),
        (L("2ペインを切り替え"), "⌘2", "rectangle.split.2x1", "dual pane", #selector(togglePanes(_:))),
        (L("左右に分割"), "", "rectangle.split.2x1", "split columns side by side vertical", #selector(toggleColumns(_:))),
        (L("上下に分割"), "", "rectangle.split.1x2", "split rows stacked horizontal", #selector(toggleRows(_:))),
        (L("4ペイン"), "", "square.split.2x2", "four quad grid panes", #selector(showFourPanes(_:))),
        (L("分割方向を切り替え"), L("左右／上下"), "rectangle.split.1x2", "split orientation", #selector(toggleOrientation(_:))),
        (L("ペインを切り替え"), "⌃Tab", "rectangle.2.swap", "switch next pane", #selector(switchPane(_:))),
        (L("情報パネルを切り替え"), "⌥⌘I", "sidebar.right", "inspector preview exif", #selector(toggleInspector(_:))),
        (L("サイドバーを切り替え"), "⌥⌘S", "sidebar.left", "sidebar", #selector(toggleSidebar(_:))),
        (L("隠しファイルを切り替え"), "⇧⌘.", "eye", "hidden", #selector(toggleHidden(_:))),
        (L("再読み込み"), "⌘R", "arrow.clockwise", "refresh reload", #selector(refresh(_:))),
        (L("親フォルダ"), "⌘↑", "arrow.up", "parent up", #selector(parentFolder(_:))),
        (L("パンくずを左へ移動"), "⌥←", "chevron.left", "breadcrumb left parent up", #selector(breadcrumbLeft(_:))),
        (L("パンくずを右へ移動"), "⌥→", "chevron.right", "breadcrumb right child forward", #selector(breadcrumbRight(_:))),
        (L("新規タブ"), "⌘T", "plus.square", "new tab", #selector(newTab(_:))),
        (L("前のタブ"), "⇧⌘[", "chevron.left.square", "previous tab", #selector(selectPreviousTab(_:))),
        (L("次のタブ"), "⇧⌘]", "chevron.right.square", "next tab", #selector(selectNextTab(_:))),
        (L("閉じたタブを復元"), "⇧⌘T", "arrow.uturn.backward", "restore tab", #selector(restoreTab(_:))),
        (L("お気に入りを切り替え"), "⇧⌘D", "star", "favorite bookmark", #selector(addFavorite(_:))),
        (L("お気に入りフォルダを追加…"), L("フォルダを選択"), "folder.badge.plus", "favorite add folder", #selector(chooseFavoriteFolders(_:))),
        (L("現在のペインをプリセットに保存…"), "⌃⌘S", "rectangle.split.2x1", "preset save pane layout プリセット 保存 ペイン", #selector(saveCurrentPanesAsPreset(_:))),
        (L("新しいプリセットを作成…"), "", "plus.rectangle.on.rectangle", "preset new create pane layout プリセット 作成 ペイン", #selector(createNewPreset(_:))),
        (L("現在の状態をワークスペースに保存…"), "⇧⌘S", "rectangle.3.group", "workspace save", #selector(saveWorkspace(_:))),
        (L("直前の配置に戻す"), L("ワークスペース切替を戻す"), "arrow.uturn.backward", "workspace undo", #selector(restorePreviousWorkspace(_:))),
        (L("情報を見る"), "⌘I", "info.circle", "get info disk volume capacity available format 情報 ディスク ボリューム 容量 空き", #selector(showGetInfo(_:))),
        (L("ディスクの情報を見る"), "", "externaldrive", "disk volume mount capacity available format ディスク ボリューム マウント 容量 空き", #selector(showCurrentVolumeInfo(_:))),
        (L("ボリュームを取り出す"), "⌘E", "eject.fill", "eject unmount disk volume drive ssd 取り出し アンマウント ディスク ボリューム", #selector(ejectSelectedVolume(_:))),
        (L("フォルダ統計…"), "⇧⌘I", "chart.bar", "statistics size 容量", #selector(showStatistics(_:))),
        (L("操作履歴…"), "⇧⌘H", "clock", "history log", #selector(showHistory(_:))),
        ("Quick Look", "Space", "eye", "preview プレビュー", #selector(quickLook(_:))),
        (L("AirDropで共有…"), L("AirDropで共有"), "square.and.arrow.up", "airdrop share send wireless エアードロップ 共有 送信", #selector(shareSelectedViaAirDrop(_:))),
        (L("共有…"), L("選択項目を共有"), "square.and.arrow.up", "share airdrop mail messages 共有 シェア 送信", #selector(shareSelected(_:))),
        (L("絶対パスをコピー"), "⌥⌘C", "doc.on.clipboard", "copy path", #selector(copyPaths(_:))),
        (L("対向ペインへコピー"), "F5", "doc.on.doc", "copy transfer", #selector(copyToOther(_:))),
        (L("対向ペインへ移動…"), "F6", "arrow.right.doc.on.clipboard", "move transfer", #selector(moveToOther(_:))),
        (L("新規フォルダ…"), "⇧⌘N", "folder.badge.plus", "new folder", #selector(newFolder(_:))),
        (L("タグを付ける…"), TagShortcut.pickerDisplayString, "tag.fill", "tag label assign edit toggle タグ 付与 編集 付ける", #selector(showTagPicker(_:))),
        (L("新しいタグを作成…"), "⌃⌘T", "tag", "new tag create タグ", #selector(newTag(_:))),
        (L("ゴミ箱を空にする…"), "⇧⌘⌫", "trash.slash", "empty trash clear delete ゴミ箱 空にする 削除", #selector(emptyTrash(_:))),
        (L("元の場所に戻す"), L("ゴミ箱の項目を元の場所へ戻す"), "arrow.uturn.left", "put back recover restore trash 戻す 復元 ゴミ箱", #selector(putBackSelected(_:))),
        (L("指定フォルダへ復元…"), L("ゴミ箱の項目を別フォルダへ移動して復元"), "folder.badge.plus", "restore recover trash folder 復元 戻す ゴミ箱", #selector(restoreSelectedToFolder(_:))),
        (L("Finderでゴミ箱を開く"), "", "trash", "trash finder gomi ゴミ箱 ごみばこ", #selector(openTrashInFinder(_:))),
        (L("名前を変更…"), "↩", "pencil", "rename", #selector(renameSelected(_:))),
        (L("複製"), "⌘D", "plus.square.on.square", "duplicate copy", #selector(duplicateSelected(_:))),
        (L("ゴミ箱に入れる…"), "⌘⌫", "trash", "trash delete remove", #selector(trashSelected(_:))),
        (L("ファイル操作を取り消す"), "⌘Z", "arrow.uturn.backward", "undo restore", #selector(undoOperation(_:))),
      ]
      for (title, detail, symbol, keywords, selector) in commands {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        guard validateMenuItem(item) else { continue }
        entries.append(PaletteEntry(title: title, detail: L("操作 ・ ") + detail, symbol: symbol, keywords: keywords,
          run: { [weak self] in
            guard let self, self.validateMenuItem(item) else { NSSound.beep(); return }
            NSApp.sendAction(selector, to: self, from: item)
          }))
      }
      if !activePane.isVirtualLocation && !activePane.isIPhoneLocation {
        entries.append(PaletteEntry(
          title: L("現在のフォルダをGhosttyで開く"), detail: L("操作 ・ ") + activePane.url.lastPathComponent,
          symbol: "terminal", keywords: "ghostty terminal shell 端末",
          run: { [weak self] in
            guard let self, !self.activePane.isVirtualLocation, !self.activePane.isIPhoneLocation else { return }
            self.openGhostty(at: self.activePane.url)
          }))
      }
      if !activePane.isVirtualLocation {
        entries.append(PaletteEntry(
          title: L("現在のフォルダパスをコピー"), detail: L("操作 ・ ") + activePane.url.path,
          symbol: "doc.on.doc", keywords: "copy folder path directory",
          run: { [weak self] in
            guard let self, !self.activePane.isVirtualLocation else { return }
            self.activePane.copyFolderPath()
          }))
      }
      for index in layout.visibleIndices {
        entries.append(PaletteEntry(
          title: L("ペイン%@へ移動", String(index + 1)), detail: L("操作 ・ ") + "⌃\(index + 1)",
          symbol: "rectangle.split.2x2", keywords: "pane focus \(index + 1)",
          run: { [weak self] in
            let item = NSMenuItem(); item.tag = index; self?.selectPane(item)
          }))
      }
      if !busy, favoriteValidationCount == 0, window?.attachedSheet == nil,
         let delegate = NSApp.delegate as? AppDelegate {
        for (lang, title, kw) in [
          (AppLanguage.system, L("言語：システムに合わせる"), "language system 言語"),
          (.japanese, L("言語：日本語"), "language japanese ja 日本語"),
          (.english, L("言語：English"), "language english en 英語"),
        ] {
          entries.append(PaletteEntry(title: title, detail: L("Coveの表示言語"), symbol: "globe", keywords: kw,
            run: {
              let item = NSMenuItem(); item.representedObject = lang.rawValue
              delegate.setLanguage(item)
            }))
        }
      }
      for (title, tag) in [(L("表示密度：コンパクト"), 24), (L("表示密度：標準"), 30), (L("表示密度：ゆったり"), 38)] {
        entries.append(PaletteEntry(title: title, detail: L("リスト行・タイルのサイズ"), symbol: "rectangle.grid.1x2",
          keywords: "density size", run: { [weak self] in
            let item = NSMenuItem(); item.tag = tag; self?.setDensity(item)
          }))
      }
      for (tag, title) in [L("システムに合わせる"), L("ライト"), L("ダーク")].enumerated() {
        entries.append(PaletteEntry(title: L("外観：") + title, detail: L("Coveの外観"), symbol: "circle.lefthalf.filled",
          keywords: "appearance theme " + ["system", "light", "dark"][tag], run: { [weak self] in
            let item = NSMenuItem(); item.tag = tag; self?.setAppearance(item)
          }))
      }
      for kind in FileKindFilter.allCases {
        entries.append(PaletteEntry(title: kind == .all ? L("種類フィルターを解除") : L("%@だけ表示", L(kind.title)),
          detail: L("種類フィルター ・ ") + activePane.tabDisplayTitle, symbol: "line.3.horizontal.decrease.circle",
          keywords: "filter " + kind.rawValue, run: { [weak self] in self?.activePane.setKindFilter(kind) }))
      }
      entries.append(PaletteEntry(
        title: L("タグフィルターを解除"),
        detail: L("タグフィルター ・ ") + activePane.tabDisplayTitle,
        symbol: "tag",
        keywords: "tag filter clear reset all タグ フィルター 絞り込み 解除 すべて",
        run: { [weak self] in self?.activePane.setTagFilter(.all) }))
      entries.append(PaletteEntry(
        title: L("タグなしだけ表示"),
        detail: L("タグフィルター ・ ") + activePane.tabDisplayTitle,
        symbol: "tag.slash",
        keywords: "tag filter untagged none without タグ フィルター 絞り込み タグなし 未分類 なし",
        run: { [weak self] in self?.activePane.setTagFilter(.untagged) }))
      let filterTagStore = TagStore.shared
      for row in filterTagStore.flattenedRows(respectingExpansion: false) {
        let fullPath = filterTagStore.fullPathName(of: row.tag.id)
        entries.append(PaletteEntry(
          title: L("タグで絞り込み：%@", row.tag.name),
          detail: L("タグフィルター ・ ") + fullPath + " · " + activePane.tabDisplayTitle,
          symbol: "line.3.horizontal.decrease.circle",
          keywords: "tag filter タグ フィルター 絞り込み " + fullPath + " " + row.tag.color.title + " " + row.tag.color.rawValue,
          run: { [weak self] in self?.activePane.setTagFilter(.tag(row.tag.id)) }))
      }
      for column in BrowserColumn.allCases {
        entries.append(PaletteEntry(
          title: L("並べ替え：%@", column.title), detail: L("現在のペインの並べ替え"),
          symbol: "arrow.up.arrow.down", keywords: "sort order " + column.rawValue,
          run: { [weak self] in
            guard let self else { return }
            self.activePane.setSort(key: column.rawValue, ascending: self.activePane.currentSortAscending)
          }))
      }
      entries.append(PaletteEntry(
        title: L("並べ替え：昇順／降順を切り替え"), detail: L("現在のペインの並べ替え"),
        symbol: "arrow.up.arrow.down.circle", keywords: "sort ascending descending reverse",
        run: { [weak self] in
          guard let self else { return }
          self.activePane.setSort(key: self.activePane.currentSortKey, ascending: !self.activePane.currentSortAscending)
        }))
      for workspace in StateStore.shared.state.workspaces ?? [] where !busy {
        entries.append(PaletteEntry(title: workspace.name, detail: L("ワークスペース ・ %@ペイン", String(workspace.resolvedLayout.paneCount)),
          symbol: "rectangle.3.group", keywords: "workspace", run: { [weak self] in self?.restoreWorkspace(workspace) }))
      }
    }
    var paths = Set<String>()
    func location(_ url: URL, title: String, symbol: String, category: String, keywords: String = "") {
      let url = url.standardizedFileURL
      guard paths.insert(url.path).inserted else { return }
      entries.append(PaletteEntry(title: title, detail: category + " ・ " + url.path, symbol: symbol,
        keywords: keywords, run: { [weak self] in
          guard let self else { return }
          self.activePane.navigate(url)
          self.window?.makeFirstResponder(self.activePane.fileView)
        }))
    }
    for path in StateStore.shared.state.favorites {
      let url = URL(fileURLWithPath: path)
      location(url, title: url.lastPathComponent, symbol: "star", category: L("お気に入り"))
    }
    for path in StateStore.shared.state.recent {
      let url = URL(fileURLWithPath: path)
      location(url, title: url.lastPathComponent.isEmpty ? "/" : url.lastPathComponent, symbol: "clock", category: L("最近のフォルダ"))
    }
    for row in sidebar.rows {
      if let url = row.url { location(url, title: row.title, symbol: row.symbol, category: L("場所")) }
    }
    for pane in panes {
      for tab in pane.tabs {
        if case .folder(let u) = tab.target {
          location(u, title: u.lastPathComponent.isEmpty ? "/" : u.lastPathComponent, symbol: "folder", category: L("開いているタブ"))
        }
      }
    }
    entries.append(PaletteEntry(
      title: L("ゴミ箱"),
      detail: L("場所") + " ・ " + DirectoryService.homeTrashURL().path,
      symbol: "trash",
      keywords: "trash bin gomi ゴミ箱 ごみばこ",
      run: { [weak self] in
        guard let self else { return }
        self.activePane.openTrash()
        self.window?.makeFirstResponder(self.activePane.fileView)
      }))
    for preset in PresetStore.shared.presets where !busy {
      entries.append(PaletteEntry(
        title: preset.name,
        detail: L("プリセット") + " ・ " + preset.layout.localizedTitle + " ・ " + preset.folderSummary,
        symbol: preset.layout.symbol,
        keywords: "preset プリセット " + preset.layout.rawValue + " " + preset.folderPaths.joined(separator: " "),
        run: { [weak self] in self?.applyPreset(preset, openInNewTabs: false) }))
    }
    let tagStore = TagStore.shared
    for row in tagStore.flattenedRows(respectingExpansion: false) {
      let fullPath = tagStore.fullPathName(of: row.tag.id)
      entries.append(PaletteEntry(
        title: row.tag.name,
        detail: L("タグ") + " ・ " + fullPath + " (\(row.itemCount))",
        symbol: "tag.fill",
        keywords: "tag タグ " + fullPath,
        run: { [weak self] in
          guard let self else { return }
          self.activePane.openTag(row.tag.id)
          self.window?.makeFirstResponder(self.activePane.fileView)
        }))
    }
    let controller = CommandPalette(title: locationsOnly ? L("フォルダへ移動") : L("コマンドと場所"), entries: entries,
      allowPaths: true, openPath: { [weak self] url in
        guard let self else { return }
        self.activePane.openDirectPath(url)
        self.window?.makeFirstResponder(self.activePane.fileView)
      })
    controller.onClose = { [weak self, weak controller] in
      if self?.palette === controller { self?.palette = nil }
    }
    palette = controller
    controller.present(relativeTo: window)
  }
}
