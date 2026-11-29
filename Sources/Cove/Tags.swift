import AppKit
import CoveCore
import SwiftUI

extension TagColor {
  @MainActor var nsColor: NSColor {
    switch self {
    case .red: .systemRed
    case .orange: .systemOrange
    case .yellow: .systemYellow
    case .green: .systemGreen
    case .blue: .systemBlue
    case .purple: .systemPurple
    case .pink: .systemPink
    case .gray: .systemGray
    }
  }

  @MainActor var swiftUIColor: Color { Color(nsColor: nsColor) }

  @MainActor var title: String {
    switch self {
    case .red: L("赤")
    case .orange: L("オレンジ")
    case .yellow: L("黄")
    case .green: L("緑")
    case .blue: L("青")
    case .purple: L("紫")
    case .pink: L("ピンク")
    case .gray: L("グレー")
    }
  }

  @MainActor func dotImage(diameter: CGFloat = 10) -> NSImage {
    let size = NSSize(width: diameter + 2, height: diameter + 2)
    let color = nsColor
    return NSImage(size: size, flipped: false) { rect in
      let dotRect = NSRect(
        x: (rect.width - diameter) / 2, y: (rect.height - diameter) / 2,
        width: diameter, height: diameter)
      color.setFill()
      NSBezierPath(ovalIn: dotRect).fill()
      return true
    }
  }
}

@MainActor final class TagStore: ObservableObject {
  static var shared = TagStore()
  nonisolated static let didChangeNotification = Notification.Name("CoveTagStoreDidChange")
  nonisolated static let expansionOnlyKey = "expansionOnly"

  let fileURL: URL
  @Published private(set) var catalog: TagCatalog
  private var tagByID: [UUID: TagItem] = [:]

  init(fileURL: URL = StateStore.shared.directory.appendingPathComponent("tags.json")) {
    self.fileURL = fileURL
    if let data = try? Data(contentsOf: fileURL),
       let decoded = try? JSONDecoder().decode(TagCatalog.self, from: data) {
      catalog = decoded
    } else {
      catalog = TagCatalog()
    }
    rebuildIndex()
  }

