import AppKit
import CoveCore
import Foundation
import Testing
@testable import Cove

extension SharedStoreTests {
  @Test @MainActor func sidebarRendersEjectButtonOnlyForEjectableVolumesAndGuardsRoot() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("cove-eject-ui-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let originalRecent = StateStore.shared.state.recent
    defer { StateStore.shared.state.recent = originalRecent }

    let browser = BrowserWindowController(
      initial: root,
      operations: FileOperations(journalURL: root.appendingPathComponent("ops.jsonl")))
    browser.restoringWorkspace = true
    defer {
      browser.restoringWorkspace = true
      browser.panes.forEach { $0.teardown() }
      browser.window?.close()
    }

    let sidebar = browser.sidebar
    sidebar.rows = [
      SidebarController.Row(title: "Macintosh HD", symbol: "internaldrive", url: URL(fileURLWithPath: "/"), isEjectableVolume: false),
      SidebarController.Row(
        title: "NX-P4SE2TB", symbol: "externaldrive", url: URL(fileURLWithPath: "/Volumes/NX-P4SE2TB"),
        isEjectableVolume: true, volumeCapacity: (used: "1.2 TB", total: "2 TB")),
      SidebarController.Row(
        title: "Unknown Capacity", symbol: "externaldrive", url: URL(fileURLWithPath: "/Volumes/Unknown"),
        isEjectableVolume: true),
    ]
    sidebar.table.reloadData()

    // Root boot volume has NO trailing Eject button; external volume DOES have an Eject button.
    func allButtons(in view: NSView?) -> [NSButton] {
      guard let view else { return [] }
      return view.subviews.flatMap { subview in
        (subview is NSButton ? [subview as! NSButton] : []) + allButtons(in: subview)
      }
    }
    let col = sidebar.table.tableColumns.first
    let rootCell = sidebar.tableView(sidebar.table, viewFor: col, row: 0)
    let extCell = sidebar.tableView(sidebar.table, viewFor: col, row: 1)
    let rootButtons = allButtons(in: rootCell)
    let extButtons = allButtons(in: extCell)
    #expect(rootButtons.isEmpty)
    #expect(extButtons.count == 1)
    #expect(extButtons[0].isEnabled)

    let cell = try #require(extCell as? NSTableCellView)
    let title = try #require(cell.textField)
    let content = try #require(title.superview)
    let capacity = try #require(content.subviews.compactMap { $0 as? NSTextField }.last)
    let eject = try #require(extButtons.first)
    let accessibilityLabel = L("%@、使用済み %@、総容量 %@", "NX-P4SE2TB", "1.2 TB", "2 TB")
    #expect(title.accessibilityLabel() == accessibilityLabel)
    #expect(eject.accessibilityLabel() == L("%@を取り出す", "NX-P4SE2TB"))
    #expect(!capacity.isAccessibilityElement())

    let rowHost = NSView()
    cell.translatesAutoresizingMaskIntoConstraints = false
    rowHost.addSubview(cell)
    let widthConstraint = cell.widthAnchor.constraint(equalToConstant: 250)
    NSLayoutConstraint.activate([
      widthConstraint, cell.heightAnchor.constraint(equalToConstant: 32),
      cell.leadingAnchor.constraint(equalTo: rowHost.leadingAnchor),
      cell.topAnchor.constraint(equalTo: rowHost.topAnchor),
    ])
    for width: CGFloat in [250, 130, 60, 250] {
      widthConstraint.constant = width
      rowHost.layoutSubtreeIfNeeded()
      #expect(!eject.isHidden)
      #expect(eject.frame.maxX == width - 2)
      #expect(title.frame.maxX <= eject.frame.minX)
      #expect(title.accessibilityLabel() == accessibilityLabel)
      if width == 60 {
        #expect(capacity.isHidden)
      } else {
        #expect(!capacity.isHidden)
        #expect(capacity.stringValue == "1.2 TB / 2 TB")
        #expect(capacity.frame.width >= ceil(capacity.intrinsicContentSize.width))
        #expect(capacity.frame.maxX <= content.bounds.maxX - 4)
        if width == 130 {
          #expect(capacity.frame.maxY <= title.frame.minY)
          #expect(capacity.frame.maxY <= eject.frame.minY)
        } else {
          #expect(capacity.frame.minX > title.frame.maxX)
          #expect(capacity.frame.maxX <= eject.frame.minX)
        }
      }
    }

    let unknownCell = try #require(sidebar.tableView(sidebar.table, viewFor: col, row: 2))
    #expect(unknownCell.subviews.compactMap { $0 as? NSTextField }.map(\.stringValue) == ["Unknown Capacity"])
    #expect(unknownCell.subviews.contains { $0 is NSButton })

    // Selecting the external volume row resolves it as the Eject target; selecting root returns nil.
    sidebar.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    #expect(sidebar.selectedEjectableVolume() == nil)
    sidebar.table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
    #expect(sidebar.selectedEjectableVolume()?.url.path == "/Volumes/NX-P4SE2TB")
    #expect(sidebar.selectedEjectableVolume()?.name == "NX-P4SE2TB")

    // Menu validation refuses when window is not key and guards root safely.
    let ejectItem = NSMenuItem(title: "", action: #selector(BrowserWindowController.ejectSelectedVolume(_:)), keyEquivalent: "e")
    #expect(!browser.validateMenuItem(ejectItem))
  }

  @Test @MainActor func sidebarNarrowVolumeCapacityPreservesTrailingBAndEject() throws {
    let sidebar = SidebarController()
    _ = sidebar.view
    func allButtons(in view: NSView?) -> [NSButton] {
      guard let view else { return [] }
      return view.subviews.flatMap { subview in
        (subview is NSButton ? [subview as! NSButton] : []) + allButtons(in: subview)
      }
    }
    let col = sidebar.table.tableColumns.first
    let narrowSamples: [(name: String, used: String, total: String)] = [
      ("ExternalArchive6TB", "3.33 TB", "6 TB"),
      ("PhotographyWorkSSD2TB", "503.87 GB", "2.05 TB"),
    ]
    for sample in narrowSamples {
      sidebar.rows = [
        SidebarController.Row(
          title: sample.name, symbol: "externaldrive", url: URL(fileURLWithPath: "/Volumes/\(sample.name)"),
          customToolTip: "\(sample.name)\n\(L("使用済み %@、総容量 %@", sample.used, sample.total))",
          isEjectableVolume: true, volumeCapacity: (used: sample.used, total: sample.total)),
      ]
      sidebar.table.reloadData()
      let sampleCell = try #require(sidebar.tableView(sidebar.table, viewFor: col, row: 0) as? NSTableCellView)
      let sampleTitle = try #require(sampleCell.textField)
      let sampleContent = try #require(sampleTitle.superview)
      let sampleCapacity = try #require(sampleContent.subviews.compactMap { $0 as? NSTextField }.last)
      let sampleEject = try #require(allButtons(in: sampleCell).first)
      let host = NSView()
      sampleCell.translatesAutoresizingMaskIntoConstraints = false
      host.addSubview(sampleCell)
      let sampleWidth = sampleCell.widthAnchor.constraint(equalToConstant: 138)
      NSLayoutConstraint.activate([
        sampleWidth, sampleCell.heightAnchor.constraint(equalToConstant: 32),
        sampleCell.leadingAnchor.constraint(equalTo: host.leadingAnchor),
        sampleCell.topAnchor.constraint(equalTo: host.topAnchor),
      ])
      for width: CGFloat in [240, 170, 138, 128] {
        sampleWidth.constant = width
        host.layoutSubtreeIfNeeded()
        #expect(!sampleCapacity.isHidden)
        #expect(sampleCapacity.stringValue == "\(sample.used) / \(sample.total)")
        #expect(sampleCapacity.frame.width >= ceil(sampleCapacity.intrinsicContentSize.width))
        #expect(sampleCapacity.frame.minX >= 0)
        #expect(sampleCapacity.frame.maxX <= sampleContent.bounds.maxX - 4)
        #expect(sampleTitle.lineBreakMode == .byTruncatingMiddle)
        #expect(sampleTitle.frame.maxX <= sampleEject.frame.minX - 4)
        #expect(!sampleEject.isHidden)
        #expect(sampleEject.isEnabled)
        #expect(sampleEject.frame.maxX == width - 2)
        if sampleCapacity.frame.maxY <= sampleTitle.frame.minY {
          #expect(sampleCapacity.frame.maxY <= sampleEject.frame.minY)
        } else {
          #expect(sampleCapacity.frame.maxX <= sampleEject.frame.minX - 4)
        }
      }
      #expect(sampleCell.toolTip?.contains(sample.used) == true)
      #expect(sampleCell.toolTip?.contains(sample.total) == true)
    }
  }

  @Test @MainActor func sidebarDisablesFloatingGroupRowsAndPreservesHeaderControls() throws {
    let originalRecent = StateStore.shared.state.recent
    defer { StateStore.shared.state.recent = originalRecent }
    StateStore.shared.state.recent = (1...6).map { "/tmp/cove-recent-\($0)" }

    let sidebar = SidebarController()
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 200, height: 180),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentViewController = sidebar
    window.setContentSize(NSSize(width: 200, height: 180))
    sidebar.refresh()
    window.layoutIfNeeded()
    sidebar.view.layoutSubtreeIfNeeded()
    defer { window.close() }

    // Floating group rows must be disabled so Shortcuts and other headers scroll with items instead of overlapping.
    #expect(!sidebar.table.floatsGroupRows)

    let groupIndices = sidebar.rows.indices.filter { sidebar.rows[$0].isGroup }
    #expect(groupIndices.count == 6)
    let col = sidebar.table.tableColumns.first
    for idx in groupIndices {
      #expect(sidebar.tableView(sidebar.table, isGroupRow: idx))
      #expect(!sidebar.tableView(sidebar.table, shouldSelectRow: idx))
      let view = try #require(sidebar.tableView(sidebar.table, viewFor: col, row: idx))
      let row = sidebar.rows[idx]
      let buttons = view.subviews.compactMap { $0 as? NSButton }
      if row.offersFavoriteAddition || row.offersPresetAddition {
        #expect(buttons.count == 1)
        #expect(buttons[0].action != nil)
      } else if row.offersTagHeader {
        #expect(buttons.count == 2)
        #expect(buttons.allSatisfy { $0.action != nil })
      }
    }

    // Scroll down until Trash is near the top of the clip view; row 0 (Shortcuts) must scroll out, not overlap Trash.
    let trashIdx = try #require(sidebar.rows.firstIndex(where: { $0.isTrash }))
    #expect(sidebar.tableView(sidebar.table, shouldSelectRow: trashIdx))
    let scroll = try #require(sidebar.table.enclosingScrollView)
    let trashRect = sidebar.table.rect(ofRow: trashIdx)
    scroll.contentView.scroll(to: NSPoint(x: 0, y: trashRect.minY))
    scroll.reflectScrolledClipView(scroll.contentView)
    window.layoutIfNeeded()
    sidebar.view.layoutSubtreeIfNeeded()

    let visibleRows = sidebar.table.rows(in: sidebar.table.visibleRect)
    #expect(NSLocationInRange(trashIdx, visibleRows))
    #expect(!NSLocationInRange(0, visibleRows))
    if let shortcutsRowView = sidebar.table.rowView(atRow: 0, makeIfNecessary: false) {
      #expect(!shortcutsRowView.isFloating)
      if let trashRowView = sidebar.table.rowView(atRow: trashIdx, makeIfNecessary: false) {
        #expect(!shortcutsRowView.frame.intersects(trashRowView.frame))
      }
    }
  }
}

extension SharedStoreTests {
  @Test @MainActor func interruptedListingResumesWatchingAfterFailedEject() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let pane = PaneController(number: 1, saved: nil, initial: folder)
    _ = pane.view
    defer { pane.teardown() }
    pane.reload()
    await pane.releaseVolumeHandles().value
    pane.reload(background: true)

    let item = folder.appendingPathComponent("after-release.txt")
    try Data().write(to: item)
    let deadline = ContinuousClock.now + .seconds(5)
    while !pane.rows.contains(where: { $0.url == item }) && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(50))
    }
    #expect(pane.rows.contains { $0.url == item })
  }
}
