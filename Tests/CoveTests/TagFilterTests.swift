import AppKit
import CoveCore
import Foundation
import Testing
@testable import Cove

extension SharedStoreTests {
  @Test @MainActor func paneFiltersCurrentFolderBySpecificTagAndUntaggedInListAndTiles() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("cove-tag-filter-basic-\(UUID().uuidString)", isDirectory: true)
    let stateDir = root.appendingPathComponent("state", isDirectory: true)
    let folder = root.appendingPathComponent("Folder", isDirectory: true)
    let taggedSubfolder = folder.appendingPathComponent("Album", isDirectory: true)
    let untaggedSubfolder = folder.appendingPathComponent("Misc", isDirectory: true)
    try fm.createDirectory(at: stateDir, withIntermediateDirectories: true)
    try fm.createDirectory(at: taggedSubfolder, withIntermediateDirectories: true)
    try fm.createDirectory(at: untaggedSubfolder, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }

    let rawSelect = folder.appendingPathComponent("a_select.ARW")
    let jpgSelect = folder.appendingPathComponent("b_select.jpg")
    let rawUntagged = folder.appendingPathComponent("c_plain.ARW")
    let txtUntagged = folder.appendingPathComponent("d_note.txt")
    for file in [rawSelect, jpgSelect, rawUntagged, txtUntagged] {
      try Data("x".utf8).write(to: file)
    }

    let originalStore = TagStore.shared
    TagStore.shared = TagStore(fileURL: stateDir.appendingPathComponent("tags.json"))
    defer { TagStore.shared = originalStore }

    let work = try TagStore.shared.createTag(name: "仕事", color: .orange)
    let select = try TagStore.shared.createTag(name: "セレクト", color: .blue, parentID: work.id)
    let unused = try TagStore.shared.createTag(name: "未使用", color: .gray)
    _ = TagStore.shared.assign(tagID: select.id, to: [rawSelect.path, jpgSelect.path])
    _ = TagStore.shared.assign(tagID: work.id, to: [taggedSubfolder.path])

    let pane = PaneController(number: 1, saved: nil, initial: folder)
    pane.loadViewIfNeeded()
    defer { pane.teardown() }
    pane.reload()

    func waitForRows(_ expected: [String]) async throws {
      for _ in 0..<100 where pane.rows.map(\.name) != expected {
        try await Task.sleep(for: .milliseconds(10))
      }
      try #require(pane.rows.map(\.name) == expected)
    }

    let allNames = ["Album", "Misc", "a_select.ARW", "b_select.jpg", "c_plain.ARW", "d_note.txt"]
    try await waitForRows(allNames)

    // Filter by specific child tag -> only items with that tag in the current folder.
    pane.setTagFilter(.tag(select.id))
    try await waitForRows(["a_select.ARW", "b_select.jpg"])
    #expect(pane.tagFilterControl.titleOfSelectedItem == "セレクト")
    #expect(pane.tagFilterControl.contentTintColor == .controlAccentColor)

    // Filter by parent tag includes items tagged with its child tag.
    pane.setTagFilter(.tag(work.id))
    try await waitForRows(["Album", "a_select.ARW", "b_select.jpg"])

    // Filter by Untagged -> only items without any tag (including untagged collapsed folder).
    pane.setTagFilter(.untagged)
    try await waitForRows(["Misc", "c_plain.ARW", "d_note.txt"])
    #expect(pane.tagFilterControl.titleOfSelectedItem == L("タグなし項目"))

    // Combine Untagged + Kind filter (.raw).
    pane.setKindFilter(.raw)
    try await waitForRows(["c_plain.ARW"])

    // Switch to Tiles view -> both filters stay active and produce the same match.
    pane.setViewMode(.tiles)
    try await waitForRows(["c_plain.ARW"])
    pane.setKindFilter(.all)
    try await waitForRows(["Misc", "c_plain.ARW", "d_note.txt"])
    pane.setTagFilter(.tag(select.id))
    try await waitForRows(["a_select.ARW", "b_select.jpg"])

    // Combine with search query in Tiles view.
    pane.search.stringValue = "jpg"
    pane.applyFilter()
    try await waitForRows(["b_select.jpg"])

    // Unused tag shows empty overlay with Clear Filter button.
    pane.search.stringValue = ""
    pane.setTagFilter(.tag(unused.id))
    try await waitForRows([])
    #expect(!pane.emptyOverlay.isHidden)
    #expect(!pane.clearFilterButton.isHidden)

