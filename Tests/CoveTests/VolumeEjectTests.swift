import AppKit
import CoveCore
import Foundation
import Testing
@testable import Cove

extension SharedStoreTests {
  @Test @MainActor func sidebarRendersEjectButtonOnlyForEjectableVolumesAndGuardsRoot() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("cove-eject-ui-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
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

    let sidebar = browser.sidebar
    sidebar.rows = [
      SidebarController.Row(title: "Macintosh HD", symbol: "internaldrive", url: URL(fileURLWithPath: "/"), isEjectableVolume: false),
      SidebarController.Row(
        title: "ExternalSSD", symbol: "externaldrive", url: URL(fileURLWithPath: "/Volumes/ExternalSSD"),
        isEjectableVolume: true, volumeCapacity: (used: "1.2 TB", total: "2 TB")),
      SidebarController.Row(
        title: "Unknown Capacity", symbol: "externaldrive", url: URL(fileURLWithPath: "/Volumes/Unknown"),
        isEjectableVolume: true),
    ]
    sidebar.table.reloadData()

    // Root boot volume has NO trailing Eject button; external volume DOES have an Eject button.
    func allButtons(in view: NSView?) -> [NSButton] {
      guard let view else { return [] }
      return view.subviews.flatMap { subview in
        (subview is NSButton ? [subview as! NSButton] : []) + allButtons(in: subview)
      }
    }
    let col = sidebar.table.tableColumns.first
    let rootCell = sidebar.tableView(sidebar.table, viewFor: col, row: 0)
    let extCell = sidebar.tableView(sidebar.table, viewFor: col, row: 1)
    let rootButtons = allButtons(in: rootCell)
    let extButtons = allButtons(in: extCell)
    #expect(rootButtons.isEmpty)
    #expect(extButtons.count == 1)
    #expect(extButtons[0].isEnabled)

    let cell = try #require(extCell as? NSTableCellView)
    let title = try #require(cell.textField)
    let content = try #require(title.superview)
    let capacity = try #require(content.subviews.compactMap { $0 as? NSTextField }.last)
    let eject = try #require(extButtons.first)
    let accessibilityLabel = L("%@、使用済み %@、総容量 %@", "ExternalSSD", "1.2 TB", "2 TB")
    #expect(title.accessibilityLabel() == accessibilityLabel)
    #expect(eject.accessibilityLabel() == L("%@を取り出す", "ExternalSSD"))
    #expect(!capacity.isAccessibilityElement())

    let rowHost = NSView()
    cell.translatesAutoresizingMaskIntoConstraints = false
    rowHost.addSubview(cell)
    let widthConstraint = cell.widthAnchor.constraint(equalToConstant: 250)
    NSLayoutConstraint.activate([
      widthConstraint, cell.heightAnchor.constraint(equalToConstant: 32),
      cell.leadingAnchor.constraint(equalTo: rowHost.leadingAnchor),
      cell.topAnchor.constraint(equalTo: rowHost.topAnchor),
    ])
    for width: CGFloat in [250, 130, 60, 250] {
      widthConstraint.constant = width
      rowHost.layoutSubtreeIfNeeded()
      #expect(!eject.isHidden)
      #expect(eject.frame.maxX == width - 2)
      #expect(title.frame.maxX <= eject.frame.minX)
      #expect(title.accessibilityLabel() == accessibilityLabel)
      if width == 60 {
        #expect(capacity.isHidden)
      } else {
        #expect(!capacity.isHidden)
        #expect(capacity.stringValue == "1.2 TB / 2 TB")
        let neededWidth = ceil(max(capacity.fittingSize.width, capacity.cell?.cellSize.width ?? 0, capacity.intrinsicContentSize.width))
        #expect(capacity.frame.width >= neededWidth)
        #expect(capacity.frame.maxX <= content.bounds.maxX - 4)
        if width == 130 {
          #expect(capacity.frame.maxY <= title.frame.minY)
          #expect(capacity.frame.maxY <= eject.frame.minY)
        } else {
          #expect(capacity.frame.minX > title.frame.maxX)
          #expect(capacity.frame.maxX <= eject.frame.minX)
        }
      }
    }

    let unknownCell = try #require(sidebar.tableView(sidebar.table, viewFor: col, row: 2))
    #expect(unknownCell.subviews.compactMap { $0 as? NSTextField }.map(\.stringValue) == ["Unknown Capacity"])
    #expect(unknownCell.subviews.contains { $0 is NSButton })

    // Selecting the external volume row resolves it as the Eject target; selecting root returns nil.
    sidebar.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    #expect(sidebar.selectedEjectableVolume() == nil)
    sidebar.table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
    #expect(sidebar.selectedEjectableVolume()?.url.path == "/Volumes/ExternalSSD")
    #expect(sidebar.selectedEjectableVolume()?.name == "ExternalSSD")

    // Menu validation refuses when window is not key and guards root safely.
    let ejectItem = NSMenuItem(title: "", action: #selector(BrowserWindowController.ejectSelectedVolume(_:)), keyEquivalent: "e")
    #expect(!browser.validateMenuItem(ejectItem))
  }

  @Test @MainActor func sidebarNarrowVolumeCapacityPreservesTrailingBAndEject() throws {
    let sidebar = SidebarController()
    _ = sidebar.view
    func allButtons(in view: NSView?) -> [NSButton] {
      guard let view else { return [] }
      return view.subviews.flatMap { subview in
        (subview is NSButton ? [subview as! NSButton] : []) + allButtons(in: subview)
      }
    }
    let col = sidebar.table.tableColumns.first
    let narrowSamples: [(name: String, used: String, total: String)] = [
      ("ExternalArchive6TB", "3.33 TB", "6 TB"),
      ("PhotographyWorkSSD2TB", "503.87 GB", "2.05 TB"),
    ]
    for sample in narrowSamples {
      sidebar.rows = [
        SidebarController.Row(
          title: sample.name, symbol: "externaldrive", url: URL(fileURLWithPath: "/Volumes/\(sample.name)"),
          customToolTip: "\(sample.name)\n\(L("使用済み %@、総容量 %@", sample.used, sample.total))",
          isEjectableVolume: true, volumeCapacity: (used: sample.used, total: sample.total)),
      ]
      sidebar.table.reloadData()
      let sampleCell = try #require(sidebar.tableView(sidebar.table, viewFor: col, row: 0) as? NSTableCellView)
      let sampleTitle = try #require(sampleCell.textField)
      let sampleContent = try #require(sampleTitle.superview)
      let sampleCapacity = try #require(sampleContent.subviews.compactMap { $0 as? NSTextField }.last)
      let sampleEject = try #require(allButtons(in: sampleCell).first)
      let host = NSView()
      sampleCell.translatesAutoresizingMaskIntoConstraints = false
      host.addSubview(sampleCell)
      let sampleWidth = sampleCell.widthAnchor.constraint(equalToConstant: 138)
      NSLayoutConstraint.activate([
        sampleWidth, sampleCell.heightAnchor.constraint(equalToConstant: 32),
        sampleCell.leadingAnchor.constraint(equalTo: host.leadingAnchor),
        sampleCell.topAnchor.constraint(equalTo: host.topAnchor),
      ])
      for width: CGFloat in [240, 190, 170, 138, 128] {
        sampleWidth.constant = width
        host.layoutSubtreeIfNeeded()
        #expect(!sampleCapacity.isHidden)
        #expect(sampleCapacity.stringValue == "\(sample.used) / \(sample.total)")
        let requiredWidth = ceil(max(
          sampleCapacity.fittingSize.width,
          sampleCapacity.cell?.cellSize.width ?? 0,
          sampleCapacity.intrinsicContentSize.width))
        #expect(sampleCapacity.frame.width >= requiredWidth)
        #expect(sampleCapacity.frame.minX >= 0)
        #expect(sampleCapacity.frame.maxX <= sampleContent.bounds.maxX - 4)
        #expect(sampleTitle.lineBreakMode == .byTruncatingMiddle)
        #expect(sampleTitle.frame.maxX <= sampleEject.frame.minX - 4)
        #expect(!sampleEject.isHidden)
        #expect(sampleEject.isEnabled)
        #expect(sampleEject.frame.maxX == width - 2)
        if sampleCapacity.frame.maxY <= sampleTitle.frame.minY {
          #expect(sampleCapacity.frame.maxY <= sampleEject.frame.minY)
        } else {
          #expect(sampleCapacity.frame.maxX <= sampleEject.frame.minX - 4)
        }
      }
      #expect(sampleCell.toolTip?.contains(sample.used) == true)
      #expect(sampleCell.toolTip?.contains(sample.total) == true)
    }
  }

  @Test @MainActor func sidebarDisablesFloatingGroupRowsAndPreservesHeaderControls() throws {
    let originalRecent = StateStore.shared.state.recent
    defer { StateStore.shared.state.recent = originalRecent }
    StateStore.shared.state.recent = (1...6).map { "/tmp/cove-recent-\($0)" }

    let sidebar = SidebarController()
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 200, height: 180),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentViewController = sidebar
    window.setContentSize(NSSize(width: 200, height: 180))
    sidebar.refresh()
    window.layoutIfNeeded()
    sidebar.view.layoutSubtreeIfNeeded()
    defer { window.close() }

    // Floating group rows must be disabled so Shortcuts and other headers scroll with items instead of overlapping.
    #expect(!sidebar.table.floatsGroupRows)

    let groupIndices = sidebar.rows.indices.filter { sidebar.rows[$0].isGroup }
    #expect(groupIndices.count == 6)
    let col = sidebar.table.tableColumns.first
    for idx in groupIndices {
      #expect(sidebar.tableView(sidebar.table, isGroupRow: idx))
      #expect(!sidebar.tableView(sidebar.table, shouldSelectRow: idx))
      let view = try #require(sidebar.tableView(sidebar.table, viewFor: col, row: idx))
      let row = sidebar.rows[idx]
      let buttons = view.subviews.compactMap { $0 as? NSButton }
      if row.offersFavoriteAddition || row.offersPresetAddition {
        #expect(buttons.count == 1)
        #expect(buttons[0].action != nil)
      } else if row.offersTagHeader {
        #expect(buttons.count == 2)
        #expect(buttons.allSatisfy { $0.action != nil })
      }
    }

    // Scroll down until Trash is near the top of the clip view; row 0 (Shortcuts) must scroll out, not overlap Trash.
    let trashIdx = try #require(sidebar.rows.firstIndex(where: { $0.isTrash }))
    #expect(sidebar.tableView(sidebar.table, shouldSelectRow: trashIdx))
    let scroll = try #require(sidebar.table.enclosingScrollView)
    let trashRect = sidebar.table.rect(ofRow: trashIdx)
    scroll.contentView.scroll(to: NSPoint(x: 0, y: trashRect.minY))
    scroll.reflectScrolledClipView(scroll.contentView)
    window.layoutIfNeeded()
    sidebar.view.layoutSubtreeIfNeeded()

    let visibleRows = sidebar.table.rows(in: sidebar.table.visibleRect)
    #expect(NSLocationInRange(trashIdx, visibleRows))
    #expect(!NSLocationInRange(0, visibleRows))
    if let shortcutsRowView = sidebar.table.rowView(atRow: 0, makeIfNecessary: false) {
      #expect(!shortcutsRowView.isFloating)
      if let trashRowView = sidebar.table.rowView(atRow: trashIdx, makeIfNecessary: false) {
        #expect(!shortcutsRowView.frame.intersects(trashRowView.frame))
      }
    }
  }
}

