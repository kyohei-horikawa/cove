import AppKit
import CoveCore

@MainActor final class FileGrid: NSCollectionView, NSUserInterfaceValidations {
  var backgroundMenu: NSMenu?
  var activate: (() -> Void)?
  var preview: (() -> Void)?
  var renameItem: (() -> Void)?
  var openItem: (() -> Void)?
  var copyFiles: (() -> Void)?
  var pasteFiles: (() -> Void)?
  var undoFiles: (() -> Void)?
  var canCopy: (() -> Bool)?
  var canPaste: (() -> Bool)?
  var canUndoFiles: (() -> Bool)?
  var canAcceptDrop: (([URL]) -> Bool)?
  var resolveDropTarget: ((IndexPath?, [URL]) -> (accepts: Bool, destination: URL?, highlight: IndexPath?))?
  var typeSelect: ((String) -> Void)?
  var trashFiles: (() -> Void)?
  var parent: (() -> Void)?
  var breadcrumbLeft: (() -> Void)?
  var breadcrumbRight: (() -> Void)?
  var cancelSearch: (() -> Bool)?
  var receiveFiles: (([URL]) -> Void)?
  var receiveFilesAt: (([URL], URL?) -> Void)?
  var selectionChanged: (() -> Void)?
  private var typeBuffer = ""
  private var lastTypeTime: TimeInterval = 0
  private var dropHighlightPath: IndexPath?
  private(set) var selectionAnchorIndex: Int?

  func applyProgrammaticSelection(_ indices: [Int]) {
    let count = numberOfItems(inSection: 0)
    let valid = indices.filter { $0 >= 0 && $0 < count }.sorted()
    let paths = Set(valid.map { IndexPath(item: $0, section: 0) })
    deselectAll(nil)
    if !paths.isEmpty {
      selectItems(at: paths, scrollPosition: [])
      selectionAnchorIndex = valid.first
    } else {
      selectionAnchorIndex = nil
    }
  }

  func syncSelectionAnchor() {
    let sorted = selectionIndexPaths.map(\.item).sorted()
    if let current = selectionAnchorIndex, sorted.contains(current) {
      return
    }
    selectionAnchorIndex = sorted.first
  }

