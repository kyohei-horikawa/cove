import AppKit
import CoveCore
import Foundation
import Testing
@testable import Cove

extension SharedStoreTests {
  @Test @MainActor func paneCalculatesFolderSizesAsynchronouslySortsBySizeAndRespectsToggle() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("cove-foldersize-ui-\(UUID().uuidString)")
    let external = fm.temporaryDirectory.appendingPathComponent("cove-foldersize-ext-\(UUID().uuidString)")
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    try fm.createDirectory(at: external, withIntermediateDirectories: true)
    defer {
      try? fm.removeItem(at: root)
      try? fm.removeItem(at: external)
    }

    try Data(repeating: 0xEE, count: 9_000).write(to: external.appendingPathComponent("outside.bin"))

    let smallDir = root.appendingPathComponent("01_Small", isDirectory: true)
    let largeDir = root.appendingPathComponent("02_Large", isDirectory: true)
    let nested = largeDir.appendingPathComponent("Sub", isDirectory: true)
    try fm.createDirectory(at: smallDir, withIntermediateDirectories: true)
    try fm.createDirectory(at: nested, withIntermediateDirectories: true)
    try Data(repeating: 0x01, count: 1_200).write(to: smallDir.appendingPathComponent("s.bin"))
    try Data(repeating: 0x02, count: 5_000).write(to: largeDir.appendingPathComponent("a.bin"))
    try Data(repeating: 0x03, count: 3_000).write(to: nested.appendingPathComponent("b.bin"))
    try fm.createSymbolicLink(at: root.appendingPathComponent("03_Link"), withDestinationURL: external)

    let originalPref = StateStore.shared.state.calculateFolderSizes
    defer { StateStore.shared.state.calculateFolderSizes = originalPref }
    StateStore.shared.state.calculateFolderSizes = true
    await FolderSizeService.shared.invalidateAll()

    let pane = PaneController(number: 1, saved: nil, initial: root)
    _ = pane.view
    pane.view.frame = NSRect(x: 0, y: 0, width: 640, height: 420)
    pane.view.layoutSubtreeIfNeeded()
    pane.reload()

    let deadline = Date().addingTimeInterval(3.0)
    while Date() < deadline {
      if pane.folderSizeResults[smallDir.standardizedFileURL.path]?.bytes == 1_200,
         pane.folderSizeResults[largeDir.standardizedFileURL.path]?.bytes == 8_000
      {
        break
      }
      try await Task.sleep(for: .milliseconds(25))
    }

    #expect(pane.folderSizeResults[smallDir.standardizedFileURL.path]?.bytes == 1_200)
    #expect(pane.folderSizeResults[largeDir.standardizedFileURL.path]?.bytes == 8_000)
    // Symlink to external folder must NOT be calculated.
    #expect(pane.folderSizeResults[root.appendingPathComponent("03_Link").standardizedFileURL.path] == nil)

    // Verify rendered Size column cell text for folder vs symlink.
    let sizeCol = try #require(pane.table.tableColumn(withIdentifier: .init("size")))
    let largeRow = try #require(pane.rows.firstIndex(where: { $0.name == "02_Large" }))
    let linkRow = try #require(pane.rows.firstIndex(where: { $0.name == "03_Link" }))
    let largeCell = pane.tableView(pane.table, viewFor: sizeCol, row: largeRow) as? NSTableCellView
    let linkCell = pane.tableView(pane.table, viewFor: sizeCol, row: linkRow) as? NSTableCellView
    #expect(largeCell?.textField?.stringValue != "—")
    #expect(largeCell?.textField?.stringValue != "…")
    #expect(linkCell?.textField?.stringValue == "—")

    // Sorting descending by size places 02_Large before 01_Small.
    pane.setSort(key: "size", ascending: false)
    let sortDeadline = Date().addingTimeInterval(2.0)
    while Date() < sortDeadline {
      if pane.rows.first?.name == "02_Large" { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(pane.rows.prefix(2).map(\.name) == ["02_Large", "01_Small"])

    // Turning folder size calculation OFF clears displayed folder sizes back to "—".
    StateStore.shared.state.calculateFolderSizes = false
    pane.handleFolderSizePreferenceChanged()
    #expect(pane.folderSizeResults.isEmpty)
    let disabledRow = try #require(pane.rows.firstIndex(where: { $0.name == "02_Large" }))
    let disabledCell = pane.tableView(pane.table, viewFor: sizeCol, row: disabledRow) as? NSTableCellView
    #expect(disabledCell?.textField?.stringValue == "—")

    pane.teardown()
  }
}
