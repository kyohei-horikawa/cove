import AppKit
import CoveCore
import Foundation
import Testing
@testable import Cove

extension SharedStoreTests {
  @Test @MainActor func inlineParentAndChildSelectionDeduplicatesCopyFooterAndGetInfo() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("cove-bugfix-dedup-\(UUID().uuidString)", isDirectory: true)
    let parent = root.appendingPathComponent("Parent", isDirectory: true)
    let child = parent.appendingPathComponent("child.bin")
    let sibling = root.appendingPathComponent("sibling.bin")
    try fm.createDirectory(at: parent, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    try Data(repeating: 0x01, count: 4_000).write(to: child)
    try Data(repeating: 0x02, count: 1_500).write(to: sibling)

    let originalFolderSizes = StateStore.shared.state.calculateFolderSizes
    defer { StateStore.shared.state.calculateFolderSizes = originalFolderSizes }
    StateStore.shared.state.calculateFolderSizes = true
    await FolderSizeService.shared.invalidateAll()

    let pane = PaneController(number: 1, saved: nil, initial: root)
    _ = pane.view
    pane.view.frame = NSRect(x: 0, y: 0, width: 640, height: 420)
    pane.view.layoutSubtreeIfNeeded()
    defer { pane.teardown() }
    pane.reload()

    for _ in 0..<100 where pane.rows.map(\.name) != ["Parent", "sibling.bin"] {
      try await Task.sleep(for: .milliseconds(15))
    }
    try #require(pane.rows.map(\.name) == ["Parent", "sibling.bin"])

    // Expand Parent inline.
    pane.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    #expect(pane.table.navigateDisclosure?(true) == true)
    for _ in 0..<100 where pane.rows.map(\.name) != ["Parent", "child.bin", "sibling.bin"] {
      try await Task.sleep(for: .milliseconds(15))
    }
    try #require(pane.rows.map(\.name) == ["Parent", "child.bin", "sibling.bin"])

    // Wait for Parent's folder size to resolve (4,000 bytes).
    for _ in 0..<100 where pane.folderSizeResults[parent.standardizedFileURL.path]?.bytes != 4_000 {
      try await Task.sleep(for: .milliseconds(20))
    }
    try #require(pane.folderSizeResults[parent.standardizedFileURL.path]?.bytes == 4_000)

    // Select all rows (Parent + child.bin + sibling.bin).
    pane.table.selectRowIndexes(IndexSet(integersIn: 0..<3), byExtendingSelection: false)
    #expect(pane.selection.map(\.name) == ["Parent", "child.bin", "sibling.bin"])
    #expect(pane.topLevelSelection.map(\.name) == ["Parent", "sibling.bin"])
    #expect(pane.trashSelectionURLs.map(\.lastPathComponent) == ["Parent", "sibling.bin"])

    // Footer must report 5,500 bytes (4,000 + 1,500), NOT 9,500 bytes (double-counting child.bin).
    pane.updateFooter()
    let expectedFormatted = ByteCountFormatter.string(fromByteCount: 5_500, countStyle: .file)
    let doubleCounted = ByteCountFormatter.string(fromByteCount: 9_500, countStyle: .file)
    #expect(pane.footer.stringValue.contains(expectedFormatted))
    #expect(!pane.footer.stringValue.contains(doubleCounted))

    // GetInfo multi-selection statistics must also avoid double-counting child.bin inside Parent.
    let infoModel = GetInfoModel()
    infoModel.load(urls: pane.selection.map(\.url), entries: pane.selection)
    for _ in 0..<100 where infoModel.folderStats == nil {
      try await Task.sleep(for: .milliseconds(20))
    }
    let stats = try #require(infoModel.folderStats)
    #expect(stats.bytes == 5_500)
    #expect(stats.files == 2)
    infoModel.cancel()

    // Out-of-bounds pasteboardWriter calls must safely return nil instead of crashing.
    #expect(pane.tableView(pane.table, pasteboardWriterForRow: 99) == nil)
    #expect(pane.collectionView(pane.grid, pasteboardWriterForItemAt: IndexPath(item: 99, section: 0)) == nil)
  }

