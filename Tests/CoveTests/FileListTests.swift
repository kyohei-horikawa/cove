import AppKit
import CoveCore
import Foundation
import Testing
@testable import Cove

@Test func inlineFoldersKeepSiblingSortAndIgnoreCollapsedOrReplacedBranches() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let parent = root.appendingPathComponent("Parent", isDirectory: true)
  let nested = parent.appendingPathComponent("Nested", isDirectory: true)
  let outside = root.appendingPathComponent("Outside")
  let fm = FileManager.default
  try fm.createDirectory(at: nested, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: root) }
  try fm.createDirectory(at: outside, withIntermediateDirectories: false)
  for name in ["a.txt", "z.txt"] {
    try Data().write(to: nested.appendingPathComponent(name))
    try Data().write(to: parent.appendingPathComponent(name))
  }
  try Data().write(to: outside.appendingPathComponent("outside.txt"))
  let service = DirectoryService()
  let roots = try await service.entries(at: root)
  let expanded = try await InlineFolderRows.build(
    roots: roots, rootFolder: root, expanded: [parent, nested], cached: [:],
    service: service, includingHidden: false, sortKey: "name", ascending: false, folderSizes: [:])
  #expect(expanded.entries.map(\.name) == ["Outside", "Parent", "Nested", "z.txt", "a.txt", "z.txt", "a.txt"])
  #expect(expanded.entries.map { expanded.depths[$0.url] ?? 0 } == [0, 0, 1, 2, 2, 1, 1])

  let collapsed = try await InlineFolderRows.build(
    roots: roots, rootFolder: root, expanded: [nested], cached: expanded.listings,
    service: service, includingHidden: false, sortKey: "name", ascending: true, folderSizes: [:])
  #expect(collapsed.entries == roots)
  #expect(collapsed.listings.isEmpty)

  try fm.removeItem(at: parent)
  try fm.createSymbolicLink(at: parent, withDestinationURL: outside)
  let reloaded = try await InlineFolderRows.build(
    roots: roots, rootFolder: root, expanded: [parent, nested], cached: [:],
    service: service, includingHidden: false, sortKey: "name", ascending: true, folderSizes: [:])
  #expect(reloaded.entries == roots)
  #expect(reloaded.listings.count == 1)
  #expect(reloaded.listings[parent]?.statusKey != nil)
}

@Test @MainActor func fileListRowPitchKeepsSavedDensityAndTileSizing() throws {
  let root = FileManager.default.temporaryDirectory
  let pane = PaneController(number: 1, saved: nil, initial: root)
  pane.loadViewIfNeeded()
  defer { pane.teardown() }
  pane.rows = [try FileEntry(url: root), try FileEntry(url: root)]
  let name = pane.table.tableColumns[0]
  let expected: [(Double, CGFloat, CGFloat, CGFloat)] = [
    (24, 22, 12, 16), (30, 26, 13, 20), (38, 33, 15, 26),
  ]
  for (density, pitch, textSize, iconSize) in expected {
    pane.setDensity(density)
    #expect(pane.table.rect(ofRow: 1).minY - pane.table.rect(ofRow: 0).minY == pitch)
    #expect(pane.saved.rowHeight == density)
    let cell = try #require(pane.tableView(pane.table, viewFor: name, row: 0) as? NSTableCellView)
    cell.layoutSubtreeIfNeeded()
    #expect(cell.textField?.font?.pointSize == textSize)
    #expect(cell.imageView?.frame.height == iconSize)
    let layout = try #require(pane.grid.collectionViewLayout as? LeadingGridLayout)
    #expect(layout.itemSize == LeadingGridLayout.tileSize(for: density))
  }
}

@Test @MainActor func fileListDropsCancelledBranchesAndTrashesSelectedAncestorsOnlyOnce() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
  let parent = root.appendingPathComponent("Parent", isDirectory: true)
  let child = parent.appendingPathComponent("photo.txt")
  try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  try Data().write(to: child)
  let pane = PaneController(number: 1, saved: nil, initial: root)
  pane.loadViewIfNeeded()
  defer { pane.teardown() }
  pane.reload()

  for _ in 0..<100 where pane.rows.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
  try #require(pane.rows.map(\.name) == ["Parent"])
  pane.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
  #expect(pane.table.navigateDisclosure?(true) == true)
  #expect(pane.table.navigateDisclosure?(false) == true)
  try await Task.sleep(for: .milliseconds(50))
  #expect(pane.rows.map(\.name) == ["Parent"])

  #expect(pane.table.navigateDisclosure?(true) == true)
  for _ in 0..<100 where pane.rows.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
  try #require(pane.rows.map(\.name) == ["Parent", "photo.txt"])
  pane.table.selectRowIndexes(IndexSet(integersIn: 0..<2), byExtendingSelection: false)
  #expect(pane.selection.map(\.name) == ["Parent", "photo.txt"])
  #expect(pane.trashSelectionURLs == [parent])
}