  override var acceptsFirstResponder: Bool { true }
  override func becomeFirstResponder() -> Bool {
    activate?()
    return super.becomeFirstResponder()
  }
  override func mouseDown(with event: NSEvent) {
    activate?()
    super.mouseDown(with: event)
    let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
    if event.clickCount == 2, mods.isEmpty,
       indexPathForItem(at: convert(event.locationInWindow, from: nil)) != nil {
      openItem?()
    }
  }
  override func menu(for event: NSEvent) -> NSMenu? {
    activate?()
    window?.makeFirstResponder(self)
    guard let path = indexPathForItem(at: convert(event.locationInWindow, from: nil)) else {
      applyProgrammaticSelection([])
      selectionChanged?()
      return backgroundMenu
    }
    if !selectionIndexPaths.contains(path) {
      applyProgrammaticSelection([path.item])
      selectionChanged?()
    }
    return super.menu(for: event)
  }
  override func keyDown(with event: NSEvent) {
    let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
    if event.keyCode == 53 && mods.isEmpty, cancelSearch?() == true {
      return
    }
    if mods.isEmpty, selectionIndexPaths.isEmpty, [123, 124, 125, 126, 115, 119].contains(event.keyCode),
       numberOfItems(inSection: 0) > 0 {
      let index = event.keyCode == 119 ? numberOfItems(inSection: 0) - 1 : 0
      let path = IndexPath(item: index, section: 0)
      applyProgrammaticSelection([index])
      if let frame = collectionViewLayout?.layoutAttributesForItem(at: path)?.frame {
        if !visibleRect.contains(frame) {
          _ = scrollToVisible(frame.insetBy(dx: -8, dy: -8))
        }
      } else {
        scrollToItems(at: [path], scrollPosition: .nearestHorizontalEdge)
      }
      selectionChanged?()
      return
    }
    switch (event.keyCode, mods) {
    case (49, []): preview?()
    case (36, []), (76, []): renameItem?()
    case (51, .command): trashFiles?()
    case (126, .command): parent?()
    case (125, .command): openItem?()
    case (123, .option): breadcrumbLeft?()
    case (124, .option): breadcrumbRight?()
    default:
      if mods.subtracting(.shift).isEmpty, let chars = event.characters, !chars.isEmpty,
         chars != " ", !chars.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || ($0.value >= 0xF700 && $0.value <= 0xF8FF) }) {
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastTypeTime > 0.7 { typeBuffer = "" }
        lastTypeTime = now
        typeBuffer += chars
        typeSelect?(typeBuffer)
        return
      }
      super.keyDown(with: event)
    }
  }
  func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
    if item.action == #selector(copy(_:)) { return canCopy?() ?? false }
    if item.action == #selector(paste(_:)) { return canPaste?() ?? false }
    if item.action == #selector(undo(_:)) { return canUndoFiles?() ?? false }
    if item.action == #selector(NSResponder.selectAll(_:)) { return numberOfItems(inSection: 0) > 0 }
    return true
  }
  @objc func copy(_ sender: Any?) { copyFiles?() }
  @objc func paste(_ sender: Any?) { pasteFiles?() }
  @objc func undo(_ sender: Any?) { undoFiles?() }
  private func setDropHighlight(_ path: IndexPath?) {
    guard dropHighlightPath != path else { return }
    if let old = dropHighlightPath, let item = item(at: old) as? FileTile {
      item.setDropHighlighted(false)
    }
    dropHighlightPath = path
    if let path, let item = item(at: path) as? FileTile {
      item.setDropHighlighted(true)
    }
  }
  private func evaluateDrop(_ sender: any NSDraggingInfo) -> (accepts: Bool, destination: URL?, highlight: IndexPath?) {
    guard let urls = sender.draggingPasteboard.readObjects(
      forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
      !urls.isEmpty
    else { return (false, nil, nil) }
    if let resolveDropTarget {
      let point = convert(sender.draggingLocation, from: nil)
      let hit = indexPathForItem(at: point)
      return resolveDropTarget(hit, urls)
    }
    let ok = canAcceptDrop?(urls) ?? true
    return (ok, nil, nil)
  }
  override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
    let result = evaluateDrop(sender)
    setDropHighlight(result.accepts ? result.highlight : nil)
    return result.accepts ? .copy : []
  }
  override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
    let result = evaluateDrop(sender)
    setDropHighlight(result.accepts ? result.highlight : nil)
    return result.accepts ? .copy : []
  }
  override func draggingExited(_ sender: (any NSDraggingInfo)?) {
    setDropHighlight(nil)
  }
  override func draggingEnded(_ sender: any NSDraggingInfo) {
    setDropHighlight(nil)
  }
  override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    evaluateDrop(sender).accepts
  }
  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    let result = evaluateDrop(sender)
    setDropHighlight(nil)
    guard result.accepts,
      let urls = sender.draggingPasteboard.readObjects(
        forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty
    else { return false }
    activate?()
    if let receiveFilesAt {
      receiveFilesAt(urls, result.destination)
    } else {
      receiveFiles?(urls)
    }
    return true
  }
}

