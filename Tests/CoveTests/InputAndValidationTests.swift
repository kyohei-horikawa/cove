import AppKit
import CoveCore
import Foundation
import Testing
@testable import Cove

@Test @MainActor func responderUndoAndFileViewValidationWorkCleanly() throws {
  // NSWindow handles undo: for NSTextField's field editor, while FileTable/FileGrid handle file undo:
  // as first responders before NSWindow so Cmd-Z edits text in text fields and undoes file ops in file views.
  let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 200),
    styleMask: [.titled], backing: .buffered, defer: false)
  let field = NSTextField(frame: NSRect(x: 10, y: 10, width: 200, height: 24))
  window.contentView?.addSubview(field)
  window.makeFirstResponder(field)
  #expect(window.firstResponder is NSTextView)
  #expect(window.responds(to: #selector(FileTable.undo(_:))))

  let table = FileTable()
  table.canCopy = { false }
  table.canPaste = { true }
  table.canUndoFiles = { false }
  let copyItem = NSMenuItem(title: "Copy", action: #selector(FileTable.copy(_:)), keyEquivalent: "c")
  let pasteItem = NSMenuItem(title: "Paste", action: #selector(FileTable.paste(_:)), keyEquivalent: "v")
  let undoItem = NSMenuItem(title: "Undo", action: #selector(FileTable.undo(_:)), keyEquivalent: "z")
  #expect(!table.validateUserInterfaceItem(copyItem))
  #expect(table.validateUserInterfaceItem(pasteItem))
  #expect(!table.validateUserInterfaceItem(undoItem))
  table.canUndoFiles = { true }
  #expect(table.validateUserInterfaceItem(undoItem))

  let grid = FileGrid()
  grid.canCopy = { true }
  grid.canPaste = { false }
  grid.canUndoFiles = { true }
  #expect(grid.validateUserInterfaceItem(copyItem))
  #expect(!grid.validateUserInterfaceItem(pasteItem))
  #expect(grid.validateUserInterfaceItem(undoItem))
}

@Test @MainActor func unloadedPaneRestoreSessionKeepsViewLazyAndNavigationFlagsAccurate() {
  let saved = SavedPane(paths: ["/"], selectedTab: 0, showHidden: false)
  let oldPane = PaneController(number: 3, saved: saved, initial: URL(fileURLWithPath: "/"))
  oldPane.closedTabs = [URL(fileURLWithPath: "/tmp")]
  #expect(!oldPane.isViewLoaded)
  #expect(!oldPane.canGoUp)
  #expect(!oldPane.canGoBack)
  #expect(!oldPane.canGoForward)

  let newPane = PaneController(number: 3, saved: saved, initial: URL(fileURLWithPath: "/tmp"))
  newPane.restoreSession(from: oldPane)
  #expect(!newPane.isViewLoaded)
  #expect(newPane.url.path == "/")
  #expect(newPane.closedTabs == [URL(fileURLWithPath: "/tmp")])
}

@Test @MainActor func thumbnailPipelineSupportsAllRawExtensionsAndKeyDistinguishesKind() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("cove-thumb-raw-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }

  for ext in ["arw", "orf", "rw2", "pef", "iiq"] {
    let url = root.appendingPathComponent("sample.\(ext)")
    try Data().write(to: url)
    let entry = try FileEntry(url: url)
    #expect(ThumbnailPipeline.supports(entry))
  }

  let fileURL = root.appendingPathComponent("same")
  try Data().write(to: fileURL)
  let fileEntry = try FileEntry(url: fileURL)
  let fileKey = ThumbnailKey(fileEntry, pixels: 96)
  try FileManager.default.removeItem(at: fileURL)
  try FileManager.default.createDirectory(at: fileURL, withIntermediateDirectories: false)
  let dirEntry = try FileEntry(url: URL(fileURLWithPath: fileURL.path))
  let dirKey = ThumbnailKey(dirEntry, pixels: 96)
  #expect(fileKey != dirKey)
}

@Test @MainActor func renameSelectionRangeSelectsStemOnlyForFiles() {
  let raw = BrowserWindowController.renameSelectionRange(for: "DSC00123.ARW", isDirectory: false)
  #expect(raw == NSRange(location: 0, length: 8))

  let compound = BrowserWindowController.renameSelectionRange(for: "archive.tar.gz", isDirectory: false)
  #expect(compound == NSRange(location: 0, length: 11))

  let dotfile = BrowserWindowController.renameSelectionRange(for: ".gitignore", isDirectory: false)
  #expect(dotfile == NSRange(location: 0, length: 10))

  let dotWithExt = BrowserWindowController.renameSelectionRange(for: ".env.local", isDirectory: false)
  #expect(dotWithExt == NSRange(location: 0, length: 4))

  let noExt = BrowserWindowController.renameSelectionRange(for: "Makefile", isDirectory: false)
  #expect(noExt == NSRange(location: 0, length: 8))

  let folder = BrowserWindowController.renameSelectionRange(for: "release v1.0", isDirectory: true)
  #expect(folder == NSRange(location: 0, length: 12))
}

@Test @MainActor func dropValidationRejectsSelfFolderAndAllowsSubfolderDrops() {
  let pane = PaneController(number: 1, saved: nil, initial: URL(fileURLWithPath: "/tmp/source"))
  let sourceFile = URL(fileURLWithPath: "/tmp/source/photo.jpg")
  let subfolder = URL(fileURLWithPath: "/tmp/source/export")
  let otherFile = URL(fileURLWithPath: "/tmp/other/clip.mov")

  #expect(!pane.shouldAcceptDrop([sourceFile], into: URL(fileURLWithPath: "/tmp/source")))
  #expect(!pane.shouldAcceptDrop([subfolder], into: subfolder))
  #expect(pane.shouldAcceptDrop([sourceFile], into: subfolder))
  #expect(pane.shouldAcceptDrop([otherFile], into: URL(fileURLWithPath: "/tmp/source")))
  #expect(!pane.shouldAcceptDrop([], into: URL(fileURLWithPath: "/tmp/source")))
}

@Test @MainActor func tabCyclingAndCloseOtherTabsRecordClosedHistory() {
  let saved = SavedPane(paths: ["/tmp", "/usr", "/var"], selectedTab: 1, showHidden: false)
  let pane = PaneController(number: 1, saved: saved, initial: URL(fileURLWithPath: "/tmp"))
  _ = pane.view
  defer { pane.teardown() }

  #expect(pane.tabIndex == 1)
  pane.selectNextTab()
  #expect(pane.tabIndex == 2)
  pane.selectNextTab()
  #expect(pane.tabIndex == 0)
  pane.selectPreviousTab()
  #expect(pane.tabIndex == 2)

  pane.closeOtherTabs(keeping: 1)
  #expect(pane.tabs.count == 1)
  #expect(pane.tabs[0].url.path == "/usr")
  #expect(pane.closedTabs.map(\.path) == ["/tmp", "/var"])
}

@Test @MainActor func nextAvailableFolderNameAvoidsCaseInsensitiveCollisions() {
  #expect(BrowserWindowController.nextAvailableFolderName(base: "New Folder", existingNames: []) == "New Folder")
  #expect(
    BrowserWindowController.nextAvailableFolderName(
      base: "New Folder", existingNames: ["new folder", "New Folder 2"]) == "New Folder 3")
  #expect(
    BrowserWindowController.nextAvailableFolderName(
      base: "新しいフォルダ", existingNames: ["新しいフォルダ"]) == "新しいフォルダ 2")
}

@Test @MainActor func paneSortMenuUpdatesDescriptorsAndPersistsInSavedState() {
  let pane = PaneController(number: 1, saved: nil, initial: URL(fileURLWithPath: "/tmp"))
  _ = pane.view
  defer { pane.teardown() }

  #expect(pane.currentSortKey == "name")
  #expect(pane.currentSortAscending == true)

  pane.setSort(key: "modified", ascending: false)
  #expect(pane.currentSortKey == "modified")
  #expect(pane.currentSortAscending == false)
  #expect(pane.saved.sortKey == "modified")
  #expect(pane.saved.sortAscending == false)
}
