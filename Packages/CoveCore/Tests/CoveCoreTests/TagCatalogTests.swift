import Foundation
import Testing
@testable import CoveCore

@Test func tagCatalogSupportsArbitraryNestingCountsAndCyclePrevention() throws {
  var catalog = TagCatalog()
  let fav = try catalog.createTag(name: "お気に入り", color: .yellow)
  let work = try catalog.createTag(name: "仕事", color: .orange)
  let inProgress = try catalog.createTag(name: "進行中", color: .yellow, parentID: work.id)
  let review = try catalog.createTag(name: "レビュー", color: .green, parentID: work.id)
  let urgentReview = try catalog.createTag(name: "緊急", color: .red, parentID: review.id)
  let personal = try catalog.createTag(name: "個人", color: .purple)
  // Same name under a different parent is allowed.
  let personalProgress = try catalog.createTag(name: "進行中", color: .blue, parentID: personal.id)

  #expect(catalog.fullPathName(of: urgentReview.id) == "仕事 / レビュー / 緊急")
  #expect(catalog.fullPathName(of: personalProgress.id) == "個人 / 進行中")

  // Duplicate sibling name and invalid characters are rejected.
  #expect(throws: TagError.duplicateName("進行中")) {
    try catalog.createTag(name: "進行中", color: .blue, parentID: work.id)
  }
  for bad in ["", "   ", "a/b", "line\nbreak"] {
    #expect(throws: TagError.invalidName) {
      try catalog.createTag(name: bad, color: .gray)
    }
  }

  // Moving a tag under itself or any descendant is rejected to prevent cycles.
  #expect(!catalog.canMove(tagID: work.id, toParent: work.id))
  #expect(!catalog.canMove(tagID: work.id, toParent: urgentReview.id))
  #expect(throws: TagError.invalidParent) {
    try catalog.moveTag(id: work.id, toParent: urgentReview.id)
  }
  #expect(catalog.canMove(tagID: review.id, toParent: personal.id))

  // Assign paths and verify deduplicated subtree item counts.
  catalog.assign(tagID: inProgress.id, to: ["/tmp/a.jpg"])
  catalog.assign(tagID: review.id, to: ["/tmp/b.jpg"])
  catalog.assign(tagID: urgentReview.id, to: ["/tmp/b.jpg"]) // same item in sub-subtag counts once
  catalog.assign(tagID: fav.id, to: ["/tmp/a.jpg", "/tmp/b.jpg", "/tmp/c.jpg", "/tmp/d.jpg"])

  #expect(catalog.itemCount(for: fav.id) == 4)
  #expect(catalog.itemCount(for: work.id) == 2)
  #expect(catalog.itemCount(for: work.id, includeDescendants: false) == 0)
  #expect(catalog.itemCount(for: inProgress.id) == 1)
  #expect(catalog.itemCount(for: review.id) == 1)
  #expect(catalog.paths(matching: work.id) == ["/tmp/a.jpg", "/tmp/b.jpg"])

  // Mixed selection state.
  #expect(catalog.selectionState(for: inProgress.id, paths: ["/tmp/a.jpg", "/tmp/b.jpg"]) == .mixed)
  #expect(catalog.selectionState(for: fav.id, paths: ["/tmp/a.jpg", "/tmp/b.jpg"]) == .all)
  #expect(catalog.selectionState(for: personal.id, paths: ["/tmp/a.jpg"]) == .none)

  // Flattened tree respects expand/collapse.
  catalog.setExpanded(false, for: work.id)
  let collapsed = catalog.flattenedRows(respectingExpansion: true)
  #expect(collapsed.map(\.tag.name) == ["お気に入り", "仕事", "個人", "進行中"])
  catalog.setExpanded(true, for: work.id)
  catalog.setExpanded(true, for: review.id)
  let expanded = catalog.flattenedRows(respectingExpansion: true)
  #expect(expanded.map { "\($0.depth):\($0.tag.name)" } == [
    "0:お気に入り", "0:仕事", "1:進行中", "1:レビュー", "2:緊急", "0:個人", "1:進行中",
  ])

  // Path migration updates folder and descendant paths.
  catalog.assign(tagID: personal.id, to: ["/tmp/dir", "/tmp/dir/nested/photo.arw"])
  catalog.migratePath(from: "/tmp/dir", to: "/tmp/renamed-dir")
  #expect(catalog.paths(matching: personal.id) == ["/tmp/renamed-dir", "/tmp/renamed-dir/nested/photo.arw"])

  // Deleting a parent tag deletes its descendants and cleans assignments.
  let deletedCount = catalog.deleteTag(id: work.id)
  #expect(deletedCount == 4)
  #expect(catalog.tag(id: urgentReview.id) == nil)
  #expect(catalog.tags(for: "/tmp/a.jpg").map(\.id) == [fav.id])

  // JSON round-trip.
  let encoded = try JSONEncoder().encode(catalog)
  let decoded = try JSONDecoder().decode(TagCatalog.self, from: encoded)
  #expect(decoded == catalog)
}

