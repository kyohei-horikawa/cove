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
  oldPane.closedTabs = [.folder(URL(fileURLWithPath: "/tmp"))]
  #expect(!oldPane.isViewLoaded)
  #expect(!oldPane.canGoUp)
  #expect(!oldPane.canGoBack)
  #expect(!oldPane.canGoForward)

  let newPane = PaneController(number: 3, saved: saved, initial: URL(fileURLWithPath: "/tmp"))
  newPane.restoreSession(from: oldPane)
  #expect(!newPane.isViewLoaded)
  #expect(newPane.url.path == "/")
  #expect(newPane.closedTabs == [.folder(URL(fileURLWithPath: "/tmp"))])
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

@Test @MainActor func dropValidationRejectsSelfAndDescendantFoldersAndGridResolvesSubfolderTiles() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("cove-drop-\(UUID().uuidString)", isDirectory: true)
  let sub = root.appendingPathComponent("export", isDirectory: true)
  let nested = sub.appendingPathComponent("nested", isDirectory: true)
  try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }

  let sourceFile = root.appendingPathComponent("photo.jpg")
  try Data("x".utf8).write(to: sourceFile)
  let otherFile = URL(fileURLWithPath: "/tmp/other/clip.mov")

  let pane = PaneController(number: 1, saved: nil, initial: root)
  _ = pane.view
  defer { pane.teardown() }

  #expect(!pane.shouldAcceptDrop([sourceFile], into: root))
  #expect(!pane.shouldAcceptDrop([sub], into: sub))
  #expect(!pane.shouldAcceptDrop([sub], into: nested))
  #expect(pane.shouldAcceptDrop([sourceFile], into: sub))
  #expect(pane.shouldAcceptDrop([otherFile], into: root))
  #expect(!pane.shouldAcceptDrop([], into: root))

  // Grid drop target resolution highlights subfolder tiles and rejects dropping a folder into itself.
  pane.rows = [try FileEntry(url: sub), try FileEntry(url: sourceFile)]
  let subHit = pane.grid.resolveDropTarget?(IndexPath(item: 0, section: 0), [otherFile])
  #expect(subHit?.accepts == true)
  #expect(subHit?.destination?.standardizedFileURL.path == sub.standardizedFileURL.path)
  #expect(subHit?.highlight == IndexPath(item: 0, section: 0))

  let selfSubHit = pane.grid.resolveDropTarget?(IndexPath(item: 0, section: 0), [sub])
  #expect(selfSubHit?.accepts == false)
  #expect(selfSubHit?.highlight == nil)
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
  #expect(pane.closedTabs == [.folder(URL(fileURLWithPath: "/tmp")), .folder(URL(fileURLWithPath: "/var"))])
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

@Test @MainActor func breadcrumbTrailNavigatesLeftAndRightAndResetsOnBranchChange() {
  let root = URL(fileURLWithPath: "/")
  let users = URL(fileURLWithPath: "/Users")
  let home = URL(fileURLWithPath: "/Users/demo")
  let projects = URL(fileURLWithPath: "/Users/demo/日本語 space")
  let cove = URL(fileURLWithPath: "/Users/demo/日本語 space/cove")
  let sibling = URL(fileURLWithPath: "/Users/demo/other")

  #expect(BreadcrumbTrail.isAncestor(root, of: cove))
  #expect(BreadcrumbTrail.isAncestor(projects, of: cove))
  #expect(BreadcrumbTrail.isAncestor(cove, of: cove))
  #expect(!BreadcrumbTrail.isAncestor(sibling, of: cove))

  #expect(BreadcrumbTrail.nextSegment(from: root, along: cove)?.path == users.path)
  #expect(BreadcrumbTrail.nextSegment(from: users, along: cove)?.path == home.path)
  #expect(BreadcrumbTrail.nextSegment(from: home, along: cove)?.path == projects.path)
  #expect(BreadcrumbTrail.nextSegment(from: projects, along: cove)?.path == cove.path)
  #expect(BreadcrumbTrail.nextSegment(from: cove, along: cove) == nil)
  #expect(BreadcrumbTrail.nextSegment(from: sibling, along: cove) == nil)

  let pane = PaneController(number: 1, saved: nil, initial: cove)
  _ = pane.view
  defer { pane.teardown() }

  #expect(pane.canBreadcrumbLeft)
  #expect(!pane.canBreadcrumbRight)

  // Option+Left steps up while preserving the deeper breadcrumb trail.
  pane.breadcrumbLeft()
  #expect(pane.url.path == projects.path)
  #expect(pane.tabs[0].breadcrumbTrail.path == cove.path)
  #expect(pane.canBreadcrumbRight)

  pane.breadcrumbLeft()
  #expect(pane.url.path == home.path)
  #expect(pane.tabs[0].breadcrumbTrail.path == cove.path)

  // Option+Right steps back down one segment at a time along the trail.
  pane.breadcrumbRight()
  #expect(pane.url.path == projects.path)
  #expect(pane.canBreadcrumbRight)

  pane.breadcrumbRight()
  #expect(pane.url.path == cove.path)
  #expect(!pane.canBreadcrumbRight)

  // Stepping into a different branch resets the trail to the new branch.
  pane.breadcrumbLeft()
  pane.breadcrumbLeft()
  pane.navigate(sibling)
  #expect(pane.tabs[0].breadcrumbTrail.path == sibling.path)
  #expect(!pane.canBreadcrumbRight)
}

