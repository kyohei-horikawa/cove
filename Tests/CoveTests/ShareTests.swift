import AppKit
import CoveCore
import Foundation
import Testing
@testable import Cove

@Test @MainActor func shareResolverNormalizesURLsAndResolvesRealAirDropService() throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent("cove-share-\(UUID().uuidString)", isDirectory: true)
  let folder = root.appendingPathComponent("Photos", isDirectory: true)
  try fm.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: root) }

  let fileA = root.appendingPathComponent("a.txt")
  let fileB = folder.appendingPathComponent("b.jpg")
  try Data("hello".utf8).write(to: fileA)
  try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: fileB)
  let dangling = root.appendingPathComponent("dangling.txt")
  try fm.createSymbolicLink(atPath: dangling.path, withDestinationPath: "/nonexistent/cove-missing-target")
  let missing = root.appendingPathComponent("missing.txt")

  // Normalization filters non-file URLs, Trash URLs, and duplicates while preserving order.
  let webURL = try #require(URL(string: "https://example.com/photo.jpg"))
  let trashURL = DirectoryService.homeTrashURL().appendingPathComponent("trashed.txt")
  let unnormalizedA = URL(fileURLWithPath: root.path + "/./a.txt")
  let normalized = ShareServiceResolver.normalizedFileURLs(from: [webURL, fileA, unnormalizedA, trashURL, fileB])
  #expect(normalized == [
    URL(fileURLWithPath: fileA.standardizedFileURL.path),
    URL(fileURLWithPath: fileB.standardizedFileURL.path),
  ])
  #expect(ShareServiceResolver.normalizedFileURLs(from: [fileA], isShowingTrash: true).isEmpty)

  // Real macOS AirDrop service resolves for files, folders, and multiple items.
  let airDropSingle = try #require(ShareServiceResolver.airDropService(for: [fileA]))
  #expect(ShareServiceResolver.isAirDrop(airDropSingle))
  #expect(ShareServiceResolver.airDropService(for: [fileA, fileB]) != nil)
  #expect(ShareServiceResolver.airDropService(for: [folder]) != nil)
  #expect(ShareServiceResolver.canPerformAirDrop(for: [fileA, folder]))

  // Empty, missing, and dangling symlink targets are rejected by AirDrop.
  #expect(ShareServiceResolver.airDropService(for: []) == nil)
  #expect(ShareServiceResolver.airDropService(for: [missing]) == nil)
  #expect(ShareServiceResolver.airDropService(for: [dangling]) == nil)
  #expect(!ShareServiceResolver.canPerformAirDrop(for: [missing]))

  // Direct services list always places AirDrop first without calling deprecated APIs.
  let direct = ShareServiceResolver.directServices(for: [fileA])
  let first = try #require(direct.first)
  #expect(ShareServiceResolver.isAirDrop(first))
}

@Test @MainActor func shareResolverEnsuresAirDropInPickerServicesWithoutDuplication() throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent("cove-share-merge-\(UUID().uuidString)", isDirectory: true)
  try fm.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: root) }

  let sample = root.appendingPathComponent("sample.txt")
  try Data("data".utf8).write(to: sample)

  let airDrop = try #require(NSSharingService(named: .sendViaAirDrop))
  let custom = NSSharingService(title: "CustomShare", image: NSImage(), alternateImage: nil) {}

  // When proposed services omit AirDrop, AirDrop is prepended at index 0.
  let withPrepended = ShareServiceResolver.mergedPickerServices(proposed: [custom], for: [sample as NSURL])
  #expect(withPrepended.count == 2)
  #expect(ShareServiceResolver.isAirDrop(withPrepended[0]))
  #expect(withPrepended[1] === custom)

  // When proposed services already include AirDrop, it is not duplicated.
  let withoutDuplicate = ShareServiceResolver.mergedPickerServices(proposed: [custom, airDrop], for: [sample as NSURL])
  #expect(withoutDuplicate.count == 2)
  #expect(withoutDuplicate.filter { ShareServiceResolver.isAirDrop($0) }.count == 1)

  // Non-performable items leave proposed services untouched.
  let missing = root.appendingPathComponent("does-not-exist.txt")
  let untouched = ShareServiceResolver.mergedPickerServices(proposed: [custom], for: [missing as NSURL])
  #expect(untouched.count == 1)
  #expect(untouched[0] === custom)
}

