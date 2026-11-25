import AppKit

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

  init(name: String, path: String, index: Int, selected: Bool, canClose: Bool,
       target: PaneController) {
    self.selected = selected
    selectButton = NSButton(title: name, target: target, action: #selector(PaneController.selectTab(_:)))
    super.init(frame: .zero)
    selectButton.tag = index
    selectButton.isBordered = true
    selectButton.showsBorderOnlyWhileMouseInside = true
    selectButton.bezelStyle = .inline
    selectButton.alignment = .left
    selectButton.font = .systemFont(ofSize: 12, weight: selected ? .semibold : .regular)
    selectButton.contentTintColor = selected ? .labelColor : .secondaryLabelColor
    selectButton.lineBreakMode = .byTruncatingMiddle
    selectButton.toolTip = path
    selectButton.setAccessibilityLabel(name)
    selectButton.setAccessibilityValue(selected ? "選択中" : "未選択")
    selectButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    selectButton.translatesAutoresizingMaskIntoConstraints = false
    addSubview(selectButton)
    var trailing: NSLayoutXAxisAnchor = trailingAnchor
    if canClose {
      let close = symbolButton("xmark", "\(name)のタブを閉じる", target: target,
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
        close.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
        close.centerYAnchor.constraint(equalTo: centerYAnchor),
        close.widthAnchor.constraint(equalToConstant: 22),
        close.heightAnchor.constraint(equalToConstant: 24),
      ])
      trailing = close.leadingAnchor
    }
    NSLayoutConstraint.activate([
      heightAnchor.constraint(equalToConstant: 30),
      widthAnchor.constraint(greaterThanOrEqualToConstant: 88),
      widthAnchor.constraint(lessThanOrEqualToConstant: 200),
      selectButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
      selectButton.trailingAnchor.constraint(equalTo: trailing, constant: -8),
      selectButton.topAnchor.constraint(equalTo: topAnchor, constant: 2),
      selectButton.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func draw(_ dirtyRect: NSRect) {
    guard selected else { return }
    (paneActive ? NSColor.controlAccentColor.withAlphaComponent(0.10) : NSColor.controlBackgroundColor)
      .setFill()
    NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 7, yRadius: 7).fill()
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }
}
