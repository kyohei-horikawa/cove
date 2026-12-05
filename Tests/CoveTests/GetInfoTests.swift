import AppKit
import CoveCore
import Foundation
import Testing
@testable import Cove

extension SharedStoreTests {
  @Test @MainActor func getInfoTargetsSidebarVolumeFolderAndCalculatesRecursiveFolderSize() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("cove-getinfo-\(UUID().uuidString)", isDirectory: true)
    let stateDir = root.appendingPathComponent("state", isDirectory: true)
    let dataDir = root.appendingPathComponent("data", isDirectory: true)
    let sub = dataDir.appendingPathComponent("sub", isDirectory: true)
    try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
    let photo = dataDir.appendingPathComponent("photo.jpg")
    let raw = sub.appendingPathComponent("DSC001.ARW")
    let symlinkLoop = sub.appendingPathComponent("loop")
    try Data(repeating: 0x41, count: 120).write(to: photo)
    try Data(repeating: 0x42, count: 380).write(to: raw)
    try FileManager.default.createSymbolicLink(atPath: symlinkLoop.path, withDestinationPath: dataDir.path)
    defer { try? FileManager.default.removeItem(at: root) }

    let originalTagStore = TagStore.shared
    let originalRecent = StateStore.shared.state.recent
    TagStore.shared = TagStore(fileURL: stateDir.appendingPathComponent("tags.json"))
    defer {
      TagStore.shared = originalTagStore
      StateStore.shared.state.recent = originalRecent
    }

    let browser = BrowserWindowController(
      initial: dataDir,
      operations: FileOperations(journalURL: stateDir.appendingPathComponent("ops.jsonl")))
    browser.restoringWorkspace = true
    defer {
      browser.restoringWorkspace = true
      browser.getInfoController?.close()
      browser.panes.forEach { $0.teardown() }
      browser.window?.close()
    }

    // 1. With no file selected in active pane, ⌘I targets active pane's current folder / volume root.
    let pane = browser.activePane
    pane.navigate(URL(fileURLWithPath: "/"))
    browser.window?.makeFirstResponder(pane.fileView)
    #expect(browser.getInfoTargets().urls.map(\.path) == ["/"])

    // 2. When sidebar is focused on a volume or folder row, ⌘I targets that sidebar row.
    browser.sidebar.rows = [
      .init(title: "Locations", symbol: "", url: nil),
      .init(title: "Macintosh HD", symbol: "internaldrive", url: URL(fileURLWithPath: "/")),
    ]
    browser.sidebar.table.reloadData()
    browser.sidebar.table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
    browser.window?.makeFirstResponder(browser.sidebar.table)
    #expect(browser.getInfoTargets().urls.map(\.path) == ["/"])

    // 3. In tag mode with empty selection, ⌘I has no folder/file target.
    let tag = try TagStore.shared.createTag(name: "Test", color: .blue)
    pane.openTag(tag.id)
    browser.window?.makeFirstResponder(pane.fileView)
    #expect(browser.getInfoTargets().urls.isEmpty)

    // 4. GetInfoModel loads root volume info asynchronously and formats copyable summary text.
    let model = GetInfoModel()
    model.load(urls: [URL(fileURLWithPath: "/")])
    for _ in 0..<100 {
      if case .single = model.content { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    guard case .single(let info) = model.content else {
      Issue.record("Expected .single volume info for /")
      return
    }
    #expect(info.isVolumeRoot)
    #expect(info.volume != nil)
    let summary = try #require(model.summaryTextForCopy())
    #expect(summary.contains(info.name))
    #expect(summary.contains("/"))

    // 5. GetInfoModel calculates recursive folder size, item counts, and extension breakdown without following symlink loops.
    model.load(urls: [dataDir])
    for _ in 0..<100 where model.folderStats == nil {
      try await Task.sleep(for: .milliseconds(10))
    }
    let stats = try #require(model.folderStats)
    #expect(stats.files == 2)
    #expect(stats.folders == 1)
    #expect(stats.symbolicLinks == 1)
    #expect(stats.bytes == 500)
    #expect(GetInfoModel.rankedExtensions(stats).first?.ext == "arw")
    let folderSummary = try #require(model.summaryTextForCopy())
    #expect(folderSummary.contains("500"))

    // 6. Multi-selection combining a folder and a file aggregates total bytes recursively.
    let entries = [try FileEntry(url: sub), try FileEntry(url: photo)]
    model.load(urls: entries.map(\.url), entries: entries)
    for _ in 0..<100 where model.folderStats == nil {
      try await Task.sleep(for: .milliseconds(10))
    }
    let multiStats = try #require(model.folderStats)
    #expect(multiStats.bytes == 500)
    #expect(multiStats.files == 2)
    #expect(multiStats.folders == 1)
    #expect(multiStats.symbolicLinks == 1)

    // 7. Formatting handles ExFAT (no purgeable) and APFS (with purgeable) clearly.
    let exfatVol = VolumeInfo(
      mountURL: URL(fileURLWithPath: "/Volumes/ExternalSSD"),
      name: "ExternalSSD", format: "ExFAT", fileSystemType: "exfat", deviceNode: "/dev/disk10s1",
      totalBytes: 2_048_379_060_224, availableBytes: 173_625_311_232,
      rawAvailableBytes: 173_625_311_232, purgeableBytes: 0, usedBytes: 1_874_753_748_992,
      isInternal: false, isRemovable: false, isEjectable: false, isReadOnly: false, isLocal: true,
      supportsCaseSensitiveNames: false, created: nil, modified: nil)
    #expect(GetInfoModel.formatAvailable(exfatVol).contains("173.63"))
    #expect(GetInfoModel.formatUsed(exfatVol).contains("1,874,753,748,992"))
    #expect(GetInfoModel.formatUsed(exfatVol).contains("1.87"))

    let apfsVol = VolumeInfo(
      mountURL: URL(fileURLWithPath: "/"),
      name: "Macintosh HD", format: "APFS", fileSystemType: "apfs", deviceNode: "/dev/disk3s1s1",
      totalBytes: 500_000_000_000, availableBytes: 55_000_000_000,
      rawAvailableBytes: 40_000_000_000, purgeableBytes: 15_000_000_000, usedBytes: 460_000_000_000,
      isInternal: true, isRemovable: false, isEjectable: false, isReadOnly: false, isLocal: true,
      supportsCaseSensitiveNames: false, created: nil, modified: nil)
    #expect(GetInfoModel.formatAvailable(apfsVol).contains("55"))
    #expect(GetInfoModel.formatAvailable(apfsVol).contains("15"))

    // 8. GetInfoWindowController closes cleanly on Esc (cancelOperation).
    let controller = GetInfoWindowController()
    controller.showWindow(nil)
    #expect(controller.window?.isVisible == true)
    controller.window?.cancelOperation(nil)
    #expect(controller.window?.isVisible == false)
  }
}
