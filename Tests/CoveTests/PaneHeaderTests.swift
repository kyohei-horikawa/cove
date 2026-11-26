import AppKit
import Foundation
import Testing
@testable import Cove

@Test @MainActor func paneHeaderOmitsPaneLabelAndKeepsLayoutAndFocusStateAcrossWidths() throws {
  let root = FileManager.default.temporaryDirectory
    .appendingPathComponent("cove-pane-header-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }

  let pane = PaneController(number: 1, saved: nil, initial: root)
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
    styleMask: [.titled, .resizable], backing: .buffered, defer: false)
  window.contentViewController = pane
  defer { pane.teardown() }

  func allDescendants(of view: NSView) -> [NSView] {
    view.subviews + view.subviews.flatMap(allDescendants(of:))
  }

  for width in [CGFloat(900), 460, 320] {
    window.setContentSize(NSSize(width: width, height: 600))
    pane.view.layoutSubtreeIfNeeded()

    let tabsRow = try #require(pane.tabScroll.superview as? NSStackView)
    #expect(tabsRow.arrangedSubviews.first === pane.tabScroll)
    #expect(tabsRow.arrangedSubviews.allSatisfy { !($0 is NSTextField) })

    let paneTitleStrings = Set([
      L("ペイン %@", "1"),
      LocalizedText.text("ペイン %@", language: "en", arguments: ["1"]),
      LocalizedText.text("ペイン %@", language: "ja", arguments: ["1"]),
    ])
    let matchingLabels = allDescendants(of: pane.header)
      .compactMap { $0 as? NSTextField }
      .filter { paneTitleStrings.contains($0.stringValue) }
    #expect(matchingLabels.isEmpty)

    let tabScrollFrame = pane.header.convert(pane.tabScroll.bounds, from: pane.tabScroll)
    let viewModeFrame = pane.header.convert(pane.viewModeControl.bounds, from: pane.viewModeControl)
    #expect(abs(tabScrollFrame.minX - 12) <= 1)
    #expect(tabScrollFrame.width >= 80)
    #expect(tabScrollFrame.height > 0)
    #expect(tabScrollFrame.maxX < viewModeFrame.minX)
    #expect(viewModeFrame.maxX <= width - 12)
  }

  pane.setActive(true)
  #expect(pane.header.active)
  #expect(pane.header.accessibilityLabel() == L("ペイン %@", "1"))
  #expect(pane.header.accessibilityValue() as? String == L("アクティブ"))
  let activeTabs = pane.tabBar.arrangedSubviews.compactMap { $0 as? BrowserTabView }
  #expect(!activeTabs.isEmpty)
  #expect(activeTabs.allSatisfy { $0.paneActive })

  pane.setActive(false)
  #expect(!pane.header.active)
  #expect(pane.header.accessibilityValue() as? String == L("非アクティブ"))
  #expect(activeTabs.allSatisfy { !$0.paneActive })
}
