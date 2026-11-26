import AppKit
import CoveCore
import Foundation
import Testing
@testable import Cove

@Suite(.serialized)
struct TagSystemTests {
@Test @MainActor func tagStorePersistsNestedTagsAndSidebarAcceptsTagDrops() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("cove-tag-store-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }

  let storeURL = root.appendingPathComponent("tags.json")
  let store = TagStore(fileURL: storeURL)
  let work = try store.createTag(name: "仕事", color: .orange)
  let progress = try store.createTag(name: "進行中", color: .yellow, parentID: work.id)
  let photo = root.appendingPathComponent("DSC001.ARW")
  try Data("raw".utf8).write(to: photo)
  #expect(store.assign(tagID: progress.id, to: [photo.path]) == 1)

  // Reloading from disk preserves hierarchy, expansion, and assignments.
  let reloaded = TagStore(fileURL: storeURL)
  #expect(reloaded.fullPathName(of: progress.id) == "仕事 / 進行中")
  #expect(reloaded.tags(forPath: photo.path).map(\.id) == [progress.id])
  #expect(reloaded.paths(matching: work.id) == [photo.standardizedFileURL.path])

  // Sidebar tag drop helper accepts file URLs dropped .on a tag row and rejects .above / non-tag rows.
  let sidebar = SidebarController()
  let rows = reloaded.flattenedRows(respectingExpansion: true)
  sidebar.rows = [
    .init(title: "Tags", symbol: "", url: nil, offersTagHeader: true),
    .init(title: work.name, symbol: "", url: nil, tagRow: rows[0]),
    .init(title: progress.name, symbol: "", url: nil, tagRow: rows[1]),
  ]
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  #expect(board.writeObjects([photo as NSURL]))

  let onParent = sidebar.tagDropTarget(pasteboard: board, sourceOperations: .copy, row: 1, operation: .on)
  #expect(onParent?.tag.id == work.id)
  #expect(onParent?.urls == [photo])
  #expect(sidebar.tagDropTarget(pasteboard: board, sourceOperations: .copy, row: 1, operation: .above) == nil)
  #expect(sidebar.tagDropTarget(pasteboard: board, sourceOperations: .copy, row: 0, operation: .on) == nil)
}

@Test @MainActor func paneOpensNestedTagAndNavigatesTagHierarchyWithOptionArrows() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("cove-tag-pane-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }

  let sample = root.appendingPathComponent("sample.jpg")
  try Data("jpg".utf8).write(to: sample)

  // Isolate TagStore in temp directory so live user Application Support is untouched.
  let originalStore = TagStore.shared
  TagStore.shared = TagStore(fileURL: root.appendingPathComponent("tags.json"))
  defer { TagStore.shared = originalStore }

  let parentTag = try TagStore.shared.createTag(name: "仕事", color: .orange)
  let childTag = try TagStore.shared.createTag(name: "進行中", color: .yellow, parentID: parentTag.id)
  _ = TagStore.shared.assign(tagID: childTag.id, to: [sample.path])

  let pane = PaneController(number: 1, saved: nil, initial: root)
  _ = pane.view
  defer { pane.teardown() }

  pane.openTag(childTag.id)
  #expect(pane.isShowingTag)
  #expect(pane.activeTagID == childTag.id)
  #expect(pane.canBreadcrumbLeft)
  #expect(!pane.canBreadcrumbRight)
  // Saved pane paths still persist a valid absolute folder path for WorkspaceSnapshot compatibility.
  #expect(pane.saved.paths.allSatisfy { $0.hasPrefix("/") })

  // Option+Left moves up to the parent tag; Option+Right steps back down to the child tag.
  pane.breadcrumbLeft()
  #expect(pane.activeTagID == parentTag.id)
  #expect(!pane.canBreadcrumbLeft)
  #expect(pane.canBreadcrumbRight)

  // Standard breadcrumb shows both parent and dimmed child tag.
  pane.breadcrumb.pathStyle = .standard
  pane.updateBreadcrumb()
  #expect(pane.breadcrumb.pathItems.count == 2)
  #expect(pane.breadcrumb.pathItems.map(\.title) == ["仕事", "進行中"])

  // PopUp breadcrumb shows the current tag chain ending at the active tag.
  pane.breadcrumb.pathStyle = .popUp
  pane.updateBreadcrumb()
  #expect(pane.breadcrumb.pathItems.map(\.title) == ["仕事"])

  pane.breadcrumbRight()
  #expect(pane.activeTagID == childTag.id)
  #expect(pane.breadcrumb.pathItems.map(\.title) == ["仕事", "進行中"])

  // Wait for async taggedEntries load to resolve sample.jpg.
  for _ in 0..<50 where pane.rows.isEmpty {
    try await Task.sleep(for: .milliseconds(10))
  }
  #expect(pane.rows.map(\.name) == ["sample.jpg"])

  // Renaming the active tag updates tabs/breadcrumb without flickering a full reload.
  let revisionBeforeRename = pane.revision
  try TagStore.shared.renameTag(id: childTag.id, to: "作業中")
  pane.handleTagsChanged()
  #expect(pane.tabDisplayTitle == "作業中")
  #expect(pane.revision == revisionBeforeRename)

  // Deleting childTag prunes it from inactive Tab 0 (falling back to surviving parentTag in history)
  // and strips it from Tab 1's Back history; deleting parentTag falls back to the last folder.
  pane.openInNewTab(root)
  pane.navigate(root.appendingPathComponent("sub", isDirectory: true))
  pane.openTag(childTag.id)
  pane.navigate(root)
  _ = TagStore.shared.deleteTag(id: childTag.id)
  pane.handleTagsChanged()
  #expect(pane.tabs[0].activeTagID == parentTag.id)
  #expect(!pane.tabs[1].history.contains(where: { $0 == .tag(childTag.id) }))

  _ = TagStore.shared.deleteTag(id: parentTag.id)
  pane.handleTagsChanged()
  #expect(!pane.tabs[0].isTag)
  #expect(pane.tabs[0].url.path == root.standardizedFileURL.path)

  // Closing and restoring a tag tab restores the tag itself, and tag mode disables paste & copyFolderPath.
  let keepTag = try TagStore.shared.createTag(name: "保存", color: .blue)
  pane.openTagInNewTab(keepTag.id)
  #expect(pane.isShowingTag)
  #expect(pane.table.canPaste?() == false)
  #expect(pane.grid.canPaste?() == false)
  let copyFolderItem = NSMenuItem(title: "Copy Folder", action: #selector(PaneController.copyFolderPath), keyEquivalent: "")
  #expect(!pane.validateMenuItem(copyFolderItem))

  pane.closeTab()
  #expect(pane.closedTabs.last == .tag(keepTag.id))
  pane.restoreTab()
  #expect(pane.activeTagID == keepTag.id)
}

@Test @MainActor func inspectorModelUpdatesTagCatalogAndSelectionStatesAndExpansionFlag() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("cove-tag-insp-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }

  let f1 = root.appendingPathComponent("a.jpg")
  let f2 = root.appendingPathComponent("b.jpg")
  try Data("1".utf8).write(to: f1)
  try Data("2".utf8).write(to: f2)

  let originalStore = TagStore.shared
  TagStore.shared = TagStore(fileURL: root.appendingPathComponent("tags.json"))
  defer { TagStore.shared = originalStore }

  final class FlagBox: @unchecked Sendable { var values: [Bool] = [] }
  let flags = FlagBox()
  let observer = NotificationCenter.default.addObserver(
    forName: TagStore.didChangeNotification, object: TagStore.shared, queue: nil
  ) { note in
    flags.values.append((note.userInfo?[TagStore.expansionOnlyKey] as? Bool) == true)
  }
  defer { NotificationCenter.default.removeObserver(observer) }

  let work = try TagStore.shared.createTag(name: "仕事", color: .orange)
  let child = try TagStore.shared.createTag(name: "進行中", color: .yellow, parentID: work.id)
  TagStore.shared.setExpanded(false, for: work.id)
  #expect(flags.values == [false, false, true])

  let e1 = try FileEntry(url: f1)
  let e2 = try FileEntry(url: f2)
  let model = InspectorModel()
  model.update([e1, e2])
  #expect(model.availableTagRows.count == 2)
  #expect(model.tagSelectionStates[child.id] == TagSelectionState.none)

  // Assigning to one of two selected files produces .mixed state.
  _ = TagStore.shared.assign(tagID: child.id, to: [f1.path])
  model.refresh()
  #expect(model.tagSelectionStates[child.id] == .mixed)
  #expect(model.assignedTags.map(\.id) == [child.id])

  // Creating a brand-new unrelated tag updates availableTagRows immediately on refresh.
  let fresh = try TagStore.shared.createTag(name: "重要", color: .blue)
  model.refresh()
  #expect(model.availableTagRows.map(\.tag.id).contains(fresh.id))
  #expect(model.tagFullNames[child.id] == "仕事 / 進行中")
}
}