  private func rebuildIndex() {
    tagByID = Dictionary(catalog.tags.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
  }

  private func persistAndNotify(expansionOnly: Bool = false) {
    rebuildIndex()
    do {
      try FileManager.default.createDirectory(
        at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
      try JSONEncoder().encode(catalog).write(to: fileURL, options: .atomic)
    } catch {
      NSLog("Cove tags: %@", errorText(error))
    }
    NotificationCenter.default.post(
      name: Self.didChangeNotification, object: self,
      userInfo: [Self.expansionOnlyKey: expansionOnly])
  }

  func tag(id: UUID) -> TagItem? { tagByID[id] }

  func tags(forPath path: String) -> [TagItem] {
    let normalized = TagCatalog.normalizePath(path)
    return (catalog.assignments[normalized] ?? []).compactMap { tagByID[$0] }
  }

  func fullPathName(of id: UUID) -> String {
    catalog.fullPathName(of: id)
  }

  func lineage(of id: UUID) -> [TagItem] {
    catalog.lineage(of: id)
  }

  func flattenedRows(respectingExpansion: Bool = true) -> [FlattenedTagRow] {
    catalog.flattenedRows(respectingExpansion: respectingExpansion)
  }

  func quickShortcutRows(limit: Int = TagShortcut.quickToggleLimit) -> [FlattenedTagRow] {
    Array(flattenedRows(respectingExpansion: false).prefix(limit))
  }

  func quickShortcutIndexMap(limit: Int = TagShortcut.quickToggleLimit) -> [UUID: Int] {
    var map: [UUID: Int] = [:]
    for (index, row) in quickShortcutRows(limit: limit).enumerated() {
      map[row.tag.id] = index
    }
    return map
  }

  func paths(matching tagID: UUID) -> [String] {
    catalog.paths(matching: tagID)
  }

  func selectionState(for tagID: UUID, paths: [String]) -> TagSelectionState {
    catalog.selectionState(for: tagID, paths: paths)
  }

  @discardableResult
  func createTag(name: String, color: TagColor, parentID: UUID? = nil) throws -> TagItem {
    let created = try catalog.createTag(name: name, color: color, parentID: parentID)
    persistAndNotify()
    return created
  }

  func updateTag(id: UUID, name: String, color: TagColor, parentID: UUID?) throws {
    try catalog.updateTag(id: id, name: name, color: color, parentID: parentID)
    persistAndNotify()
  }

  func renameTag(id: UUID, to name: String) throws {
    try catalog.renameTag(id: id, to: name)
    persistAndNotify()
  }

  func recolorTag(id: UUID, to color: TagColor) throws {
    try catalog.recolorTag(id: id, to: color)
    persistAndNotify()
  }

  func moveTag(id: UUID, toParent parentID: UUID?) throws {
    try catalog.moveTag(id: id, toParent: parentID)
    persistAndNotify()
  }

  @discardableResult
  func deleteTag(id: UUID) -> Int {
    let removed = catalog.deleteTag(id: id)
    persistAndNotify()
    return removed
  }

  func setExpanded(_ expanded: Bool, for id: UUID) {
    let before = catalog.expandedTagIDs
    catalog.setExpanded(expanded, for: id)
    if catalog.expandedTagIDs != before { persistAndNotify(expansionOnly: true) }
  }

  func toggleExpanded(for id: UUID) {
    let currently = catalog.expandedTagIDs.contains(id)
    setExpanded(!currently, for: id)
  }

  func expandAll() {
    let before = catalog.expandedTagIDs
    catalog.expandAll()
    if catalog.expandedTagIDs != before { persistAndNotify(expansionOnly: true) }
  }

  func collapseAll() {
    let before = catalog.expandedTagIDs
    catalog.collapseAll()
    if catalog.expandedTagIDs != before { persistAndNotify(expansionOnly: true) }
  }

  func setIncludeSubtagItems(_ include: Bool) {
    guard catalog.includeSubtagItems != include else { return }
    catalog.includeSubtagItems = include
    persistAndNotify()
  }

  @discardableResult
  func assign(tagID: UUID, to paths: [String]) -> Int {
    let added = catalog.assign(tagID: tagID, to: paths)
    if added > 0 { persistAndNotify() }
    return added
  }

  @discardableResult
  func unassign(tagID: UUID, from paths: [String]) -> Int {
    let removed = catalog.unassign(tagID: tagID, from: paths)
    if removed > 0 { persistAndNotify() }
    return removed
  }

  @discardableResult
  func toggle(tagID: UUID, for paths: [String]) -> Bool {
    let state = catalog.selectionState(for: tagID, paths: paths)
    if state == .all {
      _ = unassign(tagID: tagID, from: paths)
      return false
    } else {
      _ = assign(tagID: tagID, to: paths)
      return true
    }
  }

  @discardableResult
  func removeAllTags(from paths: [String]) -> Int {
    let cleared = catalog.removeAllTags(from: paths)
    if cleared > 0 { persistAndNotify() }
    return cleared
  }

  func migratePath(from oldPath: String, to newPath: String, includeDescendants: Bool = true) {
    let before = catalog.assignments
    catalog.migratePath(from: oldPath, to: newPath, includeDescendants: includeDescendants)
    if catalog.assignments != before { persistAndNotify() }
  }
}

/// Compact row of colored tag dots drawn without child view overhead.
@MainActor final class TagDotsView: NSView {
  var colors: [TagColor] = [] {
    didSet {
      isHidden = colors.isEmpty
      invalidateIntrinsicContentSize()
      needsDisplay = true
    }
  }
  private let dotDiameter: CGFloat = 7
  private let step: CGFloat = 6

  override var intrinsicContentSize: NSSize {
    let count = min(colors.count, 3)
    guard count > 0 else { return NSSize(width: 0, height: 10) }
    return NSSize(width: dotDiameter + CGFloat(count - 1) * step + 2, height: 10)
  }

  override func draw(_ dirtyRect: NSRect) {
    let visible = Array(colors.prefix(3))
    guard !visible.isEmpty else { return }
    let totalWidth = dotDiameter + CGFloat(visible.count - 1) * step
    let startX = max(1, (bounds.width - totalWidth) / 2)
    let y = (bounds.height - dotDiameter) / 2
    for (index, color) in visible.enumerated() {
      let rect = NSRect(x: startX + CGFloat(index) * step, y: y, width: dotDiameter, height: dotDiameter)
      let path = NSBezierPath(ovalIn: rect)
      color.nsColor.setFill()
      path.fill()
      NSColor.windowBackgroundColor.withAlphaComponent(0.75).setStroke()
      path.lineWidth = 0.75
      path.stroke()
    }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }
}

@MainActor private final class ColorDotButton: NSButton {
  let tagColor: TagColor
  var picked = false { didSet { needsDisplay = true } }

  init(color: TagColor, target: AnyObject, action: Selector) {
    self.tagColor = color
    super.init(frame: NSRect(x: 0, y: 0, width: 24, height: 24))
    title = ""
    isBordered = false
    toolTip = color.title
    setAccessibilityLabel(color.title)
    self.target = target
    self.action = action
    translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      widthAnchor.constraint(equalToConstant: 24),
      heightAnchor.constraint(equalToConstant: 24),
    ])
  }
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func draw(_ dirtyRect: NSRect) {
    let dotRect = bounds.insetBy(dx: 5, dy: 5)
    tagColor.nsColor.setFill()
    NSBezierPath(ovalIn: dotRect).fill()
    if picked {
      let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 2, dy: 2))
      NSColor.controlAccentColor.setStroke()
      ring.lineWidth = 1.75
      ring.stroke()
    }
  }
}

@MainActor private final class TagColorSwatchPicker: NSView {
  var selectedColor: TagColor { didSet { syncSelection() } }
  private var buttons: [ColorDotButton] = []

  init(initial: TagColor) {
    selectedColor = initial
    super.init(frame: NSRect(x: 0, y: 0, width: 224, height: 26))
    let stack = NSStackView()
    stack.orientation = .horizontal
    stack.spacing = 4
    stack.alignment = .centerY
    stack.translatesAutoresizingMaskIntoConstraints = false
    for color in TagColor.allCases {
      let button = ColorDotButton(color: color, target: self, action: #selector(pick(_:)))
      buttons.append(button)
      stack.addArrangedSubview(button)
    }
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor),
      stack.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
    syncSelection()
  }
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  @objc private func pick(_ sender: ColorDotButton) {
    selectedColor = sender.tagColor
  }

  private func syncSelection() {
    for button in buttons { button.picked = button.tagColor == selectedColor }
  }
}

