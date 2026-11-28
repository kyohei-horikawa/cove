import AppKit
import CoveCore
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

extension SharedStoreTests {
  @Test @MainActor func clickingInactivePaneHeaderEmptyAreasFocusesPaneAndPreservesHeaderControls() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory
      .appendingPathComponent("cove-header-focus-\(UUID().uuidString)", isDirectory: true)
    let dirA = root.appendingPathComponent("Alpha", isDirectory: true)
    let dirB = root.appendingPathComponent("Beta", isDirectory: true)
    try fm.createDirectory(at: dirA, withIntermediateDirectories: true)
    try fm.createDirectory(at: dirB, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }

    let originalRecent = StateStore.shared.state.recent
    defer { StateStore.shared.state.recent = originalRecent }

    let browser = BrowserWindowController(
      initial: dirA,
      operations: FileOperations(journalURL: root.appendingPathComponent("ops.jsonl")))
    browser.restoringWorkspace = true
    defer {
      browser.restoringWorkspace = true
      browser.panes.forEach { $0.teardown() }
      browser.window?.close()
    }

    let window = try #require(browser.window)
    browser.rootSplit.splitViewItems[0].isCollapsed = true
    browser.inspectorItem.isCollapsed = true
    window.setContentSize(NSSize(width: 1400, height: 820))
    browser.setPaneLayout(.columns)
    let pane1 = browser.panes[0]
    let pane2 = browser.panes[1]
    // Use a short existing path so standard breadcrumb has ample trailing empty space.
    let shortDir = URL(fileURLWithPath: "/tmp")
    pane2.navigate(shortDir)
    pane1.setViewMode(.list)
    pane2.setViewMode(.list)
    window.contentView?.layoutSubtreeIfNeeded()

    func allDescendants(of view: NSView) -> [NSView] {
      view.subviews + view.subviews.flatMap(allDescendants(of:))
    }

    func leftMouseDown(at windowPoint: NSPoint) -> NSEvent? {
      NSEvent.mouseEvent(
        with: .leftMouseDown,
        location: windowPoint,
        modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber,
        context: nil,
        eventNumber: 1,
        clickCount: 1,
        pressure: 1.0)
    }

    func clickPoint(in targetView: NSView, localPoint: NSPoint) throws -> NSView {
      let windowPoint = targetView.convert(localPoint, to: nil)
      let contentView = try #require(window.contentView)
      let contentPoint = contentView.convert(windowPoint, from: nil)
      let hit = try #require(contentView.hitTest(contentPoint))
      let event = try #require(leftMouseDown(at: windowPoint))
      hit.mouseDown(with: event)
      return hit
    }

    func focusPane1() {
      browser.activate(pane1)
      window.makeFirstResponder(pane1.fileView)
      #expect(browser.activePane === pane1)
      #expect(window.firstResponder === pane1.table)
      #expect(pane1.header.active)
      #expect(!pane2.header.active)
    }

    // 1. Tab bar empty space (right of the tabs inside tabScroll) focuses Pane 2 in list mode.
    focusPane1()
    let tabScrollEmptyLocal = NSPoint(x: pane2.tabScroll.bounds.maxX - 12, y: pane2.tabScroll.bounds.midY)
    let tabScrollHit = try clickPoint(in: pane2.tabScroll, localPoint: tabScrollEmptyLocal)
    #expect(tabScrollHit.isDescendant(of: pane2.tabScroll))
    #expect(!(tabScrollHit is NSControl))
    #expect(tabScrollHit.acceptsFirstMouse(for: nil))
    #expect(browser.activePane === pane2)
    #expect(pane2.header.active)
    #expect(!pane1.header.active)
    #expect(window.firstResponder === pane2.table)