@Test @MainActor func shareMenuBuilderPopulatesAirDropFirstAndHandlesEmptySelection() throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent("cove-share-menu-\(UUID().uuidString)", isDirectory: true)
  try fm.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: root) }

  let sample = root.appendingPathComponent("photo.jpg")
  try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: sample)

  let menu = NSMenu(title: L("共有"))
  ShareServiceResolver.populateShareMenu(
    menu,
    urls: [sample],
    target: nil,
    serviceAction: #selector(BrowserWindowController.performSharingServiceFromMenu(_:)),
    pickerAction: #selector(BrowserWindowController.shareSelected(_:)))

  let first = try #require(menu.items.first)
  let payload = try #require(first.representedObject as? ShareMenuActionPayload)
  #expect(ShareServiceResolver.isAirDrop(payload.service))
  #expect(payload.urls == [URL(fileURLWithPath: sample.standardizedFileURL.path)])
  #expect(first.action == #selector(BrowserWindowController.performSharingServiceFromMenu(_:)))
  #expect(first.image != nil)

  let last = try #require(menu.items.last)
  #expect(last.title == L("その他…"))
  #expect(last.action == #selector(BrowserWindowController.shareSelected(_:)))
  #expect(menu.items.contains { $0.isSeparatorItem })

  // Empty selection renders a disabled placeholder item.
  ShareServiceResolver.populateShareMenu(
    menu,
    urls: [],
    target: nil,
    serviceAction: #selector(BrowserWindowController.performSharingServiceFromMenu(_:)),
    pickerAction: #selector(BrowserWindowController.shareSelected(_:)))
  #expect(menu.items.count == 1)
  #expect(menu.items[0].title == L("項目を選択"))
  #expect(!menu.items[0].isEnabled)

  // If no direct services are available, "Other…" appears without a leading separator.
  ShareServiceResolver.populateShareMenu(
    menu,
    urls: [sample],
    target: nil,
    serviceAction: #selector(BrowserWindowController.performSharingServiceFromMenu(_:)),
    pickerAction: #selector(BrowserWindowController.shareSelected(_:)),
    serviceProvider: { _ in nil })
  #expect(menu.items.count == 1)
  #expect(!menu.items[0].isSeparatorItem)
  #expect(menu.items[0].title == L("その他…"))
}

@Test @MainActor func shareCoordinatorInvokesAirDropWithNSURLItemsAndHandlesCancellation() throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent("cove-share-coord-\(UUID().uuidString)", isDirectory: true)
  try fm.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: root) }

  let sample = root.appendingPathComponent("clip.mov")
  try Data("video".utf8).write(to: sample)

  let coordinator = ShareCoordinator(owner: nil)
  var capturedService: NSSharingService?
  var capturedItems: [NSURL] = []
  coordinator.onPerformService = { service, items in
    capturedService = service
    capturedItems = items
  }

  let started = coordinator.performAirDrop(for: [sample])
  #expect(started)
  let service = try #require(capturedService)
  #expect(ShareServiceResolver.isAirDrop(service))
  #expect(service.delegate === coordinator)
  #expect(capturedItems == [URL(fileURLWithPath: sample.standardizedFileURL.path) as NSURL])

  // User cancel errors are recognized so cancelling AirDrop never triggers an error alert.
  let userCancel = NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError)
  let otherError = NSError(domain: NSPOSIXErrorDomain, code: Int(EIO))
  #expect(ShareServiceResolver.isUserCancellation(userCancel))
  #expect(ShareServiceResolver.isUserCancellation(CancellationError()))
  #expect(!ShareServiceResolver.isUserCancellation(otherError))
}