@MainActor enum TagEditorDialog {
  struct Result {
    let name: String
    let color: TagColor
    let parentID: UUID?
  }

  static func present(
    title: String,
    confirmTitle: String,
    initialName: String = "",
    initialColor: TagColor = .blue,
    initialParentID: UUID? = nil,
    excludingSubtreeOf editingID: UUID? = nil,
    store: TagStore = .shared
  ) -> Result? {
    let alert = NSAlert()
    alert.messageText = title
    alert.addButton(withTitle: confirmTitle)
    alert.addButton(withTitle: L("キャンセル"))

    let nameLabel = NSTextField(labelWithString: L("名前"))
    nameLabel.font = .systemFont(ofSize: 11, weight: .medium)
    nameLabel.textColor = .secondaryLabelColor
    let nameField = NSTextField(string: initialName)
    nameField.placeholderString = L("タグ名を入力")
    nameField.translatesAutoresizingMaskIntoConstraints = false
    nameField.widthAnchor.constraint(equalToConstant: 280).isActive = true

    let colorLabel = NSTextField(labelWithString: L("色"))
    colorLabel.font = .systemFont(ofSize: 11, weight: .medium)
    colorLabel.textColor = .secondaryLabelColor
    let colorPicker = TagColorSwatchPicker(initial: initialColor)
    colorPicker.translatesAutoresizingMaskIntoConstraints = false
    colorPicker.widthAnchor.constraint(equalToConstant: 280).isActive = true
    colorPicker.heightAnchor.constraint(equalToConstant: 26).isActive = true

    let parentLabel = NSTextField(labelWithString: L("親タグ"))
    parentLabel.font = .systemFont(ofSize: 11, weight: .medium)
    parentLabel.textColor = .secondaryLabelColor
    let parentPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    parentPopup.translatesAutoresizingMaskIntoConstraints = false
    parentPopup.widthAnchor.constraint(equalToConstant: 280).isActive = true

    let excluded: Set<UUID> = editingID.map { store.catalog.subtreeIDs(of: $0) } ?? []
    var parentChoices: [UUID?] = [nil]
    parentPopup.menu?.addItem(NSMenuItem(title: L("なし（トップレベル）"), action: nil, keyEquivalent: ""))
    for row in store.flattenedRows(respectingExpansion: false) where !excluded.contains(row.tag.id) {
      let indent = String(repeating: "   ", count: row.depth)
      let item = NSMenuItem(title: indent + row.tag.name, action: nil, keyEquivalent: "")
      item.image = row.tag.color.dotImage(diameter: 8)
      parentPopup.menu?.addItem(item)
      parentChoices.append(row.tag.id)
    }
    if let initialParentID, let idx = parentChoices.firstIndex(of: initialParentID) {
      parentPopup.selectItem(at: idx)
    } else {
      parentPopup.selectItem(at: 0)
    }

    let container = NSStackView(views: [nameLabel, nameField, colorLabel, colorPicker, parentLabel, parentPopup])
    container.orientation = .vertical
    container.alignment = .leading
    container.spacing = 6
    container.setCustomSpacing(10, after: nameField)
    container.setCustomSpacing(10, after: colorPicker)
    container.frame = NSRect(origin: .zero, size: NSSize(width: 284, height: container.fittingSize.height))
    alert.accessoryView = container
    alert.window.initialFirstResponder = nameField

    guard alert.runModal() == .alertFirstButtonReturn else { return nil }
    let selectedParent = parentChoices.indices.contains(parentPopup.indexOfSelectedItem)
      ? parentChoices[parentPopup.indexOfSelectedItem] : nil
    return Result(name: nameField.stringValue, color: colorPicker.selectedColor, parentID: selectedParent)
  }
}

enum TagShortcut {
  static let pickerKeyEquivalent = "t"
  static let pickerModifierMask: NSEvent.ModifierFlags = [.command, .option]
  static let pickerDisplayString = "⌥⌘T"
  static let quickToggleModifierMask: NSEvent.ModifierFlags = [.command, .control]
  static let quickToggleLimit = 9

  static func quickToggleKeyEquivalent(for index: Int) -> String? {
    guard (0..<quickToggleLimit).contains(index) else { return nil }
    return String(index + 1)
  }

  static func quickToggleDisplayString(for index: Int) -> String? {
    guard let key = quickToggleKeyEquivalent(for: index) else { return nil }
    return "⌃⌘\(key)"
  }
}

@MainActor final class TagAssignmentMenuDelegate: NSObject, NSMenuDelegate {
  weak var owner: BrowserWindowController?
  weak var pane: PaneController?
  let assignsQuickShortcuts: Bool

  init(
    owner: BrowserWindowController? = nil,
    pane: PaneController? = nil,
    assignsQuickShortcuts: Bool = false
  ) {
    self.owner = owner
    self.pane = pane
    self.assignsQuickShortcuts = assignsQuickShortcuts
  }

  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()
    let targetOwner = pane?.owner ?? owner
    let targetPane = pane ?? targetOwner?.activePane
    guard let targetOwner, let targetPane else { return }
    let paths = (pane != nil || targetOwner.window?.isKeyWindow == true)
      ? targetPane.selection.map(\.url.path) : []
    guard !paths.isEmpty else {
      let empty = NSMenuItem(title: L("項目を選択"), action: nil, keyEquivalent: "")
      empty.isEnabled = false
      menu.addItem(empty)
      return
    }

