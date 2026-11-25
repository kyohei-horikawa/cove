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
  var copyFiles: (() -> Void)?
  var pasteFiles: (() -> Void)?
  var trashFiles: (() -> Void)?
  var parent: (() -> Void)?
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
    let command = event.modifierFlags.contains(.command)
    if event.keyCode == 49 && !command {
      preview?()
      return
    }
    if event.keyCode == 36 && !command {
      renameItem?()
      return
    }
    if event.keyCode == 51 && command {
      trashFiles?()
      return
    }
    if event.keyCode == 126 && command {
      parent?()
      return
    }
    if event.keyCode == 125 && command {
      openItem?()
      return
    }
    super.keyDown(with: event)
  }
  @objc func copy(_ sender: Any?) { copyFiles?() }
  @objc func paste(_ sender: Any?) { pasteFiles?() }
}