    // 2. Breadcrumb trailing empty space focuses Pane 2 in list mode.
    focusPane1()
    #expect(pane2.breadcrumb.pathStyle == .standard)
    let breadcrumbEmptyLocal = NSPoint(x: pane2.breadcrumb.bounds.maxX - 12, y: pane2.breadcrumb.bounds.midY)
    let breadcrumbEmptyWindow = pane2.breadcrumb.convert(breadcrumbEmptyLocal, to: nil)
    #expect(pane2.breadcrumb.isEmptySpace(atWindowPoint: breadcrumbEmptyWindow))
    let breadcrumbEmptyEvent = try #require(leftMouseDown(at: breadcrumbEmptyWindow))
    #expect(pane2.breadcrumb.acceptsFirstMouse(for: breadcrumbEmptyEvent))
    let breadcrumbHit = try clickPoint(in: pane2.breadcrumb, localPoint: breadcrumbEmptyLocal)
    #expect(breadcrumbHit === pane2.breadcrumb)
    #expect(browser.activePane === pane2)
    #expect(window.firstResponder === pane2.table)

    // 3. Header background margin focuses Pane 2.
    focusPane1()
    let headerMarginHit = try clickPoint(in: pane2.header, localPoint: NSPoint(x: 4, y: pane2.header.bounds.midY))
    #expect(headerMarginHit === pane2.header)
    #expect(browser.activePane === pane2)
    #expect(window.firstResponder === pane2.table)

    // 4. Footer empty/status area focuses Pane 2.
    focusPane1()
    let footerHit = try clickPoint(in: pane2.footer, localPoint: NSPoint(x: pane2.footer.bounds.midX, y: pane2.footer.bounds.midY))
    #expect(footerHit === pane2.footer)
    #expect(browser.activePane === pane2)
    #expect(window.firstResponder === pane2.table)

    // 5. Tile mode: clicking tab bar empty space or breadcrumb empty space focuses grid.
    pane2.setViewMode(.tiles)
    window.contentView?.layoutSubtreeIfNeeded()
    focusPane1()
    _ = try clickPoint(in: pane2.tabScroll, localPoint: tabScrollEmptyLocal)
    #expect(browser.activePane === pane2)
    #expect(window.firstResponder === pane2.grid)

    focusPane1()
    _ = try clickPoint(in: pane2.breadcrumb, localPoint: breadcrumbEmptyLocal)
    #expect(browser.activePane === pane2)
    #expect(window.firstResponder === pane2.grid)

    // 6. Breadcrumb item hit is NOT treated as empty space (interactive breadcrumb preserved).
    let pathCell = try #require(pane2.breadcrumb.cell as? NSPathCell)
    let firstComponent = try #require(pathCell.pathComponentCells.first)
    let firstItemRect = pathCell.rect(of: firstComponent, withFrame: pane2.breadcrumb.bounds, in: pane2.breadcrumb)
    let firstItemWindowPoint = pane2.breadcrumb.convert(NSPoint(x: firstItemRect.midX, y: firstItemRect.midY), to: nil)
    #expect(!pane2.breadcrumb.isEmptySpace(atWindowPoint: firstItemWindowPoint))

    // Also verify virtual location (Trash) breadcrumb trailing empty space vs item hit.
    pane2.openTrash()
    window.contentView?.layoutSubtreeIfNeeded()
    focusPane1()
    let trashEmptyWindow = pane2.breadcrumb.convert(breadcrumbEmptyLocal, to: nil)
    #expect(pane2.breadcrumb.isEmptySpace(atWindowPoint: trashEmptyWindow))
    _ = try clickPoint(in: pane2.breadcrumb, localPoint: breadcrumbEmptyLocal)
    #expect(browser.activePane === pane2)
    #expect(window.firstResponder === pane2.grid)
    if let trashCell = (pane2.breadcrumb.cell as? NSPathCell)?.pathComponentCells.first {
      let trashRect = (pane2.breadcrumb.cell as? NSPathCell)?.rect(
        of: trashCell, withFrame: pane2.breadcrumb.bounds, in: pane2.breadcrumb) ?? .zero
      let trashItemPoint = pane2.breadcrumb.convert(NSPoint(x: trashRect.midX, y: trashRect.midY), to: nil)
      #expect(!pane2.breadcrumb.isEmptySpace(atWindowPoint: trashItemPoint))
    }
    pane2.navigate(dirB)
    window.contentView?.layoutSubtreeIfNeeded()