    // Clear Filter resets search, kindFilter, and tagFilter together.
    pane.setKindFilter(.raw)
    pane.clearFilters(nil)
    #expect(pane.tagFilter == .all)
    #expect(pane.kindFilter == .all)
    #expect(pane.search.stringValue.isEmpty)
    try await waitForRows(allNames)
  }

  @Test @MainActor func inlineExpandedFoldersApplySpecificTagAndUntaggedFiltersCleanly() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("cove-tag-filter-inline-\(UUID().uuidString)", isDirectory: true)
    let stateDir = root.appendingPathComponent("state", isDirectory: true)
    let contentDir = root.appendingPathComponent("Content", isDirectory: true)
    let photos = contentDir.appendingPathComponent("Photos", isDirectory: true)
    let setDir = photos.appendingPathComponent("Set", isDirectory: true)
    let allTaggedDir = contentDir.appendingPathComponent("AllTagged", isDirectory: true)
    let collapsedUntagged = contentDir.appendingPathComponent("Closed", isDirectory: true)
    try fm.createDirectory(at: stateDir, withIntermediateDirectories: true)
    try fm.createDirectory(at: setDir, withIntermediateDirectories: true)
    try fm.createDirectory(at: allTaggedDir, withIntermediateDirectories: true)
    try fm.createDirectory(at: collapsedUntagged, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }

    let rawTagged = setDir.appendingPathComponent("raw_tagged.ARW")
    let rawUntagged = setDir.appendingPathComponent("raw_untagged.ARW")
    let jpgUntagged = setDir.appendingPathComponent("jpg_untagged.jpg")
    let doneFile = allTaggedDir.appendingPathComponent("done.ARW")
    for file in [rawTagged, rawUntagged, jpgUntagged, doneFile] {
      try Data("x".utf8).write(to: file)
    }

    let originalStore = TagStore.shared
    TagStore.shared = TagStore(fileURL: stateDir.appendingPathComponent("tags.json"))
    defer { TagStore.shared = originalStore }

    let select = try TagStore.shared.createTag(name: "セレクト", color: .blue)
    let done = try TagStore.shared.createTag(name: "完了", color: .green)
    _ = TagStore.shared.assign(tagID: select.id, to: [rawTagged.path])
    _ = TagStore.shared.assign(tagID: done.id, to: [doneFile.path])

    let pane = PaneController(number: 1, saved: nil, initial: contentDir)
    pane.loadViewIfNeeded()
    defer { pane.teardown() }
    pane.reload()

    func waitForRows(_ expected: [String]) async throws {
      for _ in 0..<100 where pane.rows.map(\.name) != expected {
        try await Task.sleep(for: .milliseconds(10))
      }
      try #require(pane.rows.map(\.name) == expected)
    }

    // Expand AllTagged, Photos, and Photos/Set (leave Closed collapsed).
    try await waitForRows(["AllTagged", "Closed", "Photos"])
    pane.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    #expect(pane.table.navigateDisclosure?(true) == true)
    try await waitForRows(["AllTagged", "done.ARW", "Closed", "Photos"])

    pane.table.selectRowIndexes(IndexSet(integer: 3), byExtendingSelection: false)
    #expect(pane.table.navigateDisclosure?(true) == true)
    try await waitForRows(["AllTagged", "done.ARW", "Closed", "Photos", "Set"])

    pane.table.selectRowIndexes(IndexSet(integer: 4), byExtendingSelection: false)
    #expect(pane.table.navigateDisclosure?(true) == true)
    let fullTree = ["AllTagged", "done.ARW", "Closed", "Photos", "Set", "jpg_untagged.jpg", "raw_tagged.ARW", "raw_untagged.ARW"]
    try await waitForRows(fullTree)

    // Specific tag filter retains only matching nested item and its parent hierarchy.
    pane.setTagFilter(.tag(select.id))
    try await waitForRows(["Photos", "Set", "raw_tagged.ARW"])

    // Untagged filter drops expanded container AllTagged (which has no untagged children),
    // keeps collapsed untagged folder Closed, and shows Photos > Set with only its untagged files.
    pane.setTagFilter(.untagged)
    try await waitForRows(["Closed", "Photos", "Set", "jpg_untagged.jpg", "raw_untagged.ARW"])
    // Footer counts actual matching items (Closed + jpg_untagged.jpg + raw_untagged.ARW = 3), not expanded containers.
    #expect(pane.footer.stringValue.hasPrefix(L("%@ / %@項目", "3", "8")))

    // Untagged + RAW kind filter shows only untagged RAW files under expanded parent chain.
    pane.setKindFilter(.raw)
    try await waitForRows(["Photos", "Set", "raw_untagged.ARW"])
    #expect(pane.footer.stringValue.hasPrefix(L("%@ / %@項目", "1", "8")))

    // Untagged + Folders kind filter explicitly includes expanded untagged folders as matches.
    pane.setKindFilter(.folders)
    try await waitForRows(["AllTagged", "Closed", "Photos", "Set"])

    // Clearing both restores the expanded tree intact.
    pane.setKindFilter(.all)
    pane.setTagFilter(.all)
    try await waitForRows(fullTree)
  }

  @Test @MainActor func liveTagMutationsMenusAndCommandPaletteUpdateTagFilterImmediately() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("cove-tag-filter-live-\(UUID().uuidString)", isDirectory: true)
    let stateDir = root.appendingPathComponent("state", isDirectory: true)
    let folder = root.appendingPathComponent("Shoot", isDirectory: true)
    try fm.createDirectory(at: stateDir, withIntermediateDirectories: true)
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }

    let fileA = folder.appendingPathComponent("a.ARW")
    let fileB = folder.appendingPathComponent("b.ARW")
    let fileC = folder.appendingPathComponent("c.jpg")
    for file in [fileA, fileB, fileC] {
      try Data("x".utf8).write(to: file)
    }

    let originalTagStore = TagStore.shared
    let originalRecent = StateStore.shared.state.recent
    let originalMainMenu = NSApp.mainMenu
    TagStore.shared = TagStore(fileURL: stateDir.appendingPathComponent("tags.json"))
    defer {
      TagStore.shared = originalTagStore
      StateStore.shared.state.recent = originalRecent
      NSApp.mainMenu = originalMainMenu
    }

    let pick = try TagStore.shared.createTag(name: "採用", color: .blue)
    let hold = try TagStore.shared.createTag(name: "保留", color: .yellow)
    _ = TagStore.shared.assign(tagID: pick.id, to: [fileA.path])

    let browser = BrowserWindowController(
      initial: folder,
      operations: FileOperations(journalURL: stateDir.appendingPathComponent("ops.jsonl")))
    browser.restoringWorkspace = true
    defer {
      browser.restoringWorkspace = true
      browser.tagPicker?.close()
      browser.palette?.close()
      browser.panes.forEach { $0.teardown() }
      browser.window?.close()
    }

    let delegate = AppDelegate()
    delegate.browser = browser
    delegate.makeMenu()

    let pane = browser.activePane
    func waitForRows(_ expected: [String]) async throws {
      for _ in 0..<100 where pane.rows.map(\.name) != expected {
        try await Task.sleep(for: .milliseconds(15))
      }
      try #require(pane.rows.map(\.name) == expected)
    }

    try await waitForRows(["a.ARW", "b.ARW", "c.jpg"])

    // Verify View > Filter by Tag menu populates sections with per-folder counts and updates active pane filter.
    let viewTagMenu = try #require(browser.viewTagFilterMenu)
    viewTagMenu.delegate?.menuNeedsUpdate?(viewTagMenu)
    let untaggedMenuItem = try #require(viewTagMenu.items.first {
      ($0.representedObject as? String) == TagFilter.untagged.storageValue
    })
    #expect(untaggedMenuItem.title.contains("(2)"))
    let pickMenuItem = try #require(viewTagMenu.items.first {
      ($0.representedObject as? String) == TagFilter.tag(pick.id).storageValue
    })
    #expect(pickMenuItem.title.contains("採用"))
    #expect(pickMenuItem.title.contains("(1)"))
    let holdMenuItem = try #require(viewTagMenu.items.first {
      ($0.representedObject as? String) == TagFilter.tag(hold.id).storageValue
    })
    #expect(holdMenuItem.title == "保留")

    // Activate Untagged filter via View menu action.
    browser.setTagFilterFromMenu(untaggedMenuItem)
    try await waitForRows(["b.ARW", "c.jpg"])

    // Select b.ARW and assign "採用" via quick shortcut action -> b.ARW immediately leaves Untagged results!
    pane.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    _ = browser.toggleTagOnSelection(tagID: pick.id)
    try await waitForRows(["c.jpg"])

    // Switch to "採用" filter via pane popup menu -> shows a.ARW and b.ARW.
    let popupMenu = try #require(pane.tagFilterControl.menu)
    popupMenu.delegate?.menuNeedsUpdate?(popupMenu)
    let popupPick = try #require(popupMenu.items.first {
      ($0.representedObject as? String) == TagFilter.tag(pick.id).storageValue
    })
    pane.selectTagFilterFromMenuItem(popupPick)
    try await waitForRows(["a.ARW", "b.ARW"])

    // Remove "採用" from a.ARW via quick shortcut -> a.ARW immediately disappears from "採用" results!
    pane.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    _ = browser.toggleTagOnSelection(tagID: pick.id)
    try await waitForRows(["b.ARW"])

    // Re-assign "採用" to a.ARW directly (simulating picker / inspector / drop) -> a.ARW reappears immediately!
    _ = TagStore.shared.assign(tagID: pick.id, to: [fileA.path])
    try await waitForRows(["a.ARW", "b.ARW"])

    // Deleting the currently filtered tag resets the pane's tagFilter back to .all cleanly.
    _ = TagStore.shared.deleteTag(id: pick.id)
    try await waitForRows(["a.ARW", "b.ARW", "c.jpg"])
    #expect(pane.tagFilter == .all)
    #expect(pane.tagFilterControl.titleOfSelectedItem == L("すべてのタグ"))

    // Verify footer filter controls fit cleanly inside narrow and wide panes without overlap.
    let window = try #require(browser.window)
    for width in [CGFloat(1200), 1000] {
      window.setContentSize(NSSize(width: width, height: 640))
      pane.view.layoutSubtreeIfNeeded()
      let tagFrame = pane.view.convert(pane.tagFilterControl.bounds, from: pane.tagFilterControl)
      let kindFrame = pane.view.convert(pane.kindFilterControl.bounds, from: pane.kindFilterControl)
      #expect(tagFrame.width >= 78)
      #expect(kindFrame.width >= 72)
      #expect(tagFrame.maxX <= kindFrame.minX - 5)
    }

    // Verify Command Palette includes tag filter commands (clear, untagged, and per-tag filter) and executes them.
    browser.showCommandPalette(nil)
    let palette = try #require(browser.palette)
    let untaggedCmd = try #require(palette.entries.first { $0.title == L("タグなしだけ表示") })
    let clearCmd = try #require(palette.entries.first { $0.title == L("タグフィルターを解除") })
    let holdCmd = try #require(palette.entries.first { $0.title == L("タグで絞り込み：%@", hold.name) })
    palette.close()

    untaggedCmd.run()
    #expect(pane.tagFilter == .untagged)
    try await waitForRows(["a.ARW", "b.ARW", "c.jpg"])

    holdCmd.run()
    #expect(pane.tagFilter == .tag(hold.id))
    try await waitForRows([])

    clearCmd.run()
    #expect(pane.tagFilter == .all)
    try await waitForRows(["a.ARW", "b.ARW", "c.jpg"])
  }

  @Test @MainActor func untaggedFilterMovesSelectionAndFocusToNextItemInListAndTiles() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("cove-tag-filter-focus-\(UUID().uuidString)", isDirectory: true)
    let stateDir = root.appendingPathComponent("state", isDirectory: true)
    let folder = root.appendingPathComponent("Photos", isDirectory: true)
    try fm.createDirectory(at: stateDir, withIntermediateDirectories: true)
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }

    let names = (1...15).map { String(format: "img_%02d.jpg", $0) }
    for name in names {
      try Data("jpg".utf8).write(to: folder.appendingPathComponent(name))
    }

    let originalTagStore = TagStore.shared
    let originalRecent = StateStore.shared.state.recent
    let originalMainMenu = NSApp.mainMenu
    TagStore.shared = TagStore(fileURL: stateDir.appendingPathComponent("tags.json"))
    defer {
      TagStore.shared = originalTagStore
      StateStore.shared.state.recent = originalRecent
      NSApp.mainMenu = originalMainMenu
    }

    let pick = try TagStore.shared.createTag(name: "採用", color: .blue)

    let browser = BrowserWindowController(
      initial: folder,
      operations: FileOperations(journalURL: stateDir.appendingPathComponent("ops.jsonl")))
    browser.restoringWorkspace = true
    defer {
      browser.restoringWorkspace = true
      browser.tagPicker?.close()
      browser.palette?.close()
      browser.panes.forEach { $0.teardown() }
      browser.window?.close()
    }

    let window = try #require(browser.window)
    browser.inspectorItem.isCollapsed = false
    window.setContentSize(NSSize(width: 1200, height: 700))
    window.contentView?.layoutSubtreeIfNeeded()

    let delegate = AppDelegate()
    delegate.browser = browser
    delegate.makeMenu()

    let pane = browser.activePane
    func waitForRows(_ expected: [String]) async throws {
      for _ in 0..<120 where pane.rows.map(\.name) != expected {
        try await Task.sleep(for: .milliseconds(15))
      }
      try #require(pane.rows.map(\.name) == expected)
    }

    try await waitForRows(names)
    pane.setViewMode(.list)
    pane.setTagFilter(.untagged)
    try await waitForRows(names)

    // Select the 10th image (index 9 = img_10.jpg) and focus the table.
    pane.table.selectRowIndexes(IndexSet(integer: 9), byExtendingSelection: false)
    pane.scrollToRow(9)
    window.makeFirstResponder(pane.fileView)
    try #require(pane.selection.map(\.name) == ["img_10.jpg"])
    try #require(window.firstResponder === pane.table)

    // Trigger ⌃⌘1 via menu shortcut -> img_10.jpg leaves Untagged, img_11.jpg (new index 9) becomes selected with focus kept.
    let mainMenu = try #require(NSApp.mainMenu)
    let fileTagMenu = try #require(browser.fileTagMenu)
    let paneDelegate = TagAssignmentMenuDelegate(pane: pane, assignsQuickShortcuts: true)
    paneDelegate.menuNeedsUpdate(fileTagMenu)
    fileTagMenu.autoenablesItems = false
    for item in fileTagMenu.items where item.action != nil { item.isEnabled = true }

    let ctrlCmd1 = try #require(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [.command, .control], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: "1",
      charactersIgnoringModifiers: "1", isARepeat: false, keyCode: 18))
    #expect(mainMenu.performKeyEquivalent(with: ctrlCmd1))

    let expectedSelectedFooter = L(
      " ・ %@選択 ・ %@",
      "1",
      ByteCountFormatter.string(fromByteCount: 3, countStyle: .file))
    let afterListFirst = names.filter { $0 != "img_10.jpg" }
    try await waitForRows(afterListFirst)
    #expect(pane.table.selectedRow == 9)
    #expect(pane.table.selectedRowIndexes == IndexSet(integer: 9))
    #expect(pane.selection.map(\.name) == ["img_11.jpg"])
    #expect(window.firstResponder === pane.table)
    #expect(browser.inspectorModel.entry?.name == "img_11.jpg")
    #expect(pane.footer.stringValue.contains(expectedSelectedFooter))

    // Shift+Arrow Down extends from the new anchor (index 9 -> {9, 10}), proving anchor synchronization.
    let shiftDownArrow = try #require(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [.shift], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: String(UnicodeScalar(NSDownArrowFunctionKey)!),
      charactersIgnoringModifiers: String(UnicodeScalar(NSDownArrowFunctionKey)!), isARepeat: false, keyCode: 125))
    pane.table.keyDown(with: shiftDownArrow)
    #expect(pane.table.selectedRowIndexes == IndexSet([9, 10]))
    pane.table.selectRowIndexes(IndexSet(integer: 9), byExtendingSelection: false)

    // Arrow Down immediately continues from the new anchor (index 9 -> index 10 = img_12.jpg).
    let downArrow = try #require(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: String(UnicodeScalar(NSDownArrowFunctionKey)!),
      charactersIgnoringModifiers: String(UnicodeScalar(NSDownArrowFunctionKey)!), isARepeat: false, keyCode: 125))
    pane.table.keyDown(with: downArrow)
    #expect(pane.table.selectedRow == 10)
    #expect(pane.selection.map(\.name) == ["img_12.jpg"])

    // Tag via Tag Picker (⌥⌘T -> ⌘↩) on img_12.jpg -> moves selection to img_13.jpg (index 10) and restores focus to table.
    browser.showTagPicker(nil)
    let picker = try #require(browser.tagPicker)
    let pickerWindow = try #require(picker.window)
    picker.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    let cmdReturn = try #require(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0,
      windowNumber: pickerWindow.windowNumber, context: nil, characters: "\r",
      charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
    #expect(pickerWindow.performKeyEquivalent(with: cmdReturn))
    #expect(browser.tagPicker == nil)

    let afterListPicker = afterListFirst.filter { $0 != "img_12.jpg" }
    try await waitForRows(afterListPicker)
    #expect(pane.table.selectedRow == 10)
    #expect(pane.selection.map(\.name) == ["img_13.jpg"])
    #expect(window.firstResponder === pane.table)
    #expect(browser.inspectorModel.entry?.name == "img_13.jpg")

    // Switch to Tiles view and repeat: select 10th visible item (index 9 = img_11.jpg), tag it -> img_13.jpg moves into index 9.
    pane.setViewMode(.tiles)
    window.contentView?.layoutSubtreeIfNeeded()
    try await waitForRows(afterListPicker)
    pane.grid.applyProgrammaticSelection([9])
    pane.gridSelectionChanged()
    pane.scrollToRow(9)
    window.makeFirstResponder(pane.fileView)
    try #require(pane.selection.map(\.name) == ["img_11.jpg"])
    try #require(window.firstResponder === pane.grid)

    _ = browser.toggleTagOnSelection(tagID: pick.id)
    let afterTilesTag = afterListPicker.filter { $0 != "img_11.jpg" }
    try await waitForRows(afterTilesTag)
    #expect(pane.grid.selectionIndexPaths == [IndexPath(item: 9, section: 0)])
    #expect(pane.grid.selectionAnchorIndex == 9)
    #expect(pane.grid.item(at: IndexPath(item: 9, section: 0))?.isSelected == true)
    #expect(pane.selection.map(\.name) == ["img_13.jpg"])
    #expect(window.firstResponder === pane.grid)
    #expect(browser.inspectorModel.entry?.name == "img_13.jpg")
    #expect(pane.footer.stringValue.contains(expectedSelectedFooter))

    // Shift+Arrow Left extends from the new anchor (index 9 -> {8, 9}) in Tiles view.
    let shiftLeftArrow = try #require(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [.shift], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: String(UnicodeScalar(NSLeftArrowFunctionKey)!),
      charactersIgnoringModifiers: String(UnicodeScalar(NSLeftArrowFunctionKey)!), isARepeat: false, keyCode: 123))
    pane.grid.keyDown(with: shiftLeftArrow)
    #expect(pane.grid.selectionIndexPaths == [IndexPath(item: 8, section: 0), IndexPath(item: 9, section: 0)])
    pane.grid.applyProgrammaticSelection([9])
    pane.gridSelectionChanged()

    // Arrow Left immediately continues from index 9 -> index 8 (img_09.jpg) in Tiles view,
    // and Arrow Right moves back from index 8 -> index 9 (img_13.jpg).
    let leftArrow = try #require(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: String(UnicodeScalar(NSLeftArrowFunctionKey)!),
      charactersIgnoringModifiers: String(UnicodeScalar(NSLeftArrowFunctionKey)!), isARepeat: false, keyCode: 123))
    pane.grid.keyDown(with: leftArrow)
    #expect(pane.grid.selectionIndexPaths == [IndexPath(item: 8, section: 0)])
    #expect(pane.selection.map(\.name) == ["img_09.jpg"])

    let rightArrow = try #require(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: String(UnicodeScalar(NSRightArrowFunctionKey)!),
      charactersIgnoringModifiers: String(UnicodeScalar(NSRightArrowFunctionKey)!), isARepeat: false, keyCode: 124))
    pane.grid.keyDown(with: rightArrow)
    #expect(pane.grid.selectionIndexPaths == [IndexPath(item: 9, section: 0)])
    #expect(pane.selection.map(\.name) == ["img_13.jpg"])
  }

  @Test @MainActor func tagFilterHandlesLastItemAndEmptyResultWithoutCrashing() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("cove-tag-filter-tail-\(UUID().uuidString)", isDirectory: true)
    let stateDir = root.appendingPathComponent("state", isDirectory: true)
    let folder = root.appendingPathComponent("Tail", isDirectory: true)
    try fm.createDirectory(at: stateDir, withIntermediateDirectories: true)
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }

    let files = ["a.jpg", "b.jpg", "c.jpg"]
    for name in files {
      try Data("jpg".utf8).write(to: folder.appendingPathComponent(name))
    }

    let originalTagStore = TagStore.shared
    let originalRecent = StateStore.shared.state.recent
    TagStore.shared = TagStore(fileURL: stateDir.appendingPathComponent("tags.json"))
    defer {
      TagStore.shared = originalTagStore
      StateStore.shared.state.recent = originalRecent
    }

    let pick = try TagStore.shared.createTag(name: "採用", color: .green)

    let browser = BrowserWindowController(
      initial: folder,
      operations: FileOperations(journalURL: stateDir.appendingPathComponent("ops.jsonl")))
    browser.restoringWorkspace = true
    defer {
      browser.restoringWorkspace = true
      browser.panes.forEach { $0.teardown() }
      browser.window?.close()
    }

    let window = try #require(browser.window)
    browser.inspectorItem.isCollapsed = false
    window.setContentSize(NSSize(width: 1200, height: 700))
    window.contentView?.layoutSubtreeIfNeeded()

    let pane = browser.activePane
    func waitForRows(_ expected: [String]) async throws {
      for _ in 0..<120 where pane.rows.map(\.name) != expected {
        try await Task.sleep(for: .milliseconds(15))
      }
      try #require(pane.rows.map(\.name) == expected)
    }

    for mode in [BrowserViewMode.list, BrowserViewMode.tiles] {
      _ = TagStore.shared.removeAllTags(from: files.map { folder.appendingPathComponent($0).path })
      pane.setViewMode(mode)
      pane.setTagFilter(.untagged)
      try await waitForRows(["a.jpg", "b.jpg", "c.jpg"])

      // Select the last item (c.jpg, index 2) and tag it -> moves to new last item (b.jpg, index 1).
      if mode == .list {
        pane.table.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
      } else {
        pane.grid.applyProgrammaticSelection([2])
        pane.gridSelectionChanged()
      }
      window.makeFirstResponder(pane.fileView)
      _ = browser.toggleTagOnSelection(tagID: pick.id)
      try await waitForRows(["a.jpg", "b.jpg"])
      #expect(pane.selectedRowIndices == [1])
      #expect(pane.selection.map(\.name) == ["b.jpg"])
      #expect(window.firstResponder === pane.fileView)
      #expect(browser.inspectorModel.entry?.name == "b.jpg")

      // Tag b.jpg (new last item) -> moves to a.jpg (index 0).
      _ = browser.toggleTagOnSelection(tagID: pick.id)
      try await waitForRows(["a.jpg"])
      #expect(pane.selectedRowIndices == [0])
      #expect(pane.selection.map(\.name) == ["a.jpg"])
      #expect(window.firstResponder === pane.fileView)

      // Tag the final remaining item (a.jpg) -> empty list, empty selection, no crash.
      _ = browser.toggleTagOnSelection(tagID: pick.id)
      try await waitForRows([])
      #expect(pane.selection.isEmpty)
      #expect(pane.selectedRowIndices.isEmpty)
      #expect(browser.inspectorModel.entry == nil)
      #expect(!pane.emptyOverlay.isHidden)
      #expect(window.firstResponder === pane.fileView)
    }
  }

  @Test @MainActor func specificTagFilterUnassignMovesSelectionAndFocusToNextItem() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("cove-tag-filter-specific-\(UUID().uuidString)", isDirectory: true)
    let stateDir = root.appendingPathComponent("state", isDirectory: true)
    let folder = root.appendingPathComponent("Selects", isDirectory: true)
    try fm.createDirectory(at: stateDir, withIntermediateDirectories: true)
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }

    let names = (1...6).map { String(format: "shot_%02d.ARW", $0) }
    for name in names {
      try Data("raw".utf8).write(to: folder.appendingPathComponent(name))
    }

    let originalTagStore = TagStore.shared
    let originalRecent = StateStore.shared.state.recent
    TagStore.shared = TagStore(fileURL: stateDir.appendingPathComponent("tags.json"))
    defer {
      TagStore.shared = originalTagStore
      StateStore.shared.state.recent = originalRecent
    }

    let selectTag = try TagStore.shared.createTag(name: "セレクト", color: .orange)

    let browser = BrowserWindowController(
      initial: folder,
      operations: FileOperations(journalURL: stateDir.appendingPathComponent("ops.jsonl")))
    browser.restoringWorkspace = true
    defer {
      browser.restoringWorkspace = true
      browser.panes.forEach { $0.teardown() }
      browser.window?.close()
    }

    let window = try #require(browser.window)
    browser.inspectorItem.isCollapsed = false
    window.setContentSize(NSSize(width: 1200, height: 700))
    window.contentView?.layoutSubtreeIfNeeded()

    let pane = browser.activePane
    func waitForRows(_ expected: [String]) async throws {
      for _ in 0..<120 where pane.rows.map(\.name) != expected {
        try await Task.sleep(for: .milliseconds(15))
      }
      try #require(pane.rows.map(\.name) == expected)
    }

    for mode in [BrowserViewMode.list, BrowserViewMode.tiles] {
      _ = TagStore.shared.assign(tagID: selectTag.id, to: names.map { folder.appendingPathComponent($0).path })
      pane.setViewMode(mode)
      pane.setTagFilter(.tag(selectTag.id))
      try await waitForRows(names)

      // Select shot_03.ARW (index 2) and unassign the filtered tag -> shot_04.ARW moves into index 2 and stays focused.
      if mode == .list {
        pane.table.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
      } else {
        pane.grid.applyProgrammaticSelection([2])
        pane.gridSelectionChanged()
      }
      window.makeFirstResponder(pane.fileView)
      _ = browser.toggleTagOnSelection(tagID: selectTag.id)

      let afterMiddle = names.filter { $0 != "shot_03.ARW" }
      try await waitForRows(afterMiddle)
      #expect(pane.selectedRowIndices == [2])
      #expect(pane.selection.map(\.name) == ["shot_04.ARW"])
      #expect(window.firstResponder === pane.fileView)
      #expect(browser.inspectorModel.entry?.name == "shot_04.ARW")

      // Unassigning the last item (shot_06.ARW, index 4) moves selection to new last item (shot_05.ARW, index 3).
      if mode == .list {
        pane.table.selectRowIndexes(IndexSet(integer: 4), byExtendingSelection: false)
      } else {
        pane.grid.applyProgrammaticSelection([4])
        pane.gridSelectionChanged()
      }
      _ = browser.toggleTagOnSelection(tagID: selectTag.id)
      let afterTail = afterMiddle.filter { $0 != "shot_06.ARW" }
      try await waitForRows(afterTail)
      #expect(pane.selectedRowIndices == [3])
      #expect(pane.selection.map(\.name) == ["shot_05.ARW"])
      #expect(window.firstResponder === pane.fileView)
      #expect(browser.inspectorModel.entry?.name == "shot_05.ARW")
    }
  }

  @Test @MainActor func fallbackSelectionIndexHandlesMiddleTailMultiSelectAndEmpty() {
    let urls = (0..<15).map { URL(fileURLWithPath: "/tmp/img_\($0).jpg") }

    // Middle item (index 9) removed -> picks former index 10 at new index 9.
    let without9 = urls.enumerated().filter { $0.offset != 9 }.map(\.element)
    #expect(PaneController.fallbackSelectionIndex(previousRowURLs: urls, anchorIndex: 9, newRowURLs: without9) == 9)

    // Tail item (index 14) removed -> picks new tail (index 13).
    let without14 = Array(urls.dropLast())
    #expect(PaneController.fallbackSelectionIndex(previousRowURLs: urls, anchorIndex: 14, newRowURLs: without14) == 13)

    // Multi-selection (indices 8 and 9) removed -> picks former index 10 at new index 8.
    let without89 = urls.enumerated().filter { $0.offset != 8 && $0.offset != 9 }.map(\.element)
    #expect(PaneController.fallbackSelectionIndex(previousRowURLs: urls, anchorIndex: 8, newRowURLs: without89) == 8)

    // Tail multi-selection (indices 13 and 14) removed -> picks new tail (index 12).
    let without1314 = Array(urls.dropLast(2))
    #expect(PaneController.fallbackSelectionIndex(previousRowURLs: urls, anchorIndex: 13, newRowURLs: without1314) == 12)

    // All items removed -> nil (empty selection).
    #expect(PaneController.fallbackSelectionIndex(previousRowURLs: urls, anchorIndex: 9, newRowURLs: []) == nil)
  }
}
