import AppKit

@MainActor func drawHoverSurface(in rect: NSRect) {
  let path = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
  NSGraphicsContext.saveGraphicsState()
  let shadow = NSShadow()
  shadow.shadowColor = NSColor.black.withAlphaComponent(0.14)
  shadow.shadowBlurRadius = 2.5
  shadow.shadowOffset = NSSize(width: 0, height: -1)
  shadow.set()
  NSColor.controlBackgroundColor.setFill()
  path.fill()
  NSGraphicsContext.restoreGraphicsState()
  NSColor.labelColor.withAlphaComponent(0.045).setFill()
  path.fill()
  NSColor.separatorColor.withAlphaComponent(0.45).setStroke()
  path.lineWidth = 0.5
  path.stroke()
}

/// Status feedback should not reserve a second bottom bar or intercept file clicks,
/// except for an explicit interactive control such as a transfer Cancel button.
@MainActor final class StatusNoticeView: NSVisualEffectView {
  weak var interactiveButton: NSButton?
  override func hitTest(_ point: NSPoint) -> NSView? {
    guard let button = interactiveButton, !button.isHidden, button.isEnabled else { return nil }
    let local = convert(point, from: superview)
    let inButton = button.convert(local, from: self)
    return button.bounds.contains(inButton) ? button : nil
  }
  override var wantsUpdateLayer: Bool { true }
  override func updateLayer() {
    super.updateLayer()
    layer?.borderWidth = 0.5
    layer?.borderColor = NSColor.separatorColor.cgColor
  }
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }
}

/// Keep symbol size independent of the toolbar's automatic image scaling.
@MainActor final class ToolbarIconButton: NSButton {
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
  var onFocusClick: (() -> Void)?

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func mouseDown(with event: NSEvent) {
    onFocusClick?()
  }

  override func draw(_ dirtyRect: NSRect) {
    NSColor.windowBackgroundColor.setFill()
    bounds.fill()
    if active {
      NSColor.controlAccentColor.withAlphaComponent(0.055).setFill()
      bounds.fill()
      NSColor.controlAccentColor.withAlphaComponent(0.85).setFill()
      NSRect(x: 0, y: bounds.maxY - 2, width: bounds.width, height: 2).fill()
    }
    NSColor.separatorColor.setFill()
    NSRect(x: 0, y: 0, width: bounds.width, height: 1 / (window?.backingScaleFactor ?? 2)).fill()
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }
}

@MainActor final class PaneFooterView: NSView {
  var onFocusClick: (() -> Void)?

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func mouseDown(with event: NSEvent) {
    onFocusClick?()
  }

  override func draw(_ dirtyRect: NSRect) {
    NSColor.windowBackgroundColor.setFill()
    bounds.fill()
    let line = 1 / (window?.backingScaleFactor ?? 2)
    NSColor.separatorColor.setFill()
    NSRect(x: 0, y: bounds.maxY - line, width: bounds.width, height: line).fill()
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }
}

/// Forward clicks on trailing empty space in standard breadcrumbs to focus the pane without
/// interfering with path item clicks, drags, or pop-up menus.
@MainActor final class PanePathControl: NSPathControl {
  var onEmptySpaceClick: (() -> Void)?

  func isEmptySpace(atWindowPoint windowPoint: NSPoint) -> Bool {
    guard pathStyle == .standard, let pathCell = cell as? NSPathCell else { return false }
    let localPoint = convert(windowPoint, from: nil)
    guard bounds.contains(localPoint) else { return false }
    return pathCell.pathComponentCell(at: localPoint, withFrame: bounds, in: self) == nil
  }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
    if let event, isEmptySpace(atWindowPoint: event.locationInWindow) { return true }
    return super.acceptsFirstMouse(for: event)
  }

  override func mouseDown(with event: NSEvent) {
    if isEmptySpace(atWindowPoint: event.locationInWindow) {
      onEmptySpaceClick?()
      return
    }
    super.mouseDown(with: event)
  }
}

