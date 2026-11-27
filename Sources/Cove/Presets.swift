import AppKit
import CoveCore

extension PaneLayout {
  var symbol: String {
    switch self {
    case .single: "rectangle"
    case .columns: "rectangle.split.2x1"
    case .rows: "rectangle.split.1x2"
    case .grid: "square.split.2x2"
    }
  }

  @MainActor var localizedTitle: String {
    switch self {
    case .single: L("1ペイン")
    case .columns: L("左右2ペイン")
    case .rows: L("上下2ペイン")
    case .grid: L("4ペイン")
    }
  }

  @MainActor func slotLabel(at slot: Int) -> String {
    switch self {
    case .single:
      return L("ペイン 1")
    case .columns:
      return slot == 0 ? L("ペイン 1（左）") : L("ペイン 2（右）")
    case .rows:
      return slot == 0 ? L("ペイン 1（上）") : L("ペイン 2（下）")
    case .grid:
      let labels = [
        L("ペイン 1（左上）"), L("ペイン 2（右上）"),
        L("ペイン 3（左下）"), L("ペイン 4（右下）"),
      ]
      return labels[min(max(0, slot), labels.count - 1)]
    }
  }
}

extension PanePreset {
  @MainActor var detailedToolTip: String {
    var lines: [String] = ["\(name)（\(layout.localizedTitle)）"]
    for (slot, path) in folderPaths.enumerated() {
      lines.append("\(layout.slotLabel(at: slot)): \(path)")
    }
    return lines.joined(separator: "\n")
  }
}

@MainActor final class PresetStore: ObservableObject {
  static var shared = PresetStore()
  nonisolated static let didChangeNotification = Notification.Name("CovePresetStoreDidChange")

  let fileURL: URL
  @Published private(set) var catalog: PanePresetCatalog

  var presets: [PanePreset] { catalog.presets }

  init(fileURL: URL = StateStore.shared.directory.appendingPathComponent("presets.json")) {
    self.fileURL = fileURL
    if let data = try? Data(contentsOf: fileURL),
       let decoded = try? JSONDecoder().decode(PanePresetCatalog.self, from: data)
    {
      catalog = decoded
    } else {
      catalog = PanePresetCatalog()
    }
  }

  private func persistAndNotify() {
    do {
      try FileManager.default.createDirectory(
        at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
      try JSONEncoder().encode(catalog).write(to: fileURL, options: .atomic)
    } catch {
      NSLog("Cove presets: %@", errorText(error))
    }
    NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
  }

  func preset(id: UUID) -> PanePreset? { catalog.preset(id: id) }

  @discardableResult
  func createPreset(name: String, layout: PaneLayout, folderPaths: [String]) throws -> PanePreset {
    let created = try catalog.createPreset(name: name, layout: layout, folderPaths: folderPaths)
    persistAndNotify()
    return created
  }

  @discardableResult
  func updatePreset(id: UUID, name: String, layout: PaneLayout, folderPaths: [String]) throws -> PanePreset {
    let updated = try catalog.updatePreset(id: id, name: name, layout: layout, folderPaths: folderPaths)
    persistAndNotify()
    return updated
  }

  @discardableResult
  func duplicatePreset(id: UUID) throws -> PanePreset {
    let copy = try catalog.duplicatePreset(id: id)
    persistAndNotify()
    return copy
  }

  @discardableResult
  func deletePreset(id: UUID) -> Bool {
    let removed = catalog.deletePreset(id: id)
    if removed { persistAndNotify() }
    return removed
  }

  @discardableResult
  func movePreset(id: UUID, by delta: Int) -> Bool {
    let moved = catalog.movePreset(id: id, by: delta)
    if moved { persistAndNotify() }
    return moved
  }

  func migratePath(from oldPath: String, to newPath: String, includeDescendants: Bool = true) {
    if catalog.migratePath(from: oldPath, to: newPath, includeDescendants: includeDescendants) {
      persistAndNotify()
    }
  }
}

@MainActor final class PresetEditorView: NSView {
  let nameField = NSTextField()
  let layoutControl = NSSegmentedControl()
  private(set) var rowViews: [NSStackView] = []
  private(set) var slotLabels: [NSTextField] = []
  private(set) var pathFields: [NSTextField] = []
  private(set) var chooseButtons: [NSButton] = []
  private let currentSnapshot: (layout: PaneLayout, paths: [String])?
  private let layouts: [PaneLayout] = [.single, .columns, .rows, .grid]

