import AppKit
import CoveCore
import Foundation
import Testing
@testable import Cove

@Suite(.serialized)
struct PresetSystemTests {
  @Test @MainActor func presetStorePersistsAndAppliesLayoutAndFoldersAcrossPanes() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("cove-preset-\(UUID().uuidString)", isDirectory: true)
    let dirA = root.appendingPathComponent("RAW", isDirectory: true)
    let dirB = root.appendingPathComponent("Selected", isDirectory: true)
    let dirC = root.appendingPathComponent("Export", isDirectory: true)
    let dirD = root.appendingPathComponent("Archive", isDirectory: true)
    for d in [dirA, dirB, dirC, dirD] {
      try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    }
    defer { try? FileManager.default.removeItem(at: root) }

    let storeURL = root.appendingPathComponent("presets.json")
    let originalStore = PresetStore.shared
    let originalRecent = StateStore.shared.state.recent
    PresetStore.shared = PresetStore(fileURL: storeURL)
    defer {
      PresetStore.shared = originalStore
      StateStore.shared.state.recent = originalRecent
    }

    let twoPane = try PresetStore.shared.createPreset(
      name: "写真セレクト", layout: .columns, folderPaths: [dirA.path, dirB.path])
    let fourPane = try PresetStore.shared.createPreset(
      name: "4画面一括", layout: .grid, folderPaths: [dirA.path, dirB.path, dirC.path, dirD.path])

    // Reloading from disk preserves order, layouts, and normalized folder paths.
    let reloaded = PresetStore(fileURL: storeURL)
    #expect(reloaded.presets.map(\.id) == [twoPane.id, fourPane.id])
    #expect(reloaded.preset(id: fourPane.id)?.folderPaths == [dirA, dirB, dirC, dirD].map { $0.standardizedFileURL.path })

    // Applying presets updates layout and navigates every visible pane to its stored folder.
    let browser = BrowserWindowController(
      initial: root,
      operations: FileOperations(journalURL: root.appendingPathComponent("ops.jsonl")))
    browser.restoringWorkspace = true // Never write live state.json during unit tests.
    defer {
      browser.restoringWorkspace = true
      browser.panes.forEach { $0.teardown() }
      browser.window?.close()
    }

    browser.applyPreset(fourPane, openInNewTabs: false)
    #expect(browser.layout == .grid)
    #expect(browser.panes[0].url.standardizedFileURL.path == dirA.standardizedFileURL.path)
    #expect(browser.panes[1].url.standardizedFileURL.path == dirB.standardizedFileURL.path)
    #expect(browser.panes[2].url.standardizedFileURL.path == dirC.standardizedFileURL.path)
    #expect(browser.panes[3].url.standardizedFileURL.path == dirD.standardizedFileURL.path)

    // Opening a preset in new tabs preserves the prior tab while opening the preset folders in new tabs.
    browser.applyPreset(twoPane, openInNewTabs: true)
    #expect(browser.layout == .columns)
    #expect(browser.panes[0].tabs.count == 2)
    #expect(browser.panes[0].url.standardizedFileURL.path == dirA.standardizedFileURL.path)
    #expect(browser.panes[1].tabs.count == 2)
    #expect(browser.panes[1].url.standardizedFileURL.path == dirB.standardizedFileURL.path)

    // PresetMenuDelegate populates shortcuts ⌃⇧1..⌃⇧9 for saved presets.
    let menu = NSMenu(title: "Presets")
    browser.presetMenuDelegate.menuNeedsUpdate(menu)
    let presetItems = menu.items.filter { $0.action == #selector(BrowserWindowController.openPresetFromMenu(_:)) }
    #expect(presetItems.count == 2)
    #expect(presetItems[0].keyEquivalent == "1")
    #expect(presetItems[0].keyEquivalentModifierMask == [.control, .shift])
    #expect(presetItems[1].keyEquivalent == "2")

    // Sidebar lists the preset section and preset rows cleanly.
    browser.sidebar.refresh()
    let sidebarPresets = browser.sidebar.rows.compactMap(\.preset)
    #expect(sidebarPresets.map(\.id) == [twoPane.id, fourPane.id])
  }

  @Test @MainActor func presetEditorSizesForFourPanesAndAvoidsEnglishTruncationAndNameCollisions() {
    let originalLanguage = StateStore.shared.state.language
    StateStore.shared.state.language = AppLanguage.english.rawValue
    defer { StateStore.shared.state.language = originalLanguage }

    let editor = PresetEditorView(
      initialName: "Test",
      initialLayout: .single,
      initialPaths: ["/tmp", "/usr", "/var", "/"],
      currentSnapshot: (.grid, ["/tmp", "/usr", "/var", "/"]))

    #expect(editor.rowViews[0].isHidden == false)
    #expect(editor.rowViews[3].isHidden == true)

    // Switching from 1 pane to 4 panes inside an already-sized alert accessory must not clip row 4.
    editor.selectLayout(.grid)
    editor.layoutSubtreeIfNeeded()
    #expect(editor.rowViews[3].isHidden == false)
    let row4InEditor = editor.convert(editor.rowViews[3].bounds, from: editor.rowViews[3])
    #expect(row4InEditor.minY >= -0.5)
    #expect(row4InEditor.maxY <= editor.bounds.height + 0.5)
    #expect(row4InEditor.height >= 18)

    // English labels ("Pane 4 (Bottom Right)") and "Choose…" buttons fit within their widths.
    let label4 = editor.slotLabels[3]
    #expect(label4.intrinsicContentSize.width <= label4.frame.width + 0.5)
    let choose0 = editor.chooseButtons[0]
    #expect(choose0.intrinsicContentSize.width <= choose0.frame.width + 0.5)

    // Suggested preset name avoids case-insensitive duplicates cleanly.
    #expect(
      BrowserWindowController.nextAvailablePresetName(
        base: "RAW / Selected", existingNames: ["raw / selected", "RAW / Selected 2"]) == "RAW / Selected 3")
  }
}