    let store = TagStore.shared
    let rows = store.flattenedRows(respectingExpansion: false)
    for (index, row) in rows.enumerated() {
      let indent = String(repeating: "   ", count: row.depth)
      let key = assignsQuickShortcuts ? (TagShortcut.quickToggleKeyEquivalent(for: index) ?? "") : ""
      let item = NSMenuItem(
        title: indent + row.tag.name,
        action: #selector(BrowserWindowController.toggleTagOnSelection(_:)),
        keyEquivalent: key)
      if !key.isEmpty { item.keyEquivalentModifierMask = TagShortcut.quickToggleModifierMask }
      item.target = targetOwner
      item.representedObject = row.tag.id.uuidString
      item.image = row.tag.color.dotImage(diameter: 9)
      switch store.selectionState(for: row.tag.id, paths: paths) {
      case .all: item.state = .on
      case .mixed: item.state = .mixed
      case .none: item.state = .off
      }
      menu.addItem(item)
    }

    if !rows.isEmpty { menu.addItem(.separator()) }

    let createAndAssign = NSMenuItem(
      title: L("新しいタグを作成して付与…"),
      action: #selector(BrowserWindowController.createTagAndAssignToSelection(_:)),
      keyEquivalent: "")
    createAndAssign.target = targetOwner
    menu.addItem(createAndAssign)

    let hasAnyTag = paths.contains { !store.tags(forPath: $0).isEmpty }
    if hasAnyTag {
      let clearAll = NSMenuItem(
        title: L("すべてのタグを外す"),
        action: #selector(BrowserWindowController.removeAllTagsFromSelection(_:)),
        keyEquivalent: "")
      clearAll.target = targetOwner
      menu.addItem(clearAll)
    }
  }
}

enum TagPickerEntry: Equatable {
  case tag(FlattenedTagRow, state: TagSelectionState, quickSlot: Int?)
  case createInline(name: String, color: TagColor)
  case createWithDialog
  case removeAll
}

@MainActor private final class TagPickerPanel: NSPanel {
  var onPerformQuickShortcut: ((Int) -> Bool)?
  var onDismissShortcut: (() -> Bool)?
  var onConfirmAndClose: (() -> Bool)?

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard event.type == .keyDown else { return super.performKeyEquivalent(with: event) }
    let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
    let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
    if mods == TagShortcut.pickerModifierMask, chars == TagShortcut.pickerKeyEquivalent,
       onDismissShortcut?() == true
    {
      return true
    }
    if mods == TagShortcut.quickToggleModifierMask,
       let digit = Int(chars), (1...TagShortcut.quickToggleLimit).contains(digit),
       onPerformQuickShortcut?(digit - 1) == true
    {
      return true
    }
    if mods == .command, event.keyCode == 36 || event.keyCode == 76,
       onConfirmAndClose?() == true
    {
      return true
    }
    return super.performKeyEquivalent(with: event)
  }
}

@MainActor final class TagPickerTable: NSTableView {
  var activate: ((Bool) -> Void)?
  var dismiss: (() -> Void)?

  override func keyDown(with event: NSEvent) {
    let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
    if event.keyCode == 36 || event.keyCode == 76 {
      activate?(mods == .command)
    } else if event.keyCode == 49 && mods.isEmpty {
      activate?(false)
    } else if event.keyCode == 53 {
      dismiss?()
    } else {
      super.keyDown(with: event)
    }
  }
}