extension SharedStoreTests {
  @Test @MainActor func browserToolbarContextMenuAndActionWireUpShareAndAirDrop() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("cove-share-browser-\(UUID().uuidString)", isDirectory: true)
    let parent = root.appendingPathComponent("Event", isDirectory: true)
    let child = parent.appendingPathComponent("shot.ARW")
    let standalone = root.appendingPathComponent("note.txt")
    try fm.createDirectory(at: parent, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    try Data("raw".utf8).write(to: child)
    try Data("hello".utf8).write(to: standalone)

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

    let pane = browser.activePane
    for _ in 0..<100 where pane.rows.map(\.name) != ["Event", "note.txt"] {
      try await Task.sleep(for: .milliseconds(15))
    }
    try #require(pane.rows.map(\.name) == ["Event", "note.txt"])

    // Toolbar exposes Share item and enables it only when shareable items are selected.
    let toolbar = try #require(browser.window?.toolbar)
    let shareToolbarItem = try #require(toolbar.items.first { $0.itemIdentifier.rawValue == "share" })
    pane.table.deselectAll(nil)
    #expect(!browser.validateToolbarItem(shareToolbarItem))

    // Select note.txt -> Share toolbar item enabled, context menu populates Share > AirDrop & direct AirDrop….
    pane.table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
    #expect(browser.validateToolbarItem(shareToolbarItem))
    #expect(browser.shareableSelectionURLs == [URL(fileURLWithPath: standalone.standardizedFileURL.path)])

    let contextMenu = try #require(pane.table.menu)
    let shareSubmenuItem = try #require(contextMenu.items.first { $0.title == L("共有") && $0.submenu != nil })
    let directAirDropItem = try #require(contextMenu.items.first {
      $0.action == #selector(BrowserWindowController.shareSelectedViaAirDrop(_:))
    })
    #expect(directAirDropItem.title == L("AirDropで共有…"))

    let shareSubmenu = try #require(shareSubmenuItem.submenu)
    shareSubmenu.delegate?.menuNeedsUpdate?(shareSubmenu)
    let airDropMenuItem = try #require(shareSubmenu.items.first)
    let payload = try #require(airDropMenuItem.representedObject as? ShareMenuActionPayload)
    #expect(ShareServiceResolver.isAirDrop(payload.service))
    #expect(payload.urls == [URL(fileURLWithPath: standalone.standardizedFileURL.path)])

    // Invoking the menu item routes through ShareCoordinator with sourceWindowForShareItems == browser.window.
    var performedService: NSSharingService?
    var performedURLs: [NSURL] = []
    browser.shareCoordinator.onPerformService = { service, items in
      performedService = service
      performedURLs = items
    }
    browser.performSharingServiceFromMenu(airDropMenuItem)
    #expect(performedService != nil && ShareServiceResolver.isAirDrop(performedService!))
    #expect(performedURLs == [URL(fileURLWithPath: standalone.standardizedFileURL.path) as NSURL])
    var scope: NSSharingService.SharingContentScope = .item
    let sourceWin = browser.shareCoordinator.sharingService(
      performedService!, sourceWindowForShareItems: performedURLs, sharingContentScope: &scope)
    #expect(sourceWin === browser.window)

    // Inline parent + child selection deduplicates to parent folder only.
    pane.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    #expect(pane.table.navigateDisclosure?(true) == true)
    for _ in 0..<100 where pane.rows.map(\.name) != ["Event", "shot.ARW", "note.txt"] {
      try await Task.sleep(for: .milliseconds(15))
    }
    pane.table.selectRowIndexes(IndexSet(integersIn: 0..<3), byExtendingSelection: false)
    #expect(browser.shareableSelectionURLs == [
      URL(fileURLWithPath: parent.standardizedFileURL.path),
      URL(fileURLWithPath: standalone.standardizedFileURL.path),
    ])

    // Trash view disables Share toolbar item and yields no shareable URLs.
    pane.openTrash()
    pane.rows = [try FileEntry(url: standalone)]
    pane.table.reloadData()
    pane.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    #expect(browser.shareableSelectionURLs.isEmpty)
    #expect(!browser.validateToolbarItem(shareToolbarItem))
  }
}
