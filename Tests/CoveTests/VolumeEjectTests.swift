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
    let col = sidebar.table.tableColumns.first
    let rootCell = sidebar.tableView(sidebar.table, viewFor: col, row: 0)
    let extCell = sidebar.tableView(sidebar.table, viewFor: col, row: 1)
    let rootButtons = rootCell?.subviews.compactMap { $0 as? NSButton } ?? []
    let extButtons = extCell?.subviews.compactMap { $0 as? NSButton } ?? []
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
    for width: CGFloat in [250, 130, 85, 250] {
      widthConstraint.constant = width
      rowHost.layoutSubtreeIfNeeded()
      #expect(!eject.isHidden)
      #expect(eject.frame.maxX == width - 2)
      #expect(content.frame.maxX <= eject.frame.minX)
      #expect(title.accessibilityLabel() == accessibilityLabel)
      if width == 85 {
        #expect(capacity.isHidden)
      } else {
        #expect(!capacity.isHidden)
        #expect(capacity.stringValue == "1.2 TB / 2 TB")
        #expect(capacity.frame.width >= capacity.intrinsicContentSize.width)
        #expect(capacity.frame.maxX <= content.bounds.maxX)
        if width == 130 {
          #expect(capacity.frame.maxY <= title.frame.minY)
        } else {
          #expect(capacity.frame.minX > title.frame.maxX)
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