/// Floating keyboard-first tag assignment palette for the currently selected files/folders.
@MainActor final class TagPickerController: NSWindowController, NSSearchFieldDelegate,
  NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate
{
  let store: TagStore
  let targetPaths: [String]
  let targetSummary: String
  let search = NSSearchField()
  let table = TagPickerTable()
  private let targetLabel = NSTextField(labelWithString: "")
  private let targetDots = TagDotsView()
  private let empty = NSTextField(labelWithString: L("タグがありません"))
  private let hint = NSTextField(labelWithString: L("↑↓ 選択    ↩ 切替    ⌘↩ 完了    esc 閉じる"))
  private let count = NSTextField(labelWithString: "")
  private(set) var entries: [TagPickerEntry] = []
  var onStatus: ((String) -> Void)?
  var onRequestCreateDialog: (([String]) -> Void)?
  var onClose: (() -> Void)?

  init(targetPaths: [String], targetSummary: String, store: TagStore = .shared) {
    self.store = store
    self.targetPaths = targetPaths
    self.targetSummary = targetSummary

    let panel = TagPickerPanel(
      contentRect: NSRect(x: 0, y: 0, width: 480, height: 430),
      styleMask: [.titled, .closable],
      backing: .buffered,
      defer: false)
    panel.title = L("タグを付ける")
    panel.isReleasedWhenClosed = false
    panel.isFloatingPanel = true
    panel.level = .floating
    super.init(window: panel)
    panel.delegate = self
    panel.onDismissShortcut = { [weak self] in
      self?.dismissAndRestoreParent()
      return true
    }
    panel.onPerformQuickShortcut = { [weak self] slot in
      self?.toggleQuickSlot(slot) ?? false
    }
    panel.onConfirmAndClose = { [weak self] in
      self?.activateSelected(closeAfter: true)
      return true
    }

    let content = NSView()
    panel.contentView = content

    let headerIcon = NSImageView(
      image: NSImage(systemSymbolName: "tag.fill", accessibilityDescription: nil) ?? NSImage())
    headerIcon.contentTintColor = .secondaryLabelColor
    targetLabel.stringValue = targetSummary
    targetLabel.font = .systemFont(ofSize: 12, weight: .medium)
    targetLabel.textColor = .secondaryLabelColor
    targetLabel.lineBreakMode = .byTruncatingMiddle

    let headerRow = NSStackView(views: [headerIcon, targetLabel, targetDots])
    headerRow.orientation = .horizontal
    headerRow.alignment = .centerY
    headerRow.spacing = 6

    search.placeholderString = L("タグを検索または新規作成")
    search.controlSize = .large
    search.font = .systemFont(ofSize: 14)
    search.sendsSearchStringImmediately = true
    search.delegate = self
    search.setAccessibilityLabel(L("タグの検索"))

    let scroll = NSScrollView()
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.borderType = .noBorder

    table.headerView = nil
    table.style = .inset
    table.rowHeight = 38
    table.intercellSpacing = NSSize(width: 0, height: 2)
    table.addTableColumn(NSTableColumn(identifier: .init("tag")))
    table.dataSource = self
    table.delegate = self
    table.target = self
    table.action = #selector(tableClicked)
    table.setAccessibilityLabel(L("タグ一覧"))
    table.activate = { [weak self] closeAfter in self?.activateSelected(closeAfter: closeAfter) }
    table.dismiss = { [weak self] in self?.dismissAndRestoreParent() }
    scroll.documentView = table

    for text in [hint, count, empty] {
      text.font = .systemFont(ofSize: 11)
      text.textColor = .secondaryLabelColor
    }
    hint.lineBreakMode = .byTruncatingTail
    count.alignment = .right

    for child in [headerRow, search, scroll, hint, count, empty] {
      child.translatesAutoresizingMaskIntoConstraints = false
      content.addSubview(child)
    }
    NSLayoutConstraint.activate([
      headerIcon.widthAnchor.constraint(equalToConstant: 13),
      headerIcon.heightAnchor.constraint(equalToConstant: 13),
      headerRow.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
      headerRow.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
      headerRow.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -16),

      search.topAnchor.constraint(equalTo: headerRow.bottomAnchor, constant: 8),
      search.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
      search.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
      search.heightAnchor.constraint(equalToConstant: 32),

      scroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 10),
      scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 8),
      scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -8),
      scroll.bottomAnchor.constraint(equalTo: hint.topAnchor, constant: -10),

      hint.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
      hint.trailingAnchor.constraint(lessThanOrEqualTo: count.leadingAnchor, constant: -8),
      hint.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
      count.centerYAnchor.constraint(equalTo: hint.centerYAnchor),
      count.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
      empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
      empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
    ])

    refresh()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func present(relativeTo parent: NSWindow?) {
    if let parent, let window {
      let screen = parent.screen?.visibleFrame ?? parent.frame
      window.setFrameOrigin(NSPoint(
        x: max(screen.minX + 12, min(parent.frame.midX - window.frame.width / 2, screen.maxX - window.frame.width - 12)),
        y: max(screen.minY + 12, min(parent.frame.maxY - window.frame.height - 90, screen.maxY - window.frame.height - 12))))
      parent.addChildWindow(window, ordered: .above)
    } else {
      window?.center()
    }
    showWindow(nil)
    window?.makeKeyAndOrderFront(nil)
    window?.makeFirstResponder(search)
  }

  func dismissAndRestoreParent() {
    let parentWindow = window?.parent
    close()
    parentWindow?.makeKey()
  }

  func windowDidResignKey(_ notification: Notification) { close() }

  func windowWillClose(_ notification: Notification) {
    if let window, let parent = window.parent { parent.removeChildWindow(window) }
    onClose?()
  }

  override func cancelOperation(_ sender: Any?) { dismissAndRestoreParent() }

  func controlTextDidChange(_ obj: Notification) {
    refresh(preservingTagID: nil)
  }

  func updateQuery(_ query: String) {
    search.stringValue = query
    refresh(preservingTagID: nil)
  }

  func nextDefaultCreateColor() -> TagColor {
    let cases = TagColor.allCases
    return cases[store.catalog.tags.count % cases.count]
  }

  func refresh(preservingTagID: UUID? = nil) {
    let previousSelectedTagID: UUID? = preservingTagID ?? {
      guard entries.indices.contains(table.selectedRow),
            case .tag(let row, _, _) = entries[table.selectedRow]
      else { return nil }
      return row.tag.id
    }()

    let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    let tokens = query.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    let allRows = store.flattenedRows(respectingExpansion: false)
    let quickSlots = store.quickShortcutIndexMap()

    let matchedRows: [FlattenedTagRow]
    if tokens.isEmpty {
      matchedRows = allRows
    } else {
      matchedRows = allRows.enumerated().compactMap { index, row -> (Int, Int, FlattenedTagRow)? in
        let fullPath = store.fullPathName(of: row.tag.id)
        let keywords = "\(row.tag.color.title) \(row.tag.color.rawValue) \(fullPath)"
        guard let score = PaletteMatcher.score(
          title: row.tag.name, detail: fullPath, keywords: keywords, query: query, tokens: tokens)
        else { return nil }
        return (score, index, row)
      }.sorted { a, b in a.0 != b.0 ? a.0 > b.0 : a.1 < b.1 }.map(\.2)
    }

    var built: [TagPickerEntry] = matchedRows.map { row in
      .tag(
        row,
        state: store.selectionState(for: row.tag.id, paths: targetPaths),
        quickSlot: quickSlots[row.tag.id])
    }

    let canCreateInline: Bool = {
      guard !query.isEmpty, let validName = try? TagCatalog.validateName(query) else { return false }
      let topLevelExists = store.catalog.children(of: nil).contains {
        $0.name.localizedCaseInsensitiveCompare(validName) == .orderedSame
      }
      return !topLevelExists
    }()

    if canCreateInline, let validName = try? TagCatalog.validateName(query) {
      let createEntry = TagPickerEntry.createInline(name: validName, color: nextDefaultCreateColor())
      if built.isEmpty {
        built.insert(createEntry, at: 0)
      } else {
        built.append(createEntry)
      }
    }

    if tokens.isEmpty {
      built.append(.createWithDialog)
      if targetPaths.contains(where: { !store.tags(forPath: $0).isEmpty }) {
        built.append(.removeAll)
      }
    }

    entries = built
    updateTargetDots()
    table.reloadData()

    let selectedRow: Int? = {
      if let id = previousSelectedTagID,
         let idx = entries.firstIndex(where: {
           if case .tag(let row, _, _) = $0 { return row.tag.id == id }
           return false
         })
      {
        return idx
      }
      return entries.isEmpty ? nil : 0
    }()
    if let selectedRow {
      table.selectRowIndexes(IndexSet(integer: selectedRow), byExtendingSelection: false)
      table.scrollRowToVisible(selectedRow)
    } else {
      table.selectRowIndexes([], byExtendingSelection: false)
    }

    empty.isHidden = !entries.isEmpty
    count.stringValue = L("%@件", String(entries.count))
  }

  private func updateTargetDots() {
    var seen: Set<UUID> = []
    var colors: [TagColor] = []
    for path in targetPaths {
      for tag in store.tags(forPath: path) where seen.insert(tag.id).inserted {
        colors.append(tag.color)
      }
    }
    targetDots.colors = colors
  }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    guard !textView.hasMarkedText() else { return false }
    if selector == #selector(NSResponder.cancelOperation(_:)) {
      dismissAndRestoreParent()
      return true
    }
    if selector == #selector(NSResponder.insertNewline(_:)) {
      let closeAfter = NSApp.currentEvent?.modifierFlags.contains(.command) == true
      activateSelected(closeAfter: closeAfter)
      return true
    }
    if selector == #selector(NSResponder.moveDown(_:)) || selector == #selector(NSResponder.moveUp(_:)) {
      guard !entries.isEmpty else { return true }
      let step = selector == #selector(NSResponder.moveDown(_:)) ? 1 : -1
      let row = min(max(0, table.selectedRow + step), entries.count - 1)
      table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
      table.scrollRowToVisible(row)
      return true
    }
    return false
  }

  @objc private func tableClicked() {
    let clicked = table.clickedRow
    guard entries.indices.contains(clicked) else { return }
    table.selectRowIndexes(IndexSet(integer: clicked), byExtendingSelection: false)
    activateRow(clicked, closeAfter: false)
    window?.makeFirstResponder(search)
  }

  @discardableResult
  func toggleQuickSlot(_ slot: Int) -> Bool {
    let quickRows = store.quickShortcutRows()
    guard quickRows.indices.contains(slot), !targetPaths.isEmpty else { return false }
    let tag = quickRows[slot].tag
    let assigned = store.toggle(tagID: tag.id, for: targetPaths)
    let message = assigned ? L("タグ「%@」を付与しました", tag.name) : L("タグ「%@」を外しました", tag.name)
    showFeedback(message)
    refresh(preservingTagID: tag.id)
    return true
  }

  func activateSelected(closeAfter: Bool = false) {
    guard entries.indices.contains(table.selectedRow) else {
      NSSound.beep()
      return
    }
    activateRow(table.selectedRow, closeAfter: closeAfter)
  }

  func activateRow(_ row: Int, closeAfter: Bool = false) {
    guard entries.indices.contains(row), !targetPaths.isEmpty else { return }
    switch entries[row] {
    case .tag(let tagRow, _, _):
      let assigned = store.toggle(tagID: tagRow.tag.id, for: targetPaths)
      let message = assigned
        ? L("タグ「%@」を付与しました", tagRow.tag.name)
        : L("タグ「%@」を外しました", tagRow.tag.name)
      showFeedback(message)
      if closeAfter {
        dismissAndRestoreParent()
      } else {
        refresh(preservingTagID: tagRow.tag.id)
      }
    case .createInline(let name, let color):
      do {
        let created = try store.createTag(name: name, color: color, parentID: nil)
        _ = store.assign(tagID: created.id, to: targetPaths)
        showFeedback(L("タグ「%@」を作成して付与しました", created.name))
        if closeAfter {
          dismissAndRestoreParent()
        } else {
          refresh(preservingTagID: created.id)
        }
      } catch {
        showFeedback(errorText(error))
        NSSound.beep()
      }
    case .createWithDialog:
      let paths = targetPaths
      let callback = onRequestCreateDialog
      let parentWindow = window?.parent
      close()
      parentWindow?.makeKey()
      DispatchQueue.main.async { callback?(paths) }
    case .removeAll:
      let cleared = store.removeAllTags(from: targetPaths)
      if cleared > 0 { showFeedback(L("タグをすべて外しました")) }
      if closeAfter {
        dismissAndRestoreParent()
      } else {
        refresh(preservingTagID: nil)
      }
    }
  }

  private func showFeedback(_ message: String) {
    hint.stringValue = message
    onStatus?(message)
  }

  func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    guard entries.indices.contains(row) else { return nil }
    let entry = entries[row]
    let cell = NSTableCellView()

    let leadingIcon = NSImageView()
    leadingIcon.translatesAutoresizingMaskIntoConstraints = false
    let title = NSTextField(labelWithString: "")
    title.font = .systemFont(ofSize: 13, weight: .medium)
    title.lineBreakMode = .byTruncatingTail
    let subtitle = NSTextField(labelWithString: "")
    subtitle.font = .systemFont(ofSize: 10.5)
    subtitle.textColor = .secondaryLabelColor
    subtitle.lineBreakMode = .byTruncatingMiddle

    let dotView = NSImageView()
    dotView.translatesAutoresizingMaskIntoConstraints = false
    dotView.isHidden = true

    let shortcutLabel = NSTextField(labelWithString: "")
    shortcutLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
    shortcutLabel.textColor = .tertiaryLabelColor
    shortcutLabel.alignment = .right
    shortcutLabel.setContentHuggingPriority(.required, for: .horizontal)
    shortcutLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
    shortcutLabel.isHidden = true

    switch entry {
    case .tag(let tagRow, let state, let quickSlot):
      let symbol: String
      switch state {
      case .all:
        symbol = "checkmark.circle.fill"
        leadingIcon.contentTintColor = .controlAccentColor
      case .mixed:
        symbol = "minus.circle.fill"
        leadingIcon.contentTintColor = .secondaryLabelColor
      case .none:
        symbol = "circle"
        leadingIcon.contentTintColor = .tertiaryLabelColor
      }
      leadingIcon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      dotView.image = tagRow.tag.color.dotImage(diameter: 10)
      dotView.isHidden = false
      let indent = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        ? String(repeating: "   ", count: tagRow.depth) : ""
      title.stringValue = indent + tagRow.tag.name
      if tagRow.depth > 0 {
        subtitle.stringValue = store.fullPathName(of: tagRow.tag.id)
      }
      if let quickSlot, let display = TagShortcut.quickToggleDisplayString(for: quickSlot) {
        shortcutLabel.stringValue = display
        shortcutLabel.isHidden = false
      }
      cell.setAccessibilityLabel(store.fullPathName(of: tagRow.tag.id))
    case .createInline(let name, let color):
      leadingIcon.image = NSImage(systemSymbolName: "plus.circle.fill", accessibilityDescription: nil)
      leadingIcon.contentTintColor = color.nsColor
      title.stringValue = L("「%@」を作成して付与", name)
      subtitle.stringValue = L("新しいタグを作成して選択項目に付与")
      cell.setAccessibilityLabel(title.stringValue)
    case .createWithDialog:
      leadingIcon.image = NSImage(systemSymbolName: "plus.circle", accessibilityDescription: nil)
      leadingIcon.contentTintColor = .secondaryLabelColor
      title.stringValue = L("新しいタグを作成して付与…")
      subtitle.stringValue = L("色や親タグを指定して作成")
      cell.setAccessibilityLabel(title.stringValue)
    case .removeAll:
      leadingIcon.image = NSImage(systemSymbolName: "xmark.circle", accessibilityDescription: nil)
      leadingIcon.contentTintColor = .secondaryLabelColor
      title.stringValue = L("すべてのタグを外す")
      subtitle.stringValue = L("選択項目からすべてのタグを外す")
      cell.setAccessibilityLabel(title.stringValue)
    }

    let labels = NSStackView(views: subtitle.stringValue.isEmpty ? [title] : [title, subtitle])
    labels.orientation = .vertical
    labels.alignment = .leading
    labels.spacing = 1

    let rowStack = NSStackView(views: [leadingIcon, dotView, labels, shortcutLabel])
    rowStack.orientation = .horizontal
    rowStack.alignment = .centerY
    rowStack.spacing = 8
    rowStack.translatesAutoresizingMaskIntoConstraints = false
    cell.addSubview(rowStack)

    NSLayoutConstraint.activate([
      leadingIcon.widthAnchor.constraint(equalToConstant: 16),
      leadingIcon.heightAnchor.constraint(equalToConstant: 16),
      dotView.widthAnchor.constraint(equalToConstant: 12),
      dotView.heightAnchor.constraint(equalToConstant: 12),
      rowStack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 10),
      rowStack.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -10),
      rowStack.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
    ])
    cell.textField = title
    cell.imageView = leadingIcon
    return cell
  }
}

