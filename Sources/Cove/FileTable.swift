import AppKit

@MainActor final class FileRowView: NSTableRowView {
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
  override func prepareForReuse() {
    super.prepareForReuse()
    hovered = false
  }
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil { hovered = false }
  }
  override func drawBackground(in dirtyRect: NSRect) {
    super.drawBackground(in: dirtyRect)
    if hovered && !isSelected { drawHoverSurface(in: bounds.insetBy(dx: 4, dy: 3)) }
  }
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }
}

@MainActor final class FileTable: NSTableView {
  var backgroundMenu: NSMenu?
  var activate: (() -> Void)?
  var preview: (() -> Void)?
  var renameItem: (() -> Void)?
  var openItem: (() -> Void)?
  var navigateDisclosure: ((Bool) -> Bool)?
  var copyFiles: (() -> Void)?
  var pasteFiles: (() -> Void)?
  var undoFiles: (() -> Void)?
  var canCopy: (() -> Bool)?
  var canPaste: (() -> Bool)?
  var canUndoFiles: (() -> Bool)?
  var trashFiles: (() -> Void)?
  var parent: (() -> Void)?
  var breadcrumbLeft: (() -> Void)?
  var breadcrumbRight: (() -> Void)?
  var cancelSearch: (() -> Bool)?
  override func becomeFirstResponder() -> Bool {
    activate?()
    return super.becomeFirstResponder()
  }
  override func mouseDown(with event: NSEvent) {
    activate?()
    super.mouseDown(with: event)
  }
  override func menu(for event: NSEvent) -> NSMenu? {
    activate?()
    window?.makeFirstResponder(self)
    let row = row(at: convert(event.locationInWindow, from: nil))
    if row < 0 {
      deselectAll(nil)
      return backgroundMenu
    }
    if row >= 0 && !selectedRowIndexes.contains(row) {
      selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
    }
    return super.menu(for: event)
  }
  override func keyDown(with event: NSEvent) {
    let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
    if event.keyCode == 53 && mods.isEmpty, cancelSearch?() == true {
      return
    }
    if event.keyCode == 49 && mods.isEmpty {
      preview?()
      return
    }
    if (event.keyCode == 36 || event.keyCode == 76) && mods.isEmpty {
      renameItem?()
      return
    }
    if event.keyCode == 51 && mods == .command {
      trashFiles?()
      return
    }
    if event.keyCode == 126 && mods == .command {
      parent?()
      return
    }
    if event.keyCode == 125 && mods == .command {
      openItem?()
      return
    }
    if event.keyCode == 123 && mods == .option {
      breadcrumbLeft?()
      return
    }
    if event.keyCode == 124 && mods == .option {
      breadcrumbRight?()
      return
    }
    if mods.isEmpty, event.keyCode == 123 || event.keyCode == 124,
       navigateDisclosure?(event.keyCode == 124) == true { return }
    super.keyDown(with: event)
  }
  override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
    if item.action == #selector(copy(_:)) { return canCopy?() ?? false }
    if item.action == #selector(paste(_:)) { return canPaste?() ?? false }
    if item.action == #selector(undo(_:)) { return canUndoFiles?() ?? false }
    return super.validateUserInterfaceItem(item)
  }
  @objc func copy(_ sender: Any?) { copyFiles?() }
  @objc func paste(_ sender: Any?) { pasteFiles?() }
  @objc func undo(_ sender: Any?) { undoFiles?() }
}