    // 7. Interactive controls in header remain hit-testable and functional.
    pane2.newTab()
    window.contentView?.layoutSubtreeIfNeeded()
    #expect(pane2.tabs.count == 2)
    let tabViews = pane2.tabBar.arrangedSubviews.compactMap { $0 as? BrowserTabView }
    #expect(tabViews.count == 2)
    let contentView = try #require(window.contentView)

    // Tab select button & close button
    let firstTab = tabViews[0]
    let selectCenter = contentView.convert(
      NSPoint(x: firstTab.selectButton.bounds.midX, y: firstTab.selectButton.bounds.midY),
      from: firstTab.selectButton)
    #expect(contentView.hitTest(selectCenter) === firstTab.selectButton)
    let closeButtons = firstTab.subviews.compactMap { $0 as? NSButton }.filter { $0 !== firstTab.selectButton }
    let closeButton = try #require(closeButtons.first)
    let closeCenter = contentView.convert(
      NSPoint(x: closeButton.bounds.midX, y: closeButton.bounds.midY),
      from: closeButton)
    #expect(contentView.hitTest(closeCenter) === closeButton)

    // View mode segmented control, +, tab menu, back/forward, copy path, search buttons
    let headerButtons = allDescendants(of: pane2.header).compactMap { $0 as? NSButton }
    #expect(headerButtons.count >= 6)
    let viewModeCenter = contentView.convert(
      NSPoint(x: pane2.viewModeControl.bounds.midX, y: pane2.viewModeControl.bounds.midY),
      from: pane2.viewModeControl)
    #expect(contentView.hitTest(viewModeCenter) === pane2.viewModeControl)

    // Selecting another tab still switches tabs cleanly.
    firstTab.selectButton.performClick(nil)
    #expect(pane2.tabIndex == 0)

    // Closing a tab via close button still works.
    closeButton.performClick(nil)
    #expect(pane2.tabs.count == 1)

    // Search button toggles search field and clicking header empty space moves focus back to fileView.
    let searchButtons = allDescendants(of: pane2.header)
      .compactMap { $0 as? NSButton }
      .filter { $0.action == #selector(PaneController.toggleSearch) }
    let searchButton = try #require(searchButtons.first)
    let searchBtnCenter = contentView.convert(
      NSPoint(x: searchButton.bounds.midX, y: searchButton.bounds.midY),
      from: searchButton)
    #expect(contentView.hitTest(searchBtnCenter) === searchButton)
    searchButton.performClick(nil)
    #expect(!pane2.search.isHidden)
    window.contentView?.layoutSubtreeIfNeeded()
    let searchCenter = contentView.convert(
      NSPoint(x: pane2.search.bounds.midX, y: pane2.search.bounds.midY),
      from: pane2.search)
    #expect(contentView.hitTest(searchCenter)?.isDescendant(of: pane2.search) == true)

    // Path editing resigns cleanly when clicking header empty space on the other pane.
    pane1.focusPath()
    #expect(!pane1.pathField.isHidden)
    _ = try clickPoint(in: pane2.header, localPoint: NSPoint(x: 4, y: pane2.header.bounds.midY))
    #expect(browser.activePane === pane2)
    #expect(window.firstResponder === pane2.grid)
    #expect(pane1.pathField.isHidden)

    // Narrow pane switches breadcrumb to .popUp style, where clicking is NOT treated as empty space.
    let narrowWindow = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 340, height: 500),
      styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    let narrowPane = PaneController(number: 1, saved: nil, initial: dirB)
    narrowWindow.contentViewController = narrowPane
    defer { narrowPane.teardown() }
    narrowPane.view.layoutSubtreeIfNeeded()
    #expect(narrowPane.breadcrumb.pathStyle == .popUp)
    let popUpWindowPoint = narrowPane.breadcrumb.convert(
      NSPoint(x: narrowPane.breadcrumb.bounds.maxX - 8, y: narrowPane.breadcrumb.bounds.midY),
      to: nil)
    #expect(!narrowPane.breadcrumb.isEmptySpace(atWindowPoint: popUpWindowPoint))
  }
}
