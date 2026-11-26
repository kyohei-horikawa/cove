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

@Test @MainActor func unmodifiedLeftWithNoSelectionCollapsesNestedAndPendingFoldersInItsPane() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
  let parent = root.appendingPathComponent("Parent/Nested", isDirectory: true)
  let pending = root.appendingPathComponent("Pending", isDirectory: true)
  let fm = FileManager.default
  try fm.createDirectory(at: parent, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: root) }
  try fm.createDirectory(at: pending, withIntermediateDirectories: true)
  try Data().write(to: parent.appendingPathComponent("photo.txt"))
  try Data().write(to: pending.appendingPathComponent("pending.txt"))
  let pane = PaneController(number: 1, saved: nil, initial: root)
  let other = PaneController(number: 2, saved: nil, initial: root)
  for controller in [pane, other] {
    controller.loadViewIfNeeded()
    controller.reload()
  }
  defer { pane.teardown(); other.teardown() }

  func waitForRows(_ expected: [String], in controller: PaneController) async throws {
    for _ in 0..<100 where controller.rows.map(\.name) != expected {
      try await Task.sleep(for: .milliseconds(10))
    }
    try #require(controller.rows.map(\.name) == expected)
  }
  func press(_ key: UInt16, in controller: PaneController) throws {
    let character = key == 123 ? "\u{F702}" : "\u{F703}"
    let event = try #require(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: 0, context: nil, characters: character,
      charactersIgnoringModifiers: character, isARepeat: false, keyCode: key))
    controller.table.keyDown(with: event)
  }
  let roots = ["Parent", "Pending"]
  let branch = ["Parent", "Nested", "Pending"]
  for controller in [pane, other] {
    try await waitForRows(roots, in: controller)
    controller.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    try press(124, in: controller)
    try await waitForRows(branch, in: controller)
  }

  pane.table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
  try press(124, in: pane)
  try await waitForRows(["Parent", "Nested", "photo.txt", "Pending"], in: pane)
  pane.table.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
  try press(123, in: pane)
  #expect(pane.selection.map(\.name) == ["Nested"])
  #expect(pane.rows.map(\.name).contains("photo.txt"))

  pane.table.selectRowIndexes(IndexSet([0, 3]), byExtendingSelection: false)
  #expect(pane.table.navigateDisclosure?(false) == false)
  pane.table.selectRowIndexes(IndexSet(integer: 3), byExtendingSelection: false)
  try press(124, in: pane)
  pane.table.deselectAll(nil)
  #expect(pane.table.navigateDisclosure?(true) == false)
  try press(123, in: pane)
  #expect(pane.rows.map(\.name) == roots)
  #expect(pane.selection.isEmpty)

  pane.reload(background: true)
  try await waitForRows(roots, in: pane)
  try await Task.sleep(for: .milliseconds(100))
  #expect(pane.rows.map(\.name) == roots)
  #expect(pane.selection.isEmpty)
  #expect(pane.url.path == root.path)
  #expect(other.rows.map(\.name) == branch)
}

@Test @MainActor func fileListKindFilterUsesExpandedBranchesAndRetainsTheirState() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
  let nested = root.appendingPathComponent("Photos/Set", isDirectory: true)
  let unopened = root.appendingPathComponent("Photos/Unopened", isDirectory: true)
  let fm = FileManager.default
  try fm.createDirectory(at: nested, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: root) }
  try fm.createDirectory(at: unopened, withIntermediateDirectories: true)
  try Data().write(to: nested.appendingPathComponent("raw.ARW"))
  try Data().write(to: nested.appendingPathComponent("preview.jpg"))
  try Data().write(to: unopened.appendingPathComponent("unseen.ARW"))

  let pane = PaneController(number: 1, saved: nil, initial: root)
  pane.loadViewIfNeeded()
  defer { pane.teardown() }
  pane.reload()

  func waitForRows(_ expected: [String]) async throws {
    for _ in 0..<100 where pane.rows.map(\.name) != expected {
      try await Task.sleep(for: .milliseconds(10))
    }
    try #require(pane.rows.map(\.name) == expected)
  }
  try await waitForRows(["Photos"])
  for row in 0...1 {
    pane.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
    #expect(pane.table.navigateDisclosure?(true) == true)
    if row == 0 { try await waitForRows(["Photos", "Set", "Unopened"]) }
  }
  let allRows = ["Photos", "Set", "preview.jpg", "raw.ARW", "Unopened"]
  try await waitForRows(allRows)
  pane.table.selectRowIndexes(IndexSet(integer: 3), byExtendingSelection: false)

  pane.setKindFilter(.raw)
  try await waitForRows(["Photos", "Set", "raw.ARW"])
  #expect(pane.selection.map(\.name) == ["raw.ARW"])
  #expect(pane.table.navigateDisclosure?(false) == true)
  #expect(pane.selection.map(\.name) == ["Set"])
  pane.setKindFilter(.all)
  try await waitForRows(allRows)
  #expect(pane.selection.map(\.name) == ["Set"])

  pane.setKindFilter(.videos)
  try await waitForRows([])
  #expect(!pane.emptyOverlay.isHidden)
  #expect(pane.selection.isEmpty)
  pane.setKindFilter(.jpeg)
  try await waitForRows(["Photos", "Set", "preview.jpg"])
  pane.setKindFilter(.all)
  try await waitForRows(allRows)
  #expect(pane.selection.isEmpty)

  pane.setViewMode(.tiles)
  pane.setKindFilter(.raw)
  try await waitForRows([])
}