@MainActor private final class TileSurface: NSView {
  var selected = false { didSet { needsDisplay = true } }
  var dropHighlighted = false { didSet { needsDisplay = true } }
  private var hoverArea: NSTrackingArea?
  private var hovered = false { didSet { needsDisplay = true } }
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let hoverArea { removeTrackingArea(hoverArea) }
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
    addTrackingArea(area)
    hoverArea = area
    hovered = window.map {
      let point = convert($0.mouseLocationOutsideOfEventStream, from: nil)
      return visibleRect.contains(point) && $0.isKeyWindow
    } ?? false
  }
  override func mouseEntered(with event: NSEvent) { hovered = true }
  override func mouseExited(with event: NSEvent) { hovered = false }
  func clearHover() { hovered = false; dropHighlighted = false }
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil { hovered = false; dropHighlighted = false }
  }
  override func draw(_ dirtyRect: NSRect) {
    if hovered && !selected && !dropHighlighted { drawHoverSurface(in: bounds.insetBy(dx: 4, dy: 4)) }
    if dropHighlighted {
      let inset = bounds.insetBy(dx: 1.5, dy: 1.5)
      NSColor.controlAccentColor.withAlphaComponent(0.22).setFill()
      NSBezierPath(roundedRect: inset, xRadius: 9, yRadius: 9).fill()
      NSColor.controlAccentColor.setStroke()
      let border = NSBezierPath(roundedRect: inset, xRadius: 9, yRadius: 9)
      border.lineWidth = 2.0
      border.stroke()
    } else if selected {
      let inset = bounds.insetBy(dx: 1.5, dy: 1.5)
      NSColor.controlAccentColor.withAlphaComponent(0.16).setFill()
      NSBezierPath(roundedRect: inset, xRadius: 9, yRadius: 9).fill()
      NSColor.controlAccentColor.setStroke()
      let border = NSBezierPath(roundedRect: inset, xRadius: 9, yRadius: 9)
      border.lineWidth = 1.5
      border.stroke()
    }
  }
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }
}

@MainActor final class FileTile: NSCollectionViewItem {
  static let identifier = NSUserInterfaceItemIdentifier("FileTile")
  let thumbnail = ThumbnailImageView()
  private let name = NSTextField(labelWithString: "")
  private let detail = NSTextField(labelWithString: "")
  private let tagDots = TagDotsView()
  private var entry: FileEntry?
  private var nameFontSize: CGFloat = 12
  private var nameHeight: NSLayoutConstraint!
  private var detailHeight: NSLayoutConstraint!