@MainActor enum TagFilterUI {
  static func symbolImage(_ name: String) -> NSImage? {
    let config = NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)
    return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config)
  }

  static func compactTitle(for filter: TagFilter, store: TagStore = .shared) -> String {
    switch filter {
    case .all:
      return L("すべてのタグ")
    case .untagged:
      return L("タグなし項目")
    case .tag(let id):
      return store.tag(id: id)?.name ?? L("すべてのタグ")
    }
  }

  static func icon(for filter: TagFilter, store: TagStore = .shared) -> NSImage? {
    switch filter {
    case .all:
      return symbolImage("tag")
    case .untagged:
      return symbolImage("tag.slash")
    case .tag(let id):
      return store.tag(id: id)?.color.dotImage(diameter: 8) ?? symbolImage("tag")
    }
  }
}

@MainActor final class TagFilterMenuDelegate: NSObject, NSMenuDelegate {
  weak var owner: BrowserWindowController?
  weak var pane: PaneController?
  weak var popUpButton: NSPopUpButton?

  init(owner: BrowserWindowController? = nil, pane: PaneController? = nil, popUpButton: NSPopUpButton? = nil) {
    self.owner = owner
    self.pane = pane
    self.popUpButton = popUpButton
  }

  private func addSectionHeader(_ title: String, to menu: NSMenu) {
    if #available(macOS 14.0, *) {
      menu.addItem(.sectionHeader(title: title))
    } else {
      let header = NSMenuItem(title: title, action: nil, keyEquivalent: "")
      header.isEnabled = false
      menu.addItem(header)
    }
  }

  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()
    let targetPane = pane ?? owner?.activePane
    guard let targetPane else { return }
    let isPopUp = popUpButton != nil
    let activeFilter = targetPane.tagFilter
    let store = TagStore.shared
    let summary = targetPane.folderTagSummary()
    let allRows = store.flattenedRows(respectingExpansion: false)

    func makeFilterItem(title: String, filter: TagFilter, image: NSImage?, toolTip: String? = nil) -> NSMenuItem {
      let action: Selector? = isPopUp
        ? #selector(PaneController.selectTagFilterFromMenuItem(_:))
        : (pane != nil
          ? #selector(PaneController.selectTagFilterFromMenuItem(_:))
          : #selector(BrowserWindowController.setTagFilterFromMenu(_:)))
      let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
      item.target = (isPopUp || pane != nil) ? targetPane : owner
      item.representedObject = filter.storageValue
      item.image = image
      item.toolTip = toolTip
      item.state = activeFilter == filter ? .on : .off
      item.isEnabled = true
      return item
    }

    var selectedMenuItem: NSMenuItem?

    let allItem = makeFilterItem(
      title: L("すべてのタグ"),
      filter: .all,
      image: TagFilterUI.icon(for: .all, store: store))
    menu.addItem(allItem)
    if activeFilter == .all { selectedMenuItem = allItem }

    let untaggedTitle = summary.untaggedCount > 0
      ? "\(L("タグなし項目")) (\(summary.untaggedCount.formatted()))"
      : L("タグなし項目")
    let untaggedItem = makeFilterItem(
      title: untaggedTitle,
      filter: .untagged,
      image: TagFilterUI.icon(for: .untagged, store: store))
    menu.addItem(untaggedItem)
    if activeFilter == .untagged { selectedMenuItem = untaggedItem }

    menu.addItem(.separator())

    if allRows.isEmpty {
      let empty = NSMenuItem(title: L("登録済みタグがありません"), action: nil, keyEquivalent: "")
      empty.isEnabled = false
      menu.addItem(empty)
    } else {
      let inFolderRows = allRows.filter { (summary.countsByTagID[$0.tag.id] ?? 0) > 0 }
      let inFolderIDs = Set(inFolderRows.map(\.tag.id))
      let otherRows = allRows.filter { !inFolderIDs.contains($0.tag.id) }

      if !inFolderRows.isEmpty {
        addSectionHeader(L("このフォルダ内のタグ"), to: menu)
        for row in inFolderRows {
          let count = summary.countsByTagID[row.tag.id] ?? 0
          let fullPath = store.fullPathName(of: row.tag.id)
          let parentInSection = row.tag.parentID.map { inFolderIDs.contains($0) } ?? false
          let baseLabel = parentInSection
            ? String(repeating: "   ", count: row.depth) + row.tag.name
            : (row.depth > 0 ? fullPath : row.tag.name)
          let filter = TagFilter.tag(row.tag.id)
          let item = makeFilterItem(
            title: "\(baseLabel) (\(count.formatted()))",
            filter: filter,
            image: row.tag.color.dotImage(diameter: 8),
            toolTip: fullPath)
          menu.addItem(item)
          if activeFilter == filter { selectedMenuItem = item }
        }
      }

      if !otherRows.isEmpty {
        if !inFolderRows.isEmpty { menu.addItem(.separator()) }
        addSectionHeader(inFolderRows.isEmpty ? L("登録済みタグ") : L("その他のタグ"), to: menu)
        let otherIDs = Set(otherRows.map(\.tag.id))
        for row in otherRows {
          let fullPath = store.fullPathName(of: row.tag.id)
          let parentInSection = row.tag.parentID.map { otherIDs.contains($0) } ?? false
          let baseLabel = parentInSection
            ? String(repeating: "   ", count: row.depth) + row.tag.name
            : (row.depth > 0 ? fullPath : row.tag.name)
          let filter = TagFilter.tag(row.tag.id)
          let item = makeFilterItem(
            title: baseLabel,
            filter: filter,
            image: row.tag.color.dotImage(diameter: 8),
            toolTip: fullPath)
          menu.addItem(item)
          if activeFilter == filter { selectedMenuItem = item }
        }
      }
    }

    if let popUpButton {
      popUpButton.select(selectedMenuItem ?? allItem)
    }
  }

  func menuDidClose(_ menu: NSMenu) {
    guard popUpButton != nil else { return }
    DispatchQueue.main.async { [weak pane] in
      pane?.syncTagFilterControl()
    }
  }
}
