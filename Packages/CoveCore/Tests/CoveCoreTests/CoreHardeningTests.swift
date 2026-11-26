import CoreServices
import Foundation
import Testing
@testable import CoveCore

@Test func directoryEventScopeHandlesPrivateDeletedPathsAndUnmount() {
  let scope = DirectoryEventScope(path: "/private/tmp/cove-watch-test")
  // Non-existent (deleted) file under /private/tmp must still match /tmp scope without disk stat.
  #expect(scope.affectsListing(
    eventPath: "/private/tmp/cove-watch-test/already-deleted.txt",
    flags: FSEventStreamEventFlags(kFSEventStreamEventFlagItemRemoved)))
  #expect(scope.affectsListing(
    eventPath: "/tmp/cove-watch-test/already-deleted.txt",
    flags: FSEventStreamEventFlags(kFSEventStreamEventFlagItemRemoved)))
  #expect(!scope.affectsListing(
    eventPath: "/private/tmp/cove-watch-test/sub/deep-deleted.txt",
    flags: FSEventStreamEventFlags(kFSEventStreamEventFlagItemRemoved)))
  #expect(scope.affectsListing(
    eventPath: "/Volumes/External",
    flags: FSEventStreamEventFlags(kFSEventStreamEventFlagUnmount)))
}

@Test func metadataFormattingAndSafetyResistOverflowSymlinksAndLeapDays() async throws {
  #expect(MetadataService.formatDecimal(NSNumber(value: 1e20)) != nil)
  #expect(MetadataService.formatDecimal(NSNumber(value: Double.infinity)) == nil)
  #expect(MetadataService.formatDecimal(NSNumber(value: Double.nan)) == nil)
  #expect(MetadataService.formatExposure(1e-20).hasSuffix(" s"))
  #expect(MetadataService.formatExposure(.infinity) == "0 s")
  #expect(MetadataService.formatExposure(.nan) == "0 s")

  let meta = PhotoMetadata(fields: [], captureDate: "2024:02:29 12:34:56")
  #expect(meta.formattedCaptureDate("yyyy-MM-dd") == "2024-02-29")
  #expect(meta.formattedCaptureDate("yyMMdd") == "240229")

  // Symlink pointing to a file must not be followed by MetadataService.
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("cove-meta-safe-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  let target = root.appendingPathComponent("real.txt")
  let link = root.appendingPathComponent("link.jpg")
  try Data("not-an-image".utf8).write(to: target)
  try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: target.path)

  let service = MetadataService()
  let linkMeta = try await service.metadata(at: link)
  #expect(linkMeta.captureDate == nil)
  #expect(try await service.thumbnailPNG(at: link, maxPixelSize: 128) == nil)
}

@Test func fileOperationsHandleSameNameNormalizationReadOnlyStagingAndUndoDirFlag() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("cove-ops-hard-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer {
    // Ensure cleanup even if a test assertion leaves read-only permissions.
    try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.appendingPathComponent("ro-dir").path)
    try? FileManager.default.removeItem(at: root)
  }

  let ops = FileOperations(journalURL: root.appendingPathComponent("ops.jsonl"))

  // Renaming a folder URL constructed with isDirectory: false to its own name must be a no-op, not a collision.
  let dir = root.appendingPathComponent("SameDir", isDirectory: true)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  let nonDirFlaggedURL = URL(fileURLWithPath: dir.path, isDirectory: false)
  let sameResult = try await ops.rename(nonDirFlaggedURL, to: "SameDir")
  #expect(sameResult.standardizedFileURL.path == dir.standardizedFileURL.path)

  // Folder rename undo reports isDirectory == true and restores cleanly.
  let renamedDir = try await ops.rename(dir, to: "RenamedDir")
  let outcome = try await ops.undoWithOutcome()
  #expect(outcome.isDirectory == true)
  #expect(outcome.previousURL?.standardizedFileURL.path == renamedDir.standardizedFileURL.path)
  #expect(outcome.revealedURL?.standardizedFileURL.path == dir.standardizedFileURL.path)

  // FileIntegrity.sha256 rejects symlinks without following them.
  let realFile = root.appendingPathComponent("data.bin")
  let symFile = root.appendingPathComponent("sym.bin")
  try Data("hello".utf8).write(to: realFile)
  try FileManager.default.createSymbolicLink(atPath: symFile.path, withDestinationPath: realFile.path)
  #expect(throws: CoveError.self) { _ = try FileIntegrity.sha256(at: symFile) }

  // Read-only directory copy cleans up any staging directory even if destination collides or copy runs cleanly.
  let roDir = root.appendingPathComponent("ro-dir", isDirectory: true)
  try FileManager.default.createDirectory(at: roDir, withIntermediateDirectories: true)
  try Data("x".utf8).write(to: roDir.appendingPathComponent("inside.txt"))
  try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: roDir.path)
  defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: roDir.path) }

  let cancelled = Task {
    try await Task.sleep(for: .milliseconds(1))
    try await ops.copy(roDir, to: root.appendingPathComponent("ro-copy"))
  }
  cancelled.cancel()
  _ = try? await cancelled.value
  let leftoverStaging = try FileManager.default.contentsOfDirectory(atPath: root.path)
    .filter { $0.hasPrefix(".cove-stage-") }
  #expect(leftoverStaging.isEmpty)
}