  var selectedLayout: PaneLayout {
    let index = layoutControl.selectedSegment
    return layouts.indices.contains(index) ? layouts[index] : .columns
  }

  init(
    initialName: String,
    initialLayout: PaneLayout,
    initialPaths: [String],
    currentSnapshot: (layout: PaneLayout, paths: [String])?
  ) {
    self.currentSnapshot = currentSnapshot
    let contentWidth: CGFloat = 508
    super.init(frame: NSRect(x: 0, y: 0, width: contentWidth + 4, height: 260))

    let nameTitle = NSTextField(labelWithString: L("プリセット名"))
    nameTitle.font = .systemFont(ofSize: 11, weight: .medium)
    nameTitle.textColor = .secondaryLabelColor
    nameField.stringValue = initialName
    nameField.placeholderString = L("プリセット名を入力")
    nameField.translatesAutoresizingMaskIntoConstraints = false
    nameField.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true

    let layoutTitle = NSTextField(labelWithString: L("ペイン構成"))
    layoutTitle.font = .systemFont(ofSize: 11, weight: .medium)
    layoutTitle.textColor = .secondaryLabelColor

    layoutControl.segmentCount = layouts.count
    layoutControl.trackingMode = .selectOne
    layoutControl.controlSize = .regular
    for (i, item) in layouts.enumerated() {
      layoutControl.setLabel(item.localizedTitle, forSegment: i)
      layoutControl.setImage(
        NSImage(systemSymbolName: item.symbol, accessibilityDescription: item.localizedTitle),
        forSegment: i)
      layoutControl.setWidth(122, forSegment: i)
    }
    layoutControl.selectedSegment = layouts.firstIndex(of: initialLayout) ?? 0
    layoutControl.target = self
    layoutControl.action = #selector(layoutChanged)

    let foldersHeader = NSTextField(labelWithString: L("各ペインで開くフォルダ"))
    foldersHeader.font = .systemFont(ofSize: 11, weight: .medium)
    foldersHeader.textColor = .secondaryLabelColor

    var headerItems: [NSView] = [foldersHeader, NSView()]
    if currentSnapshot != nil {
      let capture = NSButton(
        title: L("現在のペインを取り込む"), target: self, action: #selector(loadCurrentPanes))
      capture.bezelStyle = .rounded
      capture.controlSize = .small
      headerItems.append(capture)
    }
    let foldersHeaderRow = horizontal(headerItems, spacing: 8)
    foldersHeaderRow.translatesAutoresizingMaskIntoConstraints = false
    foldersHeaderRow.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true

    let fallback = FileManager.default.homeDirectoryForCurrentUser.path
    let rowsStack = NSStackView()
    rowsStack.orientation = .vertical
    rowsStack.alignment = .leading
    rowsStack.spacing = 8
    rowsStack.translatesAutoresizingMaskIntoConstraints = false

    for slot in 0..<4 {
      let label = NSTextField(labelWithString: PaneLayout.grid.slotLabel(at: slot))
      label.font = .systemFont(ofSize: 12)
      label.textColor = .secondaryLabelColor
      label.lineBreakMode = .byTruncatingTail
      label.translatesAutoresizingMaskIntoConstraints = false
      label.setContentCompressionResistancePriority(.required, for: .horizontal)
      label.widthAnchor.constraint(equalToConstant: 140).isActive = true

      let field = NSTextField(string: initialPaths.indices.contains(slot) ? initialPaths[slot] : fallback)
      field.font = .systemFont(ofSize: 12)
      field.placeholderString = "/Users/..."
      field.translatesAutoresizingMaskIntoConstraints = false
      field.widthAnchor.constraint(equalToConstant: 276).isActive = true

      let choose = NSButton(title: L("選択…"), target: self, action: #selector(chooseFolder(_:)))
      choose.tag = slot
      choose.bezelStyle = .rounded
      choose.controlSize = .small
      choose.translatesAutoresizingMaskIntoConstraints = false
      choose.setContentHuggingPriority(.required, for: .horizontal)
      choose.setContentCompressionResistancePriority(.required, for: .horizontal)
      choose.widthAnchor.constraint(greaterThanOrEqualToConstant: 78).isActive = true

      let row = horizontal([label, field, choose], spacing: 6)
      slotLabels.append(label)
      pathFields.append(field)
      chooseButtons.append(choose)
      rowViews.append(row)
      rowsStack.addArrangedSubview(row)
    }

    let root = NSStackView(views: [
      nameTitle, nameField, layoutTitle, layoutControl, foldersHeaderRow, rowsStack,
    ])
    root.orientation = .vertical
    root.alignment = .leading
    root.spacing = 6
    root.setCustomSpacing(10, after: nameField)
    root.setCustomSpacing(12, after: layoutControl)
    root.setCustomSpacing(8, after: foldersHeaderRow)
    root.translatesAutoresizingMaskIntoConstraints = false
    addSubview(root)
    NSLayoutConstraint.activate([
      root.topAnchor.constraint(equalTo: topAnchor),
      root.leadingAnchor.constraint(equalTo: leadingAnchor),
      root.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
      root.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),
    ])

    // Measure with all 4 rows visible so switching 1/2 -> 4 panes inside NSAlert never clips row 4.
    let fullSize = root.fittingSize
    let width = max(contentWidth + 4, ceil(fullSize.width))
    let height = max(256, ceil(fullSize.height))
    frame = NSRect(origin: .zero, size: NSSize(width: width, height: height))
    syncLayoutUI()
    layoutSubtreeIfNeeded()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func selectLayout(_ layout: PaneLayout) {
    layoutControl.selectedSegment = layouts.firstIndex(of: layout) ?? 0
    syncLayoutUI()
  }

  @objc private func layoutChanged() {
    syncLayoutUI()
  }

  @objc private func loadCurrentPanes() {
    guard let snapshot = currentSnapshot else { return }
    layoutControl.selectedSegment = layouts.firstIndex(of: snapshot.layout) ?? 0
    for (slot, path) in snapshot.paths.prefix(4).enumerated() {
      pathFields[slot].stringValue = path
    }
    syncLayoutUI()
  }

  @objc private func chooseFolder(_ sender: NSButton) {
    let slot = sender.tag
    guard pathFields.indices.contains(slot) else { return }
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.prompt = L("選択")
    let current = NSString(string: pathFields[slot].stringValue).expandingTildeInPath
    var isDir: ObjCBool = false
    if !current.isEmpty, FileManager.default.fileExists(atPath: current, isDirectory: &isDir), isDir.boolValue {
      panel.directoryURL = URL(fileURLWithPath: current)
    }
    if panel.runModal() == .OK, let picked = panel.url {
      pathFields[slot].stringValue = picked.standardizedFileURL.path
    }
  }

  private func syncLayoutUI() {
    let layout = selectedLayout
    let count = layout.paneCount
    for slot in 0..<4 {
      rowViews[slot].isHidden = slot >= count
      if slot < count {
        slotLabels[slot].stringValue = layout.slotLabel(at: slot)
      }
    }
  }

  func resolvedPaths() -> [String] {
    (0..<selectedLayout.paneCount).map { slot in
      let raw = pathFields[slot].stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
      return raw.isEmpty ? "" : NSString(string: raw).expandingTildeInPath
    }
  }
}

@MainActor enum PresetEditorDialog {
  struct Result {
    let name: String
    let layout: PaneLayout
    let folderPaths: [String]
  }

  static func present(
    title: String,
    confirmTitle: String,
    initialName: String,
    initialLayout: PaneLayout,
    initialPaths: [String],
    currentSnapshot: (layout: PaneLayout, paths: [String])? = nil
  ) -> Result? {
    let alert = NSAlert()
    alert.messageText = title
    alert.addButton(withTitle: confirmTitle)
    alert.addButton(withTitle: L("キャンセル"))
    let editor = PresetEditorView(
      initialName: initialName, initialLayout: initialLayout,
      initialPaths: initialPaths, currentSnapshot: currentSnapshot)
    alert.accessoryView = editor
    alert.window.initialFirstResponder = editor.nameField
    guard alert.runModal() == .alertFirstButtonReturn else { return nil }
    return Result(
      name: editor.nameField.stringValue,
      layout: editor.selectedLayout,
      folderPaths: editor.resolvedPaths())
  }
}

@MainActor final class PresetMenuDelegate: NSObject, NSMenuDelegate {
  weak var owner: BrowserWindowController?
  init(owner: BrowserWindowController) { self.owner = owner }

  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()
    guard let owner else { return }

    let saveCurrent = NSMenuItem(
      title: L("現在のペインをプリセットに保存…"),
      action: #selector(BrowserWindowController.saveCurrentPanesAsPreset(_:)),
      keyEquivalent: "s")
    saveCurrent.keyEquivalentModifierMask = [.command, .control]
    saveCurrent.target = owner
    menu.addItem(saveCurrent)

    let createNew = NSMenuItem(
      title: L("新しいプリセットを作成…"),
      action: #selector(BrowserWindowController.createNewPreset(_:)),
      keyEquivalent: "")
    createNew.target = owner
    menu.addItem(createNew)

    menu.addItem(.separator())

    let presets = PresetStore.shared.presets
    if presets.isEmpty {
      let empty = NSMenuItem(title: L("保存したプリセットはありません"), action: nil, keyEquivalent: "")
      empty.isEnabled = false
      menu.addItem(empty)
      return
    }

    for (index, preset) in presets.enumerated() {
      let key = index < 9 ? String(index + 1) : ""
      let item = NSMenuItem(
        title: preset.name,
        action: #selector(BrowserWindowController.openPresetFromMenu(_:)),
        keyEquivalent: key)
      if !key.isEmpty { item.keyEquivalentModifierMask = [.control, .shift] }
      item.target = owner
      item.representedObject = preset.id.uuidString
      item.image = NSImage(systemSymbolName: preset.layout.symbol, accessibilityDescription: preset.layout.localizedTitle)
      item.toolTip = preset.detailedToolTip
      menu.addItem(item)
    }

    menu.addItem(.separator())

    let groups: [(String, Selector)] = [
      (L("新しいタブで開く"), #selector(BrowserWindowController.openPresetInNewTabsFromMenu(_:))),
      (L("プリセットを編集…"), #selector(BrowserWindowController.editPresetFromMenu(_:))),
      (L("現在のペインで更新"), #selector(BrowserWindowController.updatePresetFromCurrentPanesMenu(_:))),
      (L("プリセットを削除…"), #selector(BrowserWindowController.deletePresetFromMenu(_:))),
    ]
    for (title, action) in groups {
      let root = NSMenuItem(title: title, action: nil, keyEquivalent: "")
      let sub = NSMenu(title: title)
      for preset in presets {
        let item = NSMenuItem(title: preset.name, action: action, keyEquivalent: "")
        item.target = owner
        item.representedObject = preset.id.uuidString
        item.image = NSImage(systemSymbolName: preset.layout.symbol, accessibilityDescription: nil)
        sub.addItem(item)
      }
      root.submenu = sub
      menu.addItem(root)
    }
  }
}

extension BrowserWindowController {
  func currentPanePathsSnapshot() -> (layout: PaneLayout, paths: [String]) {
    (layout, panes.map { $0.url.standardizedFileURL.path })
  }

  func applyPreset(_ preset: PanePreset, openInNewTabs: Bool = false) {
    guard !busy else { NSSound.beep(); return }
    presetStatusTask?.cancel()
    let wasRestoring = restoringWorkspace
    previousWorkspace = captureWorkspace(name: L("直前の配置"))
    restoringWorkspace = true
    if preset.layout != .single { lastSplitLayout = preset.layout }
    layout = preset.layout
    applyPaneLayout(balance: true)
    let visible = Set(layout.visibleIndices)
    for index in panes.indices where !visible.contains(index) && panes[index].isViewLoaded {
      panes[index].suspendWhenHidden()
    }
    for (paneIndex, path) in preset.paneMappings where panes.indices.contains(paneIndex) {
      let url = URL(fileURLWithPath: path)
      panes[paneIndex].loadViewIfNeeded()
      if openInNewTabs {
        panes[paneIndex].openInNewTab(url)
      } else {
        panes[paneIndex].navigate(url)
      }
    }
    activate(panes[0])
    sidebar.refresh()
    window?.makeFirstResponder(activePane.fileView)
    restoringWorkspace = wasRestoring
    saveState()

    let presetName = preset.name
    let checkPaths = preset.folderPaths
    presetStatusTask = Task { [weak self] in
      let missingCount = await Task.detached(priority: .utility) { () -> Int in
        let fm = FileManager.default
        return checkPaths.filter { path in
          var isDir: ObjCBool = false
          return !(fm.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue)
        }.count
      }.value
      guard let self, !Task.isCancelled, !self.busy else { return }
      if missingCount > 0 {
        status(L("プリセット「%@」を開きました（%@件のフォルダが見つかりません）", presetName, String(missingCount)))
      } else {
        status(L("プリセット「%@」を開きました", presetName))
      }
    }
  }

  static func nextAvailablePresetName(base: String, existingNames: [String]) -> String {
    let trimmed = String(base.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
    let seed = trimmed.isEmpty ? L("プリセット") : trimmed
    let lowered = Set(existingNames.map { $0.lowercased() })
    if !lowered.contains(seed.lowercased()) { return seed }
    for n in 2...1000 {
      let suffix = " \(n)"
      let stem = String(seed.prefix(max(1, 60 - suffix.count)))
      let candidate = stem + suffix
      if !lowered.contains(candidate.lowercased()) { return candidate }
    }
    return seed
  }

  private static func mergedDraftPaths(_ previous: [String], with submitted: [String]) -> [String] {
    let fallback = FileManager.default.homeDirectoryForCurrentUser.path
    return (0..<4).map { slot in
      if submitted.indices.contains(slot) { return submitted[slot] }
      if previous.indices.contains(slot) { return previous[slot] }
      return fallback
    }
  }

  @objc func saveCurrentPanesAsPreset(_ sender: Any?) {
    guard !busy else { return }
    let snapshot = currentPanePathsSnapshot()
    let visiblePaths = Array(snapshot.paths.prefix(snapshot.layout.paneCount))
    let suggested = visiblePaths.map {
      let n = URL(fileURLWithPath: $0).lastPathComponent
      return n.isEmpty ? "/" : n
    }.joined(separator: " / ")
    var draftName = Self.nextAvailablePresetName(
      base: String(suggested.prefix(40)),
      existingNames: PresetStore.shared.presets.map(\.name))
    var draftLayout = snapshot.layout
    var draftPaths = snapshot.paths
    while true {
      guard let result = PresetEditorDialog.present(
        title: L("現在のペインをプリセットに保存"),
        confirmTitle: L("保存"),
        initialName: draftName,
        initialLayout: draftLayout,
        initialPaths: draftPaths,
        currentSnapshot: snapshot)
      else { return }
      draftName = result.name
      draftLayout = result.layout
      draftPaths = Self.mergedDraftPaths(draftPaths, with: result.folderPaths)
      do {
        let created = try PresetStore.shared.createPreset(
          name: result.name, layout: result.layout, folderPaths: result.folderPaths)
        status(L("プリセット「%@」を保存しました", created.name))
        return
      } catch { showError(error) }
    }
  }

  @objc func createNewPreset(_ sender: Any?) {
    guard !busy else { return }
    let snapshot = currentPanePathsSnapshot()
    var draftName = ""
    var draftLayout = snapshot.layout
    var draftPaths = snapshot.paths
    while true {
      guard let result = PresetEditorDialog.present(
        title: L("新しいプリセットを作成"),
        confirmTitle: L("作成"),
        initialName: draftName,
        initialLayout: draftLayout,
        initialPaths: draftPaths,
        currentSnapshot: snapshot)
      else { return }
      draftName = result.name
      draftLayout = result.layout
      draftPaths = Self.mergedDraftPaths(draftPaths, with: result.folderPaths)
      do {
        let created = try PresetStore.shared.createPreset(
          name: result.name, layout: result.layout, folderPaths: result.folderPaths)
        status(L("プリセット「%@」を作成しました", created.name))
        return
      } catch { showError(error) }
    }
  }

  func editPreset(id: UUID) {
    guard !busy, let existing = PresetStore.shared.preset(id: id) else { return }
    let snapshot = currentPanePathsSnapshot()
    var paddedPaths = existing.folderPaths
    for i in paddedPaths.count..<4 {
      paddedPaths.append(snapshot.paths.indices.contains(i) ? snapshot.paths[i] : FileManager.default.homeDirectoryForCurrentUser.path)
    }
    var draftName = existing.name
    var draftLayout = existing.layout
    var draftPaths = paddedPaths
    while true {
      guard let result = PresetEditorDialog.present(
        title: L("プリセットを編集"),
        confirmTitle: L("保存"),
        initialName: draftName,
        initialLayout: draftLayout,
        initialPaths: draftPaths,
        currentSnapshot: snapshot)
      else { return }
      draftName = result.name
      draftLayout = result.layout
      draftPaths = Self.mergedDraftPaths(draftPaths, with: result.folderPaths)
      do {
        let updated = try PresetStore.shared.updatePreset(
          id: id, name: result.name, layout: result.layout, folderPaths: result.folderPaths)
        status(L("プリセット「%@」を更新しました", updated.name))
        return
      } catch { showError(error) }
    }
  }

  func updatePresetFromCurrentPanes(id: UUID) {
    guard !busy, let existing = PresetStore.shared.preset(id: id) else { return }
    let snapshot = currentPanePathsSnapshot()
    let visiblePaths = Array(snapshot.paths.prefix(snapshot.layout.paneCount))
    do {
      let updated = try PresetStore.shared.updatePreset(
        id: id, name: existing.name, layout: snapshot.layout, folderPaths: visiblePaths)
      status(L("プリセット「%@」を現在のペインで更新しました", updated.name))
    } catch { showError(error) }
  }

  func duplicatePreset(id: UUID) {
    guard !busy else { return }
    do {
      let copy = try PresetStore.shared.duplicatePreset(id: id)
      status(L("プリセット「%@」を作成しました", copy.name))
    } catch { showError(error) }
  }

  func movePreset(id: UUID, by delta: Int) {
    _ = PresetStore.shared.movePreset(id: id, by: delta)
  }

  func deletePreset(id: UUID) {
    guard !busy, let existing = PresetStore.shared.preset(id: id) else { return }
    guard confirm(
      L("プリセット「%@」を削除しますか？", existing.name),
      L("フォルダとファイルは変更されません。"),
      button: L("プリセットを削除"))
    else { return }
    if PresetStore.shared.deletePreset(id: id) {
      status(L("プリセット「%@」を削除しました", existing.name))
    }
  }

  private func preset(for sender: NSMenuItem) -> PanePreset? {
    guard let raw = sender.representedObject as? String, let id = UUID(uuidString: raw) else { return nil }
    return PresetStore.shared.preset(id: id)
  }

  @objc func openPresetFromMenu(_ sender: NSMenuItem) {
    if let p = preset(for: sender) { applyPreset(p, openInNewTabs: false) }
  }

  @objc func openPresetInNewTabsFromMenu(_ sender: NSMenuItem) {
    if let p = preset(for: sender) { applyPreset(p, openInNewTabs: true) }
  }

  @objc func editPresetFromMenu(_ sender: NSMenuItem) {
    if let p = preset(for: sender) { editPreset(id: p.id) }
  }

  @objc func updatePresetFromCurrentPanesMenu(_ sender: NSMenuItem) {
    if let p = preset(for: sender) { updatePresetFromCurrentPanes(id: p.id) }
  }

  @objc func deletePresetFromMenu(_ sender: NSMenuItem) {
    if let p = preset(for: sender) { deletePreset(id: p.id) }
  }
}