  @Test @MainActor func inlineFolderMigrationKindFilterCollapseAndTabReselectPreserveState() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("cove-bugfix-inline-\(UUID().uuidString)", isDirectory: true)
    let album = root.appendingPathComponent("Album", isDirectory: true)
    let sub = album.appendingPathComponent("Sub", isDirectory: true)
    try fm.createDirectory(at: sub, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    try Data().write(to: sub.appendingPathComponent("shot.ARW"))
    try Data().write(to: root.appendingPathComponent(".secret"))

    let pane = PaneController(number: 1, saved: nil, initial: root)
    _ = pane.view
    defer { pane.teardown() }
    pane.reload()

    func waitForRows(_ expected: [String]) async throws {
      for _ in 0..<100 where pane.rows.map(\.name) != expected {
        try await Task.sleep(for: .milliseconds(15))
      }
      try #require(pane.rows.map(\.name) == expected)
    }

    try await waitForRows(["Album"])

    // Expand Album -> Sub.
    pane.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    #expect(pane.table.navigateDisclosure?(true) == true)
    try await waitForRows(["Album", "Sub"])
    pane.table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
    #expect(pane.table.navigateDisclosure?(true) == true)
    try await waitForRows(["Album", "Sub", "shot.ARW"])

    // Clicking the already-selected tab must NOT wipe expansion or selection.
    pane.table.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
    let tabBtn = NSButton()
    tabBtn.tag = pane.tabIndex
    pane.selectTab(tabBtn)
    #expect(pane.rows.map(\.name) == ["Album", "Sub", "shot.ARW"])
    #expect(pane.selection.map(\.name) == ["shot.ARW"])

    // Renaming an expanded folder and migrating expandedFolders preserves inline expansion.
    let renamedAlbum = root.appendingPathComponent("AlbumRenamed", isDirectory: true)
    try fm.moveItem(at: album, to: renamedAlbum)
    pane.migrateExpandedFolders(from: album, to: renamedAlbum)
    pane.reload()
    try await waitForRows(["AlbumRenamed", "Sub", "shot.ARW"])

    // With RAW filter active, unselected Left collapse must drop non-matching parent folders immediately.
    pane.setKindFilter(.raw)
    try await waitForRows(["AlbumRenamed", "Sub", "shot.ARW"])
    pane.table.deselectAll(nil)
    #expect(pane.table.navigateDisclosure?(false) == true)
    #expect(pane.rows.isEmpty)

    // Re-open hidden file inside the SAME current folder via openDirectPath: must reload with showHidden=true.
    #expect(!pane.showHidden)
    pane.setKindFilter(.all)
    try await waitForRows(["AlbumRenamed"])
    let secret = root.appendingPathComponent(".secret")
    pane.openDirectPath(secret)
    for _ in 0..<100 where pane.selection.map(\.name) != [".secret"] {
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(pane.showHidden)
    #expect(pane.rows.map(\.name).contains(".secret"))
    #expect(pane.selection.map(\.name) == [".secret"])
  }

  @Test @MainActor func hiddenPaneSuspensionDoesNotFreezeSubsequentReloadAndCmdRInvalidatesFolderSize() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("cove-bugfix-hidden-\(UUID().uuidString)", isDirectory: true)
    let album = root.appendingPathComponent("Album", isDirectory: true)
    let deep = album.appendingPathComponent("Deep", isDirectory: true)
    try fm.createDirectory(at: deep, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    try Data(repeating: 0x0A, count: 1_000).write(to: deep.appendingPathComponent("a.bin"))

    let originalFolderSizes = StateStore.shared.state.calculateFolderSizes
    let originalRecent = StateStore.shared.state.recent
    defer {
      StateStore.shared.state.calculateFolderSizes = originalFolderSizes
      StateStore.shared.state.recent = originalRecent
    }
    StateStore.shared.state.calculateFolderSizes = true
    await FolderSizeService.shared.invalidateAll()

    // 1. Applying a saved state with loadIfHidden=false must clear listingLoading so later background reload succeeds.
    let pane = PaneController(number: 2, saved: nil, initial: root)
    _ = pane.view
    defer { pane.teardown() }
    pane.reload()
    pane.applySaved(SavedPane(paths: [root.path], selectedTab: 0, showHidden: false), loadIfHidden: false)
    #expect(!pane.isListingLoading)
    pane.reload(background: true)
    for _ in 0..<100 where pane.rows.map(\.name) != ["Album"] {
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(pane.rows.map(\.name) == ["Album"])

    // 2. Cmd+R (BrowserWindowController.refresh) must invalidate cached folder sizes even when Album's own mtime is unchanged.
    let browser = BrowserWindowController(
      initial: root,
      operations: FileOperations(journalURL: root.appendingPathComponent("ops.jsonl")))
    browser.restoringWorkspace = true
    defer {
      browser.restoringWorkspace = true
      browser.panes.forEach { $0.teardown() }
      browser.window?.close()
    }
    let active = browser.activePane
    for _ in 0..<100 where active.folderSizeResults[album.standardizedFileURL.path]?.bytes != 1_000 {
      try await Task.sleep(for: .milliseconds(25))
    }
    try #require(active.folderSizeResults[album.standardizedFileURL.path]?.bytes == 1_000)

    // Write inside Deep (grandchild), preserving Album's mtime.
    let albumAttrsBefore = try fm.attributesOfItem(atPath: album.path)
    try Data(repeating: 0x0B, count: 2_500).write(to: deep.appendingPathComponent("b.bin"))
    if let oldMod = albumAttrsBefore[.modificationDate] as? Date {
      try? fm.setAttributes([.modificationDate: oldMod], ofItemAtPath: album.path)
    }

    browser.refresh(nil)
    for _ in 0..<150 where active.folderSizeResults[album.standardizedFileURL.path]?.bytes != 3_500 {
      try await Task.sleep(for: .milliseconds(25))
    }
    #expect(active.folderSizeResults[album.standardizedFileURL.path]?.bytes == 3_500)
  }

  @Test @MainActor func trashDisablesRenameDuplicateRevealLeakAndSidebarEjectRecoversAfterBusy() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("cove-bugfix-trash-eject-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    let sample = root.appendingPathComponent("sample.txt")
    try Data("x".utf8).write(to: sample)
    defer { try? fm.removeItem(at: root) }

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

    // Trash pane must never claim to reveal items from its previous regular folder.
    let pane = browser.activePane
    pane.openTrash()
    #expect(!pane.canRevealListedItem(sample))

    // In Trash view, rename and duplicate menu items must be refused.
    pane.rows = [try FileEntry(url: sample)]
    pane.table.reloadData()
    pane.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    let renameItem = NSMenuItem(title: "", action: #selector(BrowserWindowController.renameSelected(_:)), keyEquivalent: "")
    let dupItem = NSMenuItem(title: "", action: #selector(BrowserWindowController.duplicateSelected(_:)), keyEquivalent: "")
    #expect(!browser.validateMenuItem(renameItem))
    #expect(!browser.validateMenuItem(dupItem))

    // Sidebar Eject button rendered while busy=true must re-enable once busy returns to false and updateToolbar() runs.
    let sidebar = browser.sidebar
    sidebar.rows = [
      SidebarController.Row(
        title: "WorkSSD", symbol: "externaldrive", url: URL(fileURLWithPath: "/Volumes/WorkSSD"),
        isEjectableVolume: true, volumeCapacity: (used: "100 GB", total: "1 TB")),
    ]
    browser.busy = true
    sidebar.table.reloadData()
    sidebar.view.frame = NSRect(x: 0, y: 0, width: 220, height: 200)
    sidebar.view.layoutSubtreeIfNeeded()

    func allButtons(in view: NSView?) -> [NSButton] {
      guard let view else { return [] }
      return view.subviews.flatMap { sub in
        (sub is NSButton ? [sub as! NSButton] : []) + allButtons(in: sub)
      }
    }
    let rowView = try #require(sidebar.table.rowView(atRow: 0, makeIfNecessary: true))
    let ejectButton = try #require(allButtons(in: rowView).first)
    #expect(!ejectButton.isEnabled)

    browser.busy = false
    browser.updateToolbar()
    #expect(ejectButton.isEnabled)

    // Hidden pane escaping an ejected volume updates its tab to home without starting loading.
    let hiddenPane = PaneController(number: 3, saved: nil, initial: root)
    let home = fm.homeDirectoryForCurrentUser
    hiddenPane.escapeEjectedVolume(to: home)
    #expect(!hiddenPane.isViewLoaded)
    #expect(hiddenPane.url.standardizedFileURL.path == home.standardizedFileURL.path)
  }
}