  override func loadView() {
    view = TileSurface()
    thumbnail.imageScaling = .scaleProportionallyUpOrDown
    thumbnail.wantsLayer = true
    thumbnail.layer?.cornerRadius = 5
    thumbnail.layer?.masksToBounds = true
    thumbnail.translatesAutoresizingMaskIntoConstraints = false
    name.font = .systemFont(ofSize: 12)
    name.alignment = .center
    name.lineBreakMode = .byTruncatingMiddle
    name.maximumNumberOfLines = 1
    name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    detail.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    detail.textColor = .secondaryLabelColor
    detail.alignment = .center
    let detailRow = horizontal([tagDots, detail], spacing: 4)
    for item in [name, detailRow] { item.translatesAutoresizingMaskIntoConstraints = false }
    view.addSubview(thumbnail)
    view.addSubview(name)
    view.addSubview(detailRow)
    nameHeight = name.heightAnchor.constraint(equalToConstant: 18)
    detailHeight = detailRow.heightAnchor.constraint(equalToConstant: 14)
    NSLayoutConstraint.activate([
      thumbnail.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
      thumbnail.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
      thumbnail.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
      name.topAnchor.constraint(equalTo: thumbnail.bottomAnchor, constant: 6),
      name.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
      name.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
      nameHeight,
      detailRow.topAnchor.constraint(equalTo: name.bottomAnchor, constant: 2),
      detailRow.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      detailRow.widthAnchor.constraint(lessThanOrEqualTo: name.widthAnchor),
      detailHeight,
      detailRow.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -8),
    ])
    imageView = thumbnail
    textField = name
  }

  func configure(
    _ entry: FileEntry,
    density: Double,
    folderSize: FolderSizeResult? = nil,
    folderSizePending: Bool = false
  ) {
    _ = view
    nameFontSize = density < 30 ? 11 : density > 30 ? 14 : 12
    detail.font = .monospacedDigitSystemFont(ofSize: nameFontSize - 1, weight: .regular)
    nameHeight.constant = density < 30 ? 16 : density > 30 ? 20 : 18
    detailHeight.constant = density < 30 ? 13 : density > 30 ? 16 : 14
    self.entry = entry
    name.stringValue = entry.name
    applyDetailText(entry: entry, folderSize: folderSize, folderSizePending: folderSizePending)
    view.setAccessibilityLabel(entry.name)
    thumbnail.configure(entry, pixels: 512, automaticallyLoad: false)
    refreshTags()
    updateSelection()
  }
  func updateFolderSize(_ folderSize: FolderSizeResult?, pending: Bool) {
    guard let entry else { return }
    applyDetailText(entry: entry, folderSize: folderSize, folderSizePending: pending)
  }
  private func applyDetailText(
    entry: FileEntry,
    folderSize: FolderSizeResult?,
    folderSizePending: Bool
  ) {
    if entry.isSymbolicLink {
      detail.stringValue = L("リンク")
      detail.textColor = .secondaryLabelColor
    } else if entry.isDirectory {
      if let folderSize {
        let formatted = ByteCountFormatter.string(fromByteCount: folderSize.bytes, countStyle: .file)
        detail.stringValue = folderSize.isPartial ? "≥ " + formatted : formatted
        detail.textColor = .secondaryLabelColor
      } else if folderSizePending {
        detail.stringValue = "…"
        detail.textColor = .tertiaryLabelColor
      } else {
        detail.stringValue = L("フォルダ")
        detail.textColor = .secondaryLabelColor
      }
    } else {
      detail.stringValue = ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file)
      detail.textColor = .secondaryLabelColor
    }
  }
  func refreshTags() {
    guard let entry else { tagDots.colors = []; return }
    let itemTags = TagStore.shared.tags(forPath: entry.url.path)
    tagDots.colors = itemTags.map(\.color)
    view.toolTip = itemTags.isEmpty
      ? entry.url.path
      : entry.url.path + "\n" + itemTags.map { TagStore.shared.fullPathName(of: $0.id) }.joined(separator: ", ")
  }
  func setDropHighlighted(_ highlighted: Bool) {
    (view as? TileSurface)?.dropHighlighted = highlighted
  }
  override var isSelected: Bool { didSet { updateSelection() } }
  private func updateSelection() {
    (view as? TileSurface)?.selected = isSelected
    name.font = .systemFont(ofSize: nameFontSize, weight: isSelected ? .semibold : .regular)
  }
  override func prepareForReuse() {
    (view as? TileSurface)?.clearHover()
    thumbnail.suspend()
    entry = nil
    super.prepareForReuse()
  }
}

extension PaneController: NSCollectionViewDataSource, NSCollectionViewDelegate {
  func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { rows.count }
  func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt path: IndexPath) -> NSCollectionViewItem {
    let item = collectionView.makeItem(withIdentifier: FileTile.identifier, for: path) as! FileTile
    let entry = rows[path.item]
    item.configure(
      entry,
      density: density,
      folderSize: folderSize(for: entry),
      folderSizePending: isFolderSizePending(for: entry))
    return item
  }
  func collectionView(_ collectionView: NSCollectionView, willDisplay item: NSCollectionViewItem, forRepresentedObjectAt path: IndexPath) {
    (item as? FileTile)?.thumbnail.resume()
  }
  func collectionView(_ collectionView: NSCollectionView, didEndDisplaying item: NSCollectionViewItem, forRepresentedObjectAt path: IndexPath) {
    (item as? FileTile)?.thumbnail.suspend()
  }
  func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt paths: Set<IndexPath>) { gridSelectionChanged() }
  func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt paths: Set<IndexPath>) { gridSelectionChanged() }
  func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt path: IndexPath) -> (any NSPasteboardWriting)? {
    rows.indices.contains(path.item) ? rows[path.item].url as NSURL : nil
  }
}
