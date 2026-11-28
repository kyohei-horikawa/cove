import AppKit
import CoveCore
import Foundation
import Testing
@testable import Cove

extension SharedStoreTests {
  @Test @MainActor func mainMenuTagShortcutsHaveNoCollisionsAndExposePickerAndQuickToggleSlots() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("cove-tag-shortcut-menu-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }

    let sample = root.appendingPathComponent("photo.jpg")
    try Data("jpg".utf8).write(to: sample)

    let originalTagStore = TagStore.shared
    let originalPresetStore = PresetStore.shared
    let originalRecent = StateStore.shared.state.recent
    let originalMainMenu = NSApp.mainMenu
    TagStore.shared = TagStore(fileURL: root.appendingPathComponent("tags.json"))
    PresetStore.shared = PresetStore(fileURL: root.appendingPathComponent("presets.json"))
    defer {
      TagStore.shared = originalTagStore
      PresetStore.shared = originalPresetStore
      StateStore.shared.state.recent = originalRecent
      NSApp.mainMenu = originalMainMenu
    }

    // Create 10 tags (including nested child) and 3 presets to exercise every numbered shortcut group.
    let parent = try TagStore.shared.createTag(name: "仕事", color: .orange)
    _ = try TagStore.shared.createTag(name: "進行中", color: .yellow, parentID: parent.id)
    for i in 3...10 {
      _ = try TagStore.shared.createTag(name: "タグ\(i)", color: TagColor.allCases[i % TagColor.allCases.count])
    }
    for i in 1...3 {
      _ = try PresetStore.shared.createPreset(name: "プリセット\(i)", layout: .single, folderPaths: [root.path])
    }

    let browser = BrowserWindowController(
      initial: root,
      operations: FileOperations(journalURL: root.appendingPathComponent("ops.jsonl")))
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
    for _ in 0..<100 where pane.rows.map(\.name) != ["photo.jpg"] {
      try await Task.sleep(for: .milliseconds(15))
    }
    pane.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)

    // Populate File > Tags submenu with selection active (using pane-bound delegate helper if window isn't key in headless test).
    let mainMenu = try #require(NSApp.mainMenu)
    let fileMenu = try #require(mainMenu.items.first { $0.submenu?.title == L("ファイル") }?.submenu)