@Test @MainActor func breadcrumbControlStylesTrailInStandardModeAndUsesCurrentFolderInPopupMode() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("cove-bc-\(UUID().uuidString)", isDirectory: true)
  let child = root.appendingPathComponent("sub", isDirectory: true)
  let leaf = child.appendingPathComponent("leaf", isDirectory: true)
  try FileManager.default.createDirectory(at: leaf, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }

  let pane = PaneController(number: 1, saved: nil, initial: leaf)
  _ = pane.view
  defer { pane.teardown() }

  pane.breadcrumb.pathStyle = .standard
  pane.breadcrumbLeft()
  #expect(pane.url.path == child.standardizedFileURL.path)
  let standardPaths = pane.breadcrumb.pathItems.compactMap { $0.url?.standardizedFileURL.path }
  #expect(standardPaths.contains(child.standardizedFileURL.path))
  #expect(standardPaths.contains(leaf.standardizedFileURL.path))

  // Narrow popup mode must show the current folder rather than the deeper trail leaf.
  pane.breadcrumb.pathStyle = .popUp
  pane.updateBreadcrumb()
  #expect(pane.breadcrumb.url?.standardizedFileURL.path == child.standardizedFileURL.path)
}

@Test @MainActor func cmdLFocusPathKeepsFieldVisibleAndHandlesReinvokeSearchAndBlur() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("cove-cmdl-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }

  let pane = PaneController(number: 1, saved: nil, initial: root)
  let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 420),
    styleMask: [.titled, .resizable], backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  window.contentViewController = pane
  defer {
    pane.teardown()
    window.close()
  }
  window.makeFirstResponder(pane.fileView)

  // Calling focusPath (⌘L) must keep pathField visible and actively editing with all text selected.
  pane.focusPath()
  #expect(!pane.pathField.isHidden)
  #expect(pane.breadcrumb.isHidden)
  #expect(pane.search.isHidden)
  #expect(window.firstResponder is NSTextView)
  let editor = try #require(pane.pathField.currentEditor())
  #expect(editor.selectedRange == NSRange(location: 0, length: (root.standardizedFileURL.path as NSString).length))

  // Pressing ⌘L again while already editing resets to the current path without hiding pathField.
  editor.string = "/tmp/edited"
  pane.focusPath()
  #expect(!pane.pathField.isHidden)
  #expect(pane.pathField.stringValue == root.standardizedFileURL.path)
  #expect(pane.pathField.currentEditor()?.selectedRange.length == (root.standardizedFileURL.path as NSString).length)

  // Switching from search (⌘F) to path (⌘L) and back works without prematurely ending editing.
  pane.focusSearch()
  #expect(!pane.search.isHidden)
  #expect(pane.pathField.isHidden)
  #expect(pane.search.currentEditor() != nil)

  pane.focusPath()
  #expect(!pane.pathField.isHidden)
  #expect(pane.search.isHidden)
  #expect(pane.pathField.currentEditor() != nil)

  // Leaving pathField cleanly returns to breadcrumb mode.
  window.makeFirstResponder(pane.fileView)
  #expect(pane.pathField.isHidden)
  #expect(!pane.breadcrumb.isHidden)

  // Menu validation on BrowserWindowController blocks background destructive/navigation actions when not key window.
  let browser = BrowserWindowController(
    initial: root,
    operations: FileOperations(journalURL: root.appendingPathComponent("ops.jsonl")))
  browser.restoringWorkspace = true // Prevent any test write to user's live state.json.
  defer {
    browser.restoringWorkspace = true
    browser.panes.forEach { $0.teardown() }
    browser.window?.close()
  }
  #expect(browser.window?.isKeyWindow == false)
  for selector in [
    #selector(BrowserWindowController.trashSelectedImmediately(_:)),
    #selector(BrowserWindowController.breadcrumbLeft(_:)),
    #selector(BrowserWindowController.breadcrumbRight(_:)),
    #selector(BrowserWindowController.parentFolder(_:)),
    #selector(BrowserWindowController.duplicateSelected(_:)),
    #selector(BrowserWindowController.newFolder(_:)),
    #selector(BrowserWindowController.focusPath(_:)),
  ] {
    let item = NSMenuItem(title: "", action: selector, keyEquivalent: "")
    #expect(!browser.validateMenuItem(item))
  }
  // Collapsed pane cannot become active even if activate(_:) is invoked directly.
  browser.setPaneLayout(.single)
  browser.activate(browser.panes[1])
  #expect(browser.activeIndex == 0)
}