@Test func tagCatalogSanitizesCorruptionAvoidsOverflowAndMigratesSafely() async throws {
  let idA = UUID()
  let idB = UUID()
  let missingID = UUID()
  // Corrupt JSON: duplicate idA, cyclic parent, dangling parent, missing optional fields, relative & unnormalized paths.
  let corruptJSON = """
  {
    "tags": [
      {"id": "\(idA.uuidString)", "name": "Alpha", "parentID": "\(idB.uuidString)", "sortOrder": \(Int.max)},
      {"id": "\(idA.uuidString)", "name": "AlphaDup", "color": "red"},
      {"id": "\(idB.uuidString)", "name": "Beta", "color": "green", "parentID": "\(idA.uuidString)"}
    ],
    "assignments": {
      "/tmp/photo.jpg": ["\(idA.uuidString)", "\(missingID.uuidString)", "\(idA.uuidString)"],
      "/tmp/dir/": ["\(idB.uuidString)"],
      "relative/bad.jpg": ["\(idA.uuidString)"],
      "": ["\(idA.uuidString)"]
    }
  }
  """
  var catalog = try JSONDecoder().decode(TagCatalog.self, from: Data(corruptJSON.utf8))
  #expect(catalog.tags.count == 2)
  #expect(catalog.tags(for: "/tmp/photo.jpg").map(\.id) == [idA])
  #expect(catalog.tags(for: "/tmp/dir").map(\.id) == [idB])
  #expect(catalog.assignments["relative/bad.jpg"] == nil)
  #expect(catalog.assignments[""] == nil)
  // Cycle broken so both tags appear in flattenedRows.
  #expect(catalog.flattenedRows(respectingExpansion: false).count == 2)

  // Int.max sortOrder must not overflow when adding a sibling.
  let added = try catalog.createTag(name: "Gamma", color: .purple)
  #expect(catalog.tag(id: added.id) != nil)

  // Non-existent ID returns 0 on delete and empty subtree/paths/count.
  #expect(catalog.subtreeIDs(of: missingID).isEmpty)
  #expect(catalog.deleteTag(id: missingID) == 0)
  #expect(catalog.paths(matching: missingID).isEmpty)
  #expect(catalog.itemCount(for: missingID) == 0)
  #expect(catalog.selectionState(for: missingID, paths: ["/tmp/photo.jpg"]) == .none)

  // Root-to-subdir migration preserves leading slash cleanly.
  var rootCat = TagCatalog()
  let t = try rootCat.createTag(name: "Work", color: .orange)
  _ = rootCat.assign(tagID: t.id, to: ["/a.jpg", "/file", "/file/stale.jpg"])
  rootCat.migratePath(from: "/file", to: "/renamed", includeDescendants: false)
  #expect(rootCat.tags(for: "/renamed").map(\.id) == [t.id])
  #expect(rootCat.tags(for: "/file/stale.jpg").map(\.id) == [t.id])

  var slashCat = TagCatalog()
  let t2 = try slashCat.createTag(name: "Root", color: .blue)
  _ = slashCat.assign(tagID: t2.id, to: ["/a.jpg"])
  slashCat.migratePath(from: "/", to: "/mnt")
  #expect(slashCat.tags(for: "/mnt/a.jpg").map(\.id) == [t2.id])

  // taggedEntries deduplicates, rejects relative/empty paths, and sorts duplicate names deterministically by path.
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("cove-tag-dedup-\(UUID().uuidString)", isDirectory: true)
  let d1 = root.appendingPathComponent("day1", isDirectory: true)
  let d2 = root.appendingPathComponent("day2", isDirectory: true)
  try FileManager.default.createDirectory(at: d1, withIntermediateDirectories: true)
  try FileManager.default.createDirectory(at: d2, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  let f1 = d1.appendingPathComponent("same.jpg")
  let f2 = d2.appendingPathComponent("same.jpg")
  try Data("1".utf8).write(to: f1)
  try Data("2".utf8).write(to: f2)

  let service = DirectoryService()
  let snap = try await service.taggedEntries(forPaths: [f2.path, f1.path, f1.path + "/", "", "relative.jpg"])
  #expect(snap.entries.map(\.url.path) == [f1.standardizedFileURL.path, f2.standardizedFileURL.path])
  #expect(snap.missingPaths == ["", "relative.jpg"])
}

@Test func openLocationOpensDirectorySymlinksAndStatisticsRejectsFilesAndSymlinkSizeIsZero() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("cove-open-sym-\(UUID().uuidString)", isDirectory: true)
  let realDir = root.appendingPathComponent("real", isDirectory: true)
  try FileManager.default.createDirectory(at: realDir, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }

  let dirLink = root.appendingPathComponent("dir-link")
  try FileManager.default.createSymbolicLink(atPath: dirLink.path, withDestinationPath: realDir.path)
  let sample = realDir.appendingPathComponent("a.txt")
  try Data("1234567890".utf8).write(to: sample)

  let linkEntry = try FileEntry(url: dirLink)
  #expect(linkEntry.isSymbolicLink)
  #expect(linkEntry.size == 0)

  let service = DirectoryService()
  // Opening a directory symlink navigates into it; revealing selects the symlink in its parent.
  let opened = try await service.openLocations(for: [dirLink], revealing: false)
  #expect(opened == [OpenLocation(folder: URL(fileURLWithPath: dirLink.standardizedFileURL.path))])
  let revealed = try await service.openLocations(for: [dirLink], revealing: true)
  #expect(revealed == [OpenLocation(folder: URL(fileURLWithPath: root.standardizedFileURL.path), selection: [URL(fileURLWithPath: dirLink.standardizedFileURL.path)])])

  // Statistics refuses regular files cleanly.
  await #expect(throws: CoveError.self) { _ = try await service.statistics(at: sample) }
}
