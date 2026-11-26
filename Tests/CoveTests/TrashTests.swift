import AppKit
import CoveCore
import Foundation
import Testing
@testable import Cove

extension SharedStoreTests {
  @Test @MainActor func trashViewOpensFromSidebarDisablesDoubleTrashAndHandlesSidebarDrops() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("cove-trash-ui-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let sample = root.appendingPathComponent("discard.txt")
    try Data("x".utf8).write(to: sample)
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

    // Sidebar includes a Trash row and accepts external file drops onto it, rejecting items already in Trash.
    browser.sidebar.refresh()
    let trashIdx = try #require(browser.sidebar.rows.firstIndex(where: { $0.isTrash }))
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    #expect(board.writeObjects([sample as NSURL]))
    #expect(browser.sidebar.trashDropURLs(pasteboard: board, sourceOperations: .copy, row: trashIdx, operation: .on) == [sample])
    #expect(browser.sidebar.trashDropURLs(pasteboard: board, sourceOperations: .copy, row: trashIdx, operation: .above) == nil)

    let alreadyInTrash = DirectoryService.homeTrashURL().appendingPathComponent("already.txt")
    board.clearContents()
    #expect(board.writeObjects([alreadyInTrash as NSURL]))
    #expect(browser.sidebar.trashDropURLs(pasteboard: board, sourceOperations: .copy, row: trashIdx, operation: .on) == nil)

    // Opening Trash sets virtual Trash target, tab title, non-URL breadcrumb, and preserves valid SavedPane folder path.
    let pane = browser.activePane
    pane.openTrash()
    #expect(pane.isShowingTrash)
    #expect(pane.isVirtualLocation)
    #expect(pane.breadcrumb.url == nil)
    #expect(pane.breadcrumb.pathItems.count == 1)
    #expect(pane.breadcrumb.pathItems.first?.image?.size == NSSize(width: 16, height: 16))
    #expect(pane.saved.paths.allSatisfy { $0.hasPrefix("/") })

    // In Trash view, paste, copyFolderPath, and double-trash are safely disabled.
    #expect(pane.table.canPaste?() == false)
    #expect(pane.grid.canPaste?() == false)
    let copyFolderItem = NSMenuItem(title: "Copy Folder", action: #selector(PaneController.copyFolderPath), keyEquivalent: "")
    #expect(!pane.validateMenuItem(copyFolderItem))

    // Closing and restoring a Trash tab restores the Trash target cleanly.
    pane.openInNewTab(root)
    pane.openTrashInNewTab()
    #expect(pane.isShowingTrash)
    pane.closeTab()
    #expect(pane.closedTabs.last == .trash)
    pane.restoreTab()
    #expect(pane.isShowingTrash)

    // ⌘I on empty selection in Trash targets the home Trash directory cleanly.
    browser.window?.makeFirstResponder(pane.fileView)
    #expect(browser.getInfoTargets().urls.map(\.path) == [DirectoryService.homeTrashURL().path])

    // Trash banner bar is hidden in normal folders and emptyTrash / restore menus validate mainWindowKey & Trash state.
    pane.navigate(root)
    #expect(pane.trashBar.isHidden)
    #expect(!pane.restoreTrashButton.isEnabled)
    let emptyItem = NSMenuItem(title: "", action: #selector(BrowserWindowController.emptyTrash(_:)), keyEquivalent: "")
    #expect(!browser.validateMenuItem(emptyItem))
    let putBackItem = NSMenuItem(title: "", action: #selector(BrowserWindowController.putBackSelected(_:)), keyEquivalent: "")
    #expect(!browser.validateMenuItem(putBackItem))
    let restoreFolderItem = NSMenuItem(title: "", action: #selector(BrowserWindowController.restoreSelectedToFolder(_:)), keyEquivalent: "")
    #expect(!browser.validateMenuItem(restoreFolderItem))
    let restoreOtherItem = NSMenuItem(title: "", action: #selector(BrowserWindowController.restoreSelectedToOtherPane(_:)), keyEquivalent: "")
    #expect(!browser.validateMenuItem(restoreOtherItem))
  }
}