extension SharedStoreTests {
  @Test @MainActor func interruptedListingResumesWatchingAfterFailedEject() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let pane = PaneController(number: 1, saved: nil, initial: folder)
    _ = pane.view
    defer { pane.teardown() }
    pane.reload()
    await pane.releaseVolumeHandles().value
    pane.reload(background: true)

    let item = folder.appendingPathComponent("after-release.txt")
    try Data().write(to: item)
    let deadline = ContinuousClock.now + .seconds(5)
    while !pane.rows.contains(where: { $0.url == item }) && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(50))
    }
    #expect(pane.rows.contains { $0.url == item })
  }

  @Test @MainActor func busyAlertFormatsDetectedAppsAndFallsBackWhenEmpty() {
    let fallback = VolumeEjectAlert.informativeText(for: [])
    #expect(fallback == L("このドライブは使用中です。ファイル操作の完了を待ち、開いている書類やこのドライブを使用するターミナルを閉じてから、もう一度取り出してください。"))

    let entries = [
      VolumeBusyEntry(appName: "プレビュー", processName: nil),
      VolumeBusyEntry(appName: "ターミナル", processName: "zsh"),
      VolumeBusyEntry(appName: nil, processName: "rsync"),
    ]
    let text = VolumeEjectAlert.informativeText(for: entries)
    #expect(text.contains(L("以下のアプリまたはプロセスがこのドライブを使用中です。終了または閉じてから、もう一度取り出してください。")))
    #expect(text.contains(L("・%@", "プレビュー")))
    #expect(text.contains(L("・%@", L("%@（%@）", "ターミナル", "zsh"))))
    #expect(text.contains(L("・%@", "rsync")))
    #expect(!text.contains("/"))

    let many = (1...7).map { VolumeBusyEntry(appName: "App \($0)", processName: nil) }
    let capped = VolumeEjectAlert.informativeText(for: many, maxDisplayed: 5)
    #expect(capped.contains(L("・%@", "App 1")))
    #expect(capped.contains(L("・%@", "App 5")))
    #expect(!capped.contains("App 6"))
    #expect(capped.contains(L("・ほか %@件", "2")))
  }

  @Test @MainActor func browserEjectShowsBusyProcessAndSucceedsOnRetry() async throws {
    let tmp = FileManager.default.temporaryDirectory
      .appendingPathComponent("cove-browser-eject-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    let dmgURL = tmp.appendingPathComponent("CoveBusyRetry.dmg")
    let mountURL = tmp.appendingPathComponent("mnt", isDirectory: true)
    try FileManager.default.createDirectory(at: mountURL, withIntermediateDirectories: true)

    func runTool(_ path: String, _ args: [String]) throws -> Int32 {
      let p = Process()
      p.executableURL = URL(fileURLWithPath: path)
      p.arguments = args
      p.standardOutput = Pipe()
      p.standardError = Pipe()
      try p.run()
      p.waitUntilExit()
      return p.terminationStatus
    }

    var holder: Process?
    let originalRecent = StateStore.shared.state.recent
    defer {
      StateStore.shared.state.recent = originalRecent
      if let holder, holder.isRunning {
        holder.terminate()
        holder.waitUntilExit()
      }
      _ = try? runTool("/usr/bin/hdiutil", ["detach", mountURL.path])
      try? FileManager.default.removeItem(at: tmp)
    }

    try #require(try runTool("/usr/bin/hdiutil", [
      "create", "-size", "2m", "-fs", "HFS+", "-volname", "CoveBusyRetry", dmgURL.path,
    ]) == 0)
    try #require(try runTool("/usr/bin/hdiutil", [
      "attach", "-mountpoint", mountURL.path, dmgURL.path,
    ]) == 0)

    let secretDoc = mountURL.appendingPathComponent("confidential-draft.txt")
    try Data("hold".utf8).write(to: secretDoc)

    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/sleep")
    p.arguments = ["30"]
    p.currentDirectoryURL = mountURL
    try p.run()
    holder = p
    try await Task.sleep(for: .milliseconds(150))

    let browser = BrowserWindowController(
      initial: mountURL,
      operations: FileOperations(journalURL: tmp.appendingPathComponent("ops.jsonl")))
    browser.restoringWorkspace = true
    defer {
      browser.restoringWorkspace = true
      browser.panes.forEach { $0.teardown() }
      browser.window?.close()
    }

    var alerts: [(title: String, message: String)] = []
    browser.onEjectBusyAlert = { title, message in
      alerts.append((title, message))
    }
    let sidebar = browser.sidebar
    let column = try #require(sidebar.table.tableColumns.first)
    func volumeRow() -> Int? {
      sidebar.rows.firstIndex { $0.isEjectableVolume && $0.url?.standardizedFileURL.path == mountURL.standardizedFileURL.path }
    }
    let sidebarDeadline = ContinuousClock.now + .seconds(5)
    while volumeRow() == nil && ContinuousClock.now < sidebarDeadline {
      try await Task.sleep(for: .milliseconds(25))
    }
    let row = try #require(volumeRow())
    let volumeName = sidebar.rows[row].title
    func descendants(of view: NSView) -> [NSView] {
      view.subviews + view.subviews.flatMap { descendants(of: $0) }
    }
    let idleCell = try #require(sidebar.tableView(sidebar.table, viewFor: column, row: row))
    let eject = try #require(descendants(of: idleCell).compactMap { $0 as? NSButton }.first)
    let contextAction = NSSelectorFromString("ejectVolumeMenuItem:")
    let contextItem = NSMenuItem(title: "", action: contextAction, keyEquivalent: "")
    contextItem.target = sidebar
    contextItem.representedObject = (mountURL, volumeName)
    #expect(sidebar.validateMenuItem(contextItem))
    func expectProgress() throws {
      let currentRow = try #require(volumeRow())
      let cell = try #require(sidebar.tableView(sidebar.table, viewFor: column, row: currentRow))
      let views = descendants(of: cell)
      let progress = try #require(views.compactMap { $0 as? NSProgressIndicator }.first)
      #expect(progress.style == .spinning)
      #expect(progress.isIndeterminate)
      #expect(progress.isAccessibilityElement())
      #expect(progress.accessibilityLabel() == L("「%@」を取り出しています…", volumeName))
      #expect(!views.contains { $0 is NSButton })
      #expect(!sidebar.validateMenuItem(contextItem))
    }
    var inspections = 0
    browser.inspectEjectBusyVolume = { url in
      inspections += 1
      try? await Task.sleep(for: .milliseconds(350))
      #expect(throws: Never.self) { try expectProgress() }
      return await VolumeBusyProcessInspector.inspect(
        volumeURL: url, timeout: .seconds(3), runningApps: VolumeEjectAlert.captureRunningApps())
    }

    // 1. First eject fails with busy and reports the holding process without leaking paths/filenames.
    eject.performClick(nil)
    try expectProgress()
    try #require(browser.ejectTargetVolume()?.url.standardizedFileURL.path == mountURL.standardizedFileURL.path)
    browser.ejectSelectedVolume(nil)
    _ = sidebar.perform(contextAction, with: contextItem)
    let alertDeadline = ContinuousClock.now + .seconds(10)
    while alerts.isEmpty && ContinuousClock.now < alertDeadline {
      try await Task.sleep(for: .milliseconds(50))
    }
    let firstAlert = try #require(alerts.first)
    #expect(inspections == 1)
    #expect(!browser.isEjectingVolume(mountURL))
    #expect(sidebar.validateMenuItem(contextItem))
    #expect(firstAlert.title == L("「%@」を取り出せませんでした", "CoveBusyRetry"))
    #expect(firstAlert.message.contains("sleep"))
    #expect(!firstAlert.message.contains("confidential-draft"))
    #expect(!firstAlert.message.contains("/"))
    #expect(browser.activePane.url.standardizedFileURL.path == mountURL.standardizedFileURL.path)

    // 2. Release the holder process and retry Eject; volume unmounts and pane moves to home.
    p.terminate()
    p.waitUntilExit()
    holder = nil
    try await Task.sleep(for: .milliseconds(200))

    browser.ejectVolume(at: mountURL, name: "CoveBusyRetry")
    let homePath = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
    let retryDeadline = ContinuousClock.now + .seconds(10)
    while (browser.isEjectingVolume(mountURL)
      || browser.activePane.url.standardizedFileURL.path != homePath)
      && ContinuousClock.now < retryDeadline
    {
      try await Task.sleep(for: .milliseconds(50))
    }
    #expect(alerts.count == 1)
    #expect(volumeRow() == nil)
    #expect(browser.activePane.url.standardizedFileURL.path == homePath)
    #expect(!FileManager.default.fileExists(atPath: secretDoc.path))
  }
}