@Test func directoryServiceResolvesTaggedEntriesAndReportsMissingPaths() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("cove-tag-entries-" + UUID().uuidString)
  let folder = root.appendingPathComponent("Sub", isDirectory: true)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }

  let file = root.appendingPathComponent("photo.jpg")
  try Data("img".utf8).write(to: file)
  let missing = root.appendingPathComponent("deleted.jpg")

  let snapshot = try await DirectoryService().taggedEntries(forPaths: [file.path, folder.path, missing.path])
  #expect(snapshot.entries.map(\.name) == ["Sub", "photo.jpg"])
  #expect(snapshot.missingPaths == [missing.path])
}

@Test func tagFilterMatchesSpecificTagsUntaggedAndCombinesWithKindAndSearch() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("cove-tag-filter-core-" + UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }

  let rawTagged = root.appendingPathComponent("DSC001.ARW")
  let jpgTagged = root.appendingPathComponent("DSC001.jpg")
  let rawUntagged = root.appendingPathComponent("DSC002.ARW")
  let noteUntagged = root.appendingPathComponent("notes.txt")
  for url in [rawTagged, jpgTagged, rawUntagged, noteUntagged] {
    try Data("x".utf8).write(to: url)
  }

  var catalog = TagCatalog()
  let work = try catalog.createTag(name: "仕事", color: .orange)
  let select = try catalog.createTag(name: "セレクト", color: .blue, parentID: work.id)
  let archive = try catalog.createTag(name: "アーカイブ", color: .gray)
  catalog.assign(tagID: select.id, to: [rawTagged.path, jpgTagged.path])

  // Storage value round-trip.
  #expect(TagFilter(storageValue: TagFilter.all.storageValue) == .all)
  #expect(TagFilter(storageValue: TagFilter.untagged.storageValue) == .untagged)
  #expect(TagFilter(storageValue: TagFilter.tag(select.id).storageValue) == .tag(select.id))
  #expect(TagFilter(storageValue: "invalid") == nil)
  #expect(TagFilter(storageValue: "tag:not-a-uuid") == nil)

  let service = DirectoryService()
  let entries = try await service.entries(at: root)

  // Parent tag matches child-tagged entries when includeSubtagItems is true, and none when false.
  let workMatcher = TagFilterMatcher(filter: .tag(work.id), catalog: catalog)
  #expect(try await service.filtered(in: entries, query: "", kind: .all, tag: workMatcher).map(\.name) == ["DSC001.ARW", "DSC001.jpg"])

  let directWorkMatcher = TagFilterMatcher(filter: .tag(work.id), catalog: catalog, includeDescendants: false)
  #expect(try await service.filtered(in: entries, query: "", kind: .all, tag: directWorkMatcher).isEmpty)

  // Combine tag filter with kind filter & search query.
  let selectMatcher = TagFilterMatcher(filter: .tag(select.id), catalog: catalog)
  #expect(try await service.filtered(in: entries, query: "", kind: .raw, tag: selectMatcher).map(\.name) == ["DSC001.ARW"])
  #expect(try await service.filtered(in: entries, query: "jpg", kind: .all, tag: selectMatcher).map(\.name) == ["DSC001.jpg"])

  // Untagged filter excludes tagged items and combines with kind & search.
  let untaggedMatcher = TagFilterMatcher(filter: .untagged, catalog: catalog)
  #expect(try await service.filtered(in: entries, query: "", kind: .all, tag: untaggedMatcher).map(\.name) == ["DSC002.ARW", "notes.txt"])
  #expect(try await service.filtered(in: entries, query: "", kind: .raw, tag: untaggedMatcher).map(\.name) == ["DSC002.ARW"])
  #expect(try await service.filtered(in: entries, query: "note", kind: .all, tag: untaggedMatcher).map(\.name) == ["notes.txt"])

  // Folder tag summary reports per-folder tag counts (including parent rollup) and untagged count.
  let summary = catalog.folderTagSummary(forNormalizedPaths: entries.map(\.url.path))
  #expect(summary.untaggedCount == 2)
  #expect(summary.countsByTagID[select.id] == 2)
  #expect(summary.countsByTagID[work.id] == 2)
  #expect(summary.countsByTagID[archive.id] == nil)

  // Custom untagged candidate paths exclude expanded parent containers from untagged count.
  let reduced = catalog.folderTagSummary(
    forNormalizedPaths: entries.map(\.url.path),
    untaggedCandidatePaths: [rawTagged.standardizedFileURL.path, rawUntagged.standardizedFileURL.path])
  #expect(reduced.untaggedCount == 1)
  #expect(reduced.countsByTagID[select.id] == 2)
}
