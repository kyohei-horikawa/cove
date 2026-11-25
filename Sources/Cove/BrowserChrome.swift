import AppKit

@MainActor func drawHoverSurface(in rect: NSRect) {
  NSGraphicsContext.saveGraphicsState()
  let shadow = NSShadow()
  shadow.shadowColor = NSColor.black.withAlphaComponent(0.20)
  shadow.shadowBlurRadius = 3
  shadow.shadowOffset = NSSize(width: 0, height: -1)
  shadow.set()
  NSColor.controlBackgroundColor.setFill()
  NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5).fill()
  NSGraphicsContext.restoreGraphicsState()
}

/// Tracking leaves AppKit's press, disabled, and keyboard-focus behavior intact.
@MainActor class HoverButton: NSButton {
  private var hoverArea: NSTrackingArea?
  private var hovered = false { didSet { needsDisplay = true } }
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let hoverArea { removeTrackingArea(hoverArea) }
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
    addTrackingArea(area)
    hoverArea = area
    hovered = window.map { bounds.contains(convert($0.mouseLocationOutsideOfEventStream, from: nil)) } ?? false
  }
  override func mouseEntered(with event: NSEvent) { hovered = true }
  override func mouseExited(with event: NSEvent) { hovered = false }
  override func draw(_ dirtyRect: NSRect) {
    if hovered && isEnabled { drawHoverSurface(in: bounds.insetBy(dx: 3, dy: 3)) }
    super.draw(dirtyRect)
  }
}

/// Status feedback should not reserve a second bottom bar or intercept file clicks.
@MainActor final class StatusNoticeView: NSVisualEffectView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Keep symbol size independent of the toolbar's automatic image scaling.
@MainActor final class ToolbarIconButton: HoverButton {
  init(symbol: String, label: String, help: String, target: AnyObject, action: Selector,
       toggles: Bool) {
    super.init(frame: NSRect(x: 0, y: 0, width: 32, height: 28))
    title = ""
    image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
    image?.isTemplate = true
    symbolConfiguration = .init(pointSize: 16, weight: .regular, scale: .medium)
    imagePosition = .imageOnly
    imageScaling = .scaleNone
    bezelStyle = .inline
    isBordered = true
    showsBorderOnlyWhileMouseInside = true
    setButtonType(toggles ? .pushOnPushOff : .momentaryPushIn)
    contentTintColor = .secondaryLabelColor
    toolTip = help
    setAccessibilityLabel(label)
    self.target = target
    self.action = action
    translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      widthAnchor.constraint(equalToConstant: 32),
      heightAnchor.constraint(equalToConstant: 28),
    ])
  }
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
  override func draw(_ dirtyRect: NSRect) {
    if state == .on && isEnabled {
      NSColor.controlAccentColor.withAlphaComponent(0.10).setFill()
      NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 2), xRadius: 6, yRadius: 6).fill()
    }
    super.draw(dirtyRect)
  }
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }
}

/// Semantic colors are resolved when drawing, including after appearance changes.
@MainActor final class PaneHeaderView: NSView {
  var active = false { didSet { needsDisplay = true } }

  override func draw(_ dirtyRect: NSRect) {
    NSColor.windowBackgroundColor.setFill()
    bounds.fill()
    if active {
      NSColor.controlAccentColor.withAlphaComponent(0.035).setFill()
      bounds.fill()
    }
    NSColor.separatorColor.setFill()
    NSRect(x: 0, y: 0, width: bounds.width, height: 1 / (window?.backingScaleFactor ?? 2)).fill()
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }
}

@MainActor final class BrowserTabView: NSView {
  let selectButton: NSButton
  private let selected: Bool
  var paneActive = false { didSet { needsDisplay = true } }
  private var hoverArea: NSTrackingArea?
  private var hovered = false { didSet { needsDisplay = true } }

  init(name: String, path: String, index: Int, selected: Bool, canClose: Bool,
       target: PaneController) {
    self.selected = selected
    selectButton = NSButton(title: name, target: target, action: #selector(PaneController.selectTab(_:)))
    super.init(frame: .zero)
    selectButton.tag = index
    selectButton.isBordered = false
    selectButton.bezelStyle = .inline
    selectButton.alignment = .center
    selectButton.font = .systemFont(ofSize: 12, weight: selected ? .semibold : .regular)
    selectButton.contentTintColor = selected ? .labelColor : .secondaryLabelColor
    selectButton.lineBreakMode = .byTruncatingMiddle
    selectButton.toolTip = path
    selectButton.setAccessibilityLabel(name)
    selectButton.setAccessibilityValue(selected ? L("選択中") : L("未選択"))
    selectButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    selectButton.translatesAutoresizingMaskIntoConstraints = false
    addSubview(selectButton)
    var trailing: NSLayoutXAxisAnchor = trailingAnchor
    if canClose {
      let close = symbolButton("xmark", L("%@のタブを閉じる", name), target: target,
                               action: #selector(PaneController.closeTabButton(_:)))
      close.tag = index
      close.bezelStyle = .inline
      close.isBordered = true
      close.showsBorderOnlyWhileMouseInside = true
      close.symbolConfiguration = .init(pointSize: 9, weight: .medium)
      close.contentTintColor = .secondaryLabelColor
      close.translatesAutoresizingMaskIntoConstraints = false
      addSubview(close)
      NSLayoutConstraint.activate([
        close.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -3),
        close.centerYAnchor.constraint(equalTo: centerYAnchor),
        close.widthAnchor.constraint(equalToConstant: 20),
        close.heightAnchor.constraint(equalToConstant: 22),
      ])
      trailing = close.leadingAnchor
    }
    let titleWidth = (name as NSString).size(withAttributes: [.font: selectButton.font!]).width
    let tabWidth = min(180, max(32, ceil(titleWidth) + 16 + (canClose ? 23 : 0)))
    NSLayoutConstraint.activate([
      heightAnchor.constraint(equalToConstant: 26),
      widthAnchor.constraint(equalToConstant: tabWidth),
      selectButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
      selectButton.trailingAnchor.constraint(equalTo: trailing, constant: -8),
      selectButton.topAnchor.constraint(equalTo: topAnchor),
      selectButton.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let hoverArea { removeTrackingArea(hoverArea) }
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
    addTrackingArea(area)
    hoverArea = area
    hovered = window.map { bounds.contains(convert($0.mouseLocationOutsideOfEventStream, from: nil)) } ?? false
  }
  override func mouseEntered(with event: NSEvent) { hovered = true }
  override func mouseExited(with event: NSEvent) { hovered = false }

  override func draw(_ dirtyRect: NSRect) {
    if hovered { drawHoverSurface(in: bounds.insetBy(dx: 3, dy: 3)) }
    guard selected else { return }
    (paneActive ? NSColor.controlAccentColor.withAlphaComponent(0.10) : NSColor.controlBackgroundColor)
      .setFill()
    NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5).fill()
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }
}