    // Verify File > "タグを付ける…" uses ⌥⌘T and does not collide with ⌘T (New Tab) or ⌃⌘T (New Tag).
    let pickerMenuItem = try #require(fileMenu.items.first {
      $0.action == #selector(BrowserWindowController.showTagPicker(_:))
    })
    #expect(pickerMenuItem.title == L("タグを付ける…"))
    #expect(pickerMenuItem.keyEquivalent == "t")
    #expect(pickerMenuItem.keyEquivalentModifierMask == [.command, .option])

    let newTabItem = try #require(fileMenu.items.first { $0.action == #selector(BrowserWindowController.newTab(_:)) })
    #expect(newTabItem.keyEquivalent == "t")
    #expect(newTabItem.keyEquivalentModifierMask == .command)

    let newTagItem = try #require(fileMenu.items.first { $0.action == #selector(BrowserWindowController.newTag(_:)) })
    #expect(newTagItem.keyEquivalent == "t")
    #expect(newTagItem.keyEquivalentModifierMask == [.command, .control])

    // Populate File > Tags submenu with quick shortcuts enabled and verify ⌃⌘1..⌃⌘9 assignment.
    let fileTagSubmenu = try #require(browser.fileTagMenu)
    let populatedDelegate = TagAssignmentMenuDelegate(pane: pane, assignsQuickShortcuts: true)
    populatedDelegate.menuNeedsUpdate(fileTagSubmenu)

    let tagItems = fileTagSubmenu.items.filter {
      $0.action == #selector(BrowserWindowController.toggleTagOnSelection(_:))
    }
    let expectedRows = TagStore.shared.flattenedRows(respectingExpansion: false)
    #expect(tagItems.count == 10)
    #expect(tagItems.compactMap { $0.representedObject as? String } == expectedRows.map(\.tag.id.uuidString))
    for slot in 0..<9 {
      #expect(tagItems[slot].keyEquivalent == String(slot + 1))
      #expect(tagItems[slot].keyEquivalentModifierMask == [.command, .control])
    }
    #expect(tagItems[9].keyEquivalent.isEmpty)

    // Verify zero keyboard shortcut collisions across the entire main menu tree (including Presets & Tags).
    struct ShortcutKey: Hashable {
      let key: String
      let modifiers: UInt
    }
    var seen: [ShortcutKey: String] = [:]
    var duplicates: [String] = []
    func collectShortcuts(in menu: NSMenu, prefix: String) {
      for item in menu.items {
        if !item.keyEquivalent.isEmpty {
          let normMods = item.keyEquivalentModifierMask
            .intersection([.command, .option, .control, .shift]).rawValue
          let shortcut = ShortcutKey(key: item.keyEquivalent.lowercased(), modifiers: normMods)
          let label = "\(prefix) > \(item.title) (\(item.keyEquivalent))"
          if let existing = seen[shortcut] {
            duplicates.append("\(existing) <-> \(label)")
          } else {
            seen[shortcut] = label
          }
        }
        if let sub = item.submenu {
          collectShortcuts(in: sub, prefix: prefix.isEmpty ? sub.title : "\(prefix) > \(sub.title)")
        }
      }
    }
    collectShortcuts(in: mainMenu, prefix: "")
    #expect(duplicates.isEmpty, "Duplicate menu shortcuts found: \(duplicates)")

    // Verify right-click context menu includes "タグを付ける…" and Tags submenu without claiming global shortcuts.
    let contextMenu = try #require(pane.table.menu)
    let contextPickerItem = try #require(contextMenu.items.first {
      $0.action == #selector(BrowserWindowController.showTagPicker(_:))
    })
    #expect(contextPickerItem.title == L("タグを付ける…"))
    #expect(contextPickerItem.keyEquivalent.isEmpty)

    let contextTagSubmenu = try #require(contextMenu.items.first { $0.title == L("タグ") }?.submenu)
    contextTagSubmenu.delegate?.menuNeedsUpdate?(contextTagSubmenu)
    let contextTagItems = contextTagSubmenu.items.filter {
      $0.action == #selector(BrowserWindowController.toggleTagOnSelection(_:))
    }
    #expect(contextTagItems.count == 10)
    #expect(contextTagItems.allSatisfy { $0.keyEquivalent.isEmpty })
  }

  @Test @MainActor func tagPickerSearchesTogglesCreatesInlineAndClearsTagsWithKeyboardOnly() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("cove-tag-picker-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }

    let fileA = root.appendingPathComponent("DSC001.ARW")
    let fileB = root.appendingPathComponent("DSC002.ARW")
    try Data("a".utf8).write(to: fileA)
    try Data("b".utf8).write(to: fileB)

    let store = TagStore(fileURL: root.appendingPathComponent("tags.json"))
    let work = try store.createTag(name: "仕事", color: .orange)
    let progress = try store.createTag(name: "進行中", color: .yellow, parentID: work.id)
    let important = try store.createTag(name: "重要", color: .red)
    _ = store.assign(tagID: important.id, to: [fileA.path])

    let picker = TagPickerController(
      targetPaths: [fileA.path, fileB.path],
      targetSummary: L("%@件の項目を選択中", "2"),
      store: store)
    var statuses: [String] = []
    picker.onStatus = { statuses.append($0) }

    // Initial state: 3 tags (with quick slots 0..2 and mixed state on "重要") + createWithDialog + removeAll.
    #expect(picker.entries.count == 5)
    if case .tag(let r0, let s0, let q0) = picker.entries[0] {
      #expect(r0.tag.id == work.id)
      #expect(s0 == .none)
      #expect(q0 == 0)
    } else {
      Issue.record("Expected first entry to be '仕事'")
    }
    if case .tag(let r2, let s2, let q2) = picker.entries[2] {
      #expect(r2.tag.id == important.id)
      #expect(s2 == .mixed)
      #expect(q2 == 2)
    } else {
      Issue.record("Expected third entry to be '重要'")
    }
    #expect(picker.entries[3] == .createWithDialog)
    #expect(picker.entries[4] == .removeAll)

    // Activating mixed tag assigns it to all selected items; activating again removes it from all.
    picker.activateRow(2)
    #expect(store.selectionState(for: important.id, paths: [fileA.path, fileB.path]) == .all)
    picker.activateRow(2)
    #expect(store.selectionState(for: important.id, paths: [fileA.path, fileB.path]) == .none)

    // Quick slot toggle (⌃⌘1 -> slot 0 = "仕事") assigns to both items immediately.
    #expect(picker.toggleQuickSlot(0))
    #expect(store.selectionState(for: work.id, paths: [fileA.path, fileB.path]) == .all)

    // Searching filters tags by name/hierarchy and lets Return toggle matched child tag.
    picker.updateQuery("進行")
    guard case .tag(let matchedRow, _, _) = picker.entries.first else {
      Issue.record("Expected '進行中' to match query '進行'")
      return
    }
    #expect(matchedRow.tag.id == progress.id)
    picker.activateSelected()
    #expect(store.selectionState(for: progress.id, paths: [fileA.path, fileB.path]) == .all)

    // Typing a brand-new tag name offers inline creation at row 0 and assigns on Return.
    picker.updateQuery("旅行2026")
    #expect(picker.entries.count == 1)
    if case .createInline(let name, _) = picker.entries[0] {
      #expect(name == "旅行2026")
    } else {
      Issue.record("Expected inline creation entry for '旅行2026'")
    }
    picker.activateSelected()
    let created = try #require(store.catalog.tags.first { $0.name == "旅行2026" })
    #expect(store.selectionState(for: created.id, paths: [fileA.path, fileB.path]) == .all)
    // After creation, the picker refreshes and shows the new tag checked at row 0 instead of createInline.
    if case .tag(let createdRow, let createdState, _) = picker.entries.first {
      #expect(createdRow.tag.id == created.id)
      #expect(createdState == .all)
    } else {
      Issue.record("Expected newly created tag to appear selected and checked")
    }

    // Invalid tag names (containing '/') never offer inline creation.
    picker.updateQuery("bad/name")
    #expect(picker.entries.isEmpty)

    // Clearing search exposes "Remove All Tags" and removes all tags from both files.
    picker.updateQuery("")
    let removeAllIndex = try #require(picker.entries.firstIndex(of: .removeAll))
    picker.activateRow(removeAllIndex)
    #expect(store.tags(forPath: fileA.path).isEmpty)
    #expect(store.tags(forPath: fileB.path).isEmpty)
    #expect(!picker.entries.contains(.removeAll))
    #expect(!statuses.isEmpty)
  }

  @Test @MainActor func browserTagPickerAndQuickMenuToggleAssignTagsToSelectedFilesAndFolders() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("cove-tag-browser-\(UUID().uuidString)", isDirectory: true)
    let stateDir = root.appendingPathComponent("state", isDirectory: true)
    let contentDir = root.appendingPathComponent("content", isDirectory: true)
    let folder = contentDir.appendingPathComponent("Album", isDirectory: true)
    let file = contentDir.appendingPathComponent("frame.ARW")
    try fm.createDirectory(at: stateDir, withIntermediateDirectories: true)
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("raw".utf8).write(to: file)
    defer { try? fm.removeItem(at: root) }

    let originalTagStore = TagStore.shared
    let originalRecent = StateStore.shared.state.recent
    let originalMainMenu = NSApp.mainMenu
    TagStore.shared = TagStore(fileURL: stateDir.appendingPathComponent("tags.json"))
    defer {
      TagStore.shared = originalTagStore
      StateStore.shared.state.recent = originalRecent
      NSApp.mainMenu = originalMainMenu
    }

    let selectTag = try TagStore.shared.createTag(name: "セレクト", color: .blue)
    let favoriteTag = try TagStore.shared.createTag(name: "ベスト", color: .green)

    let browser = BrowserWindowController(
      initial: contentDir,
      operations: FileOperations(journalURL: stateDir.appendingPathComponent("ops.jsonl")))
    browser.restoringWorkspace = true
    defer {
      browser.restoringWorkspace = true
      browser.tagPicker?.close()
      browser.panes.forEach { $0.teardown() }
      browser.window?.close()
    }

    let delegate = AppDelegate()
    delegate.browser = browser
    delegate.makeMenu()

    let pane = browser.activePane
    for _ in 0..<100 where pane.rows.map(\.name) != ["Album", "frame.ARW"] {
      try await Task.sleep(for: .milliseconds(15))
    }
    try #require(pane.rows.map(\.name) == ["Album", "frame.ARW"])

    // With no selection, showTagPicker does not open a picker.
    pane.table.deselectAll(nil)
    browser.showTagPicker(nil)
    #expect(browser.tagPicker == nil)

    // Select both folder and file, open tag picker, and toggle tags.
    pane.table.selectRowIndexes(IndexSet(integersIn: 0..<2), byExtendingSelection: false)
    browser.showTagPicker(nil)
    let picker = try #require(browser.tagPicker)
    let pickerWindow = try #require(picker.window)
    #expect(picker.targetPaths.count == 2)

    // Press ⌃⌘1 directly on the picker panel -> toggles tag #1 ("セレクト") ON for both folder and file.
    let ctrlCmd1 = try #require(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [.command, .control], timestamp: 0,
      windowNumber: pickerWindow.windowNumber, context: nil, characters: "1",
      charactersIgnoringModifiers: "1", isARepeat: false, keyCode: 18))
    #expect(pickerWindow.performKeyEquivalent(with: ctrlCmd1))
    #expect(TagStore.shared.selectionState(for: selectTag.id, paths: [folder.path, file.path]) == .all)

    // Select tag #2 ("ベスト") and press ⌘↩ on the picker panel -> toggles tag #2 ON and closes picker.
    picker.table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
    let cmdReturn = try #require(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0,
      windowNumber: pickerWindow.windowNumber, context: nil, characters: "\r",
      charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
    #expect(pickerWindow.performKeyEquivalent(with: cmdReturn))
    #expect(TagStore.shared.selectionState(for: favoriteTag.id, paths: [folder.path, file.path]) == .all)
    #expect(browser.tagPicker == nil)

    // Re-open picker and verify ⌥⌘T dismisses it cleanly.
    browser.showTagPicker(nil)
    let reopened = try #require(browser.tagPicker)
    let reopenedWindow = try #require(reopened.window)
    let optCmdT = try #require(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [.command, .option], timestamp: 0,
      windowNumber: reopenedWindow.windowNumber, context: nil, characters: "t",
      charactersIgnoringModifiers: "t", isARepeat: false, keyCode: 17))
    #expect(reopenedWindow.performKeyEquivalent(with: optCmdT))
    #expect(browser.tagPicker == nil)

    // Direct quick menu item action toggles tag #1 OFF across both selected items.
    let quickItem = NSMenuItem(
      title: selectTag.name,
      action: #selector(BrowserWindowController.toggleTagOnSelection(_:)),
      keyEquivalent: "1")
    quickItem.keyEquivalentModifierMask = [.command, .control]
    quickItem.representedObject = selectTag.id.uuidString
    browser.toggleTagOnSelection(quickItem)
    #expect(TagStore.shared.selectionState(for: selectTag.id, paths: [folder.path, file.path]) == .none)

    // Verify NSApp.mainMenu.performKeyEquivalent dispatches ⌃⌘1 through the populated File > Tags submenu
    // and toggles tag #1 back ON for both the selected folder and file.
    let mainMenu = try #require(NSApp.mainMenu)
    let fileTagMenu = try #require(browser.fileTagMenu)
    let paneDelegate = TagAssignmentMenuDelegate(pane: pane, assignsQuickShortcuts: true)
    paneDelegate.menuNeedsUpdate(fileTagMenu)
    fileTagMenu.autoenablesItems = false
    for item in fileTagMenu.items where item.action != nil { item.isEnabled = true }

    let menuCtrlCmd1 = try #require(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [.command, .control], timestamp: 0,
      windowNumber: 0, context: nil, characters: "1",
      charactersIgnoringModifiers: "1", isARepeat: false, keyCode: 18))
    #expect(mainMenu.performKeyEquivalent(with: menuCtrlCmd1))
    #expect(TagStore.shared.selectionState(for: selectTag.id, paths: [folder.path, file.path]) == .all)

    // Verify ⌥⌘T via NSApp.mainMenu.performKeyEquivalent opens the Tag Picker when enabled.
    let fileMenu = try #require(mainMenu.items.first { $0.submenu?.title == L("ファイル") }?.submenu)
    fileMenu.autoenablesItems = false
    let pickerItem = try #require(fileMenu.items.first { $0.action == #selector(BrowserWindowController.showTagPicker(_:)) })
    pickerItem.isEnabled = true
    let menuOptCmdT = try #require(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [.command, .option], timestamp: 0,
      windowNumber: 0, context: nil, characters: "t",
      charactersIgnoringModifiers: "t", isARepeat: false, keyCode: 17))
    #expect(mainMenu.performKeyEquivalent(with: menuOptCmdT))
    #expect(browser.tagPicker != nil)
    browser.tagPicker?.close()
  }
}