/// Non-interactive status label inside pane chrome that preserves tooltips while forwarding
/// clicks to its enclosing bar to focus the pane.
@MainActor final class PaneChromeLabel: NSTextField {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func mouseDown(with event: NSEvent) {
    nextResponder?.mouseDown(with: event)
  }
}

/// Clip view for the pane tab bar so clicking empty tab-bar space activates and focuses the pane
/// even on the first click to an inactive window.
@MainActor final class PaneHeaderClipView: NSClipView {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor final class BrowserTabView: NSView {
  let selectButton: NSButton
  private let name: String
  private let selected: Bool
  private let tabIndex: Int
  private let canClose: Bool
  private weak var pane: PaneController?
  private var hoverArea: NSTrackingArea?
  private var hovered = false { didSet { needsDisplay = true } }
  var paneActive = false { didSet { needsDisplay = true } }

  init(name: String, path: String, index: Int, selected: Bool, canClose: Bool,
       tagDot: NSImage? = nil, target: PaneController) {
    self.name = name
    self.selected = selected
    self.tabIndex = index
    self.canClose = canClose
    self.pane = target
    selectButton = NSButton(title: name, target: target, action: #selector(PaneController.selectTab(_:)))
    super.init(frame: .zero)
    selectButton.tag = index
    selectButton.isBordered = false
    selectButton.bezelStyle = .inline
    selectButton.alignment = .center
    let font = NSFont.systemFont(ofSize: 12, weight: selected ? .semibold : .regular)
    selectButton.font = font
    if let tagDot {
      selectButton.image = tagDot
      selectButton.imagePosition = .imageLeading
      selectButton.imageHugsTitle = true
    }
    selectButton.lineBreakMode = .byTruncatingMiddle
    selectButton.toolTip = path
    selectButton.setAccessibilityLabel(name)
    selectButton.setAccessibilityValue(selected ? L("選択中") : L("未選択"))
    selectButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    selectButton.translatesAutoresizingMaskIntoConstraints = false
    applyTitleStyle()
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
    let titleWidth = (name as NSString).size(withAttributes: [.font: font]).width
    let dotExtra: CGFloat = tagDot == nil ? 0 : 14
    let tabWidth = min(196, max(44, ceil(titleWidth) + 20 + dotExtra + (canClose ? 23 : 0)))
    NSLayoutConstraint.activate([
      heightAnchor.constraint(equalToConstant: 26),
      widthAnchor.constraint(equalToConstant: tabWidth),
      selectButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
      selectButton.trailingAnchor.constraint(equalTo: trailing, constant: -8),
      selectButton.topAnchor.constraint(equalTo: topAnchor),
      selectButton.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    let context = target.makeTabContextMenu(for: index)
    menu = context
    selectButton.menu = context
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func applyTitleStyle() {
    let style = NSMutableParagraphStyle()
    style.alignment = .center
    style.lineBreakMode = .byTruncatingMiddle
    selectButton.attributedTitle = NSAttributedString(
      string: name,
      attributes: [
        .font: NSFont.systemFont(ofSize: 12, weight: selected ? .semibold : .regular),
        .foregroundColor: selected ? NSColor.labelColor : NSColor.secondaryLabelColor,
        .paragraphStyle: style,
      ])
  }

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
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil { hovered = false }
  }
  override func mouseDown(with event: NSEvent) {
    pane?.selectTab(selectButton)
  }
  override func otherMouseDown(with event: NSEvent) {
    if event.buttonNumber == 2, canClose {
      pane?.closeTabAtIndex(tabIndex)
      return
    }
    super.otherMouseDown(with: event)
  }

  override func draw(_ dirtyRect: NSRect) {
    if selected {
      (paneActive ? NSColor.controlAccentColor.withAlphaComponent(0.12) : NSColor.controlBackgroundColor)
        .setFill()
      NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5).fill()
    } else if hovered {
      NSColor.labelColor.withAlphaComponent(0.05).setFill()
      NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5).fill()
    }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    applyTitleStyle()
    needsDisplay = true
  }
}
