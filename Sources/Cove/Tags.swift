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

@MainActor final class TagAssignmentMenuDelegate: NSObject, NSMenuDelegate {
  weak var owner: BrowserWindowController?
  weak var pane: PaneController?

  init(owner: BrowserWindowController? = nil, pane: PaneController? = nil) {
    self.owner = owner
    self.pane = pane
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
    for row in rows {
      let indent = String(repeating: "   ", count: row.depth)
      let item = NSMenuItem(
        title: indent + row.tag.name,
        action: #selector(BrowserWindowController.toggleTagOnSelection(_:)),
        keyEquivalent: "")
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
