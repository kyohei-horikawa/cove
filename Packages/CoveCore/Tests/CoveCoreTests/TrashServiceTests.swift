import Foundation
import Testing
@testable import CoveCore

@Test func trashServiceCombinesDirectoriesDetectsPermissionErrorsAndGuardsTrashPaths() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("cove-trash-\(UUID().uuidString)", isDirectory: true)
  let homeTrash = root.appendingPathComponent(".Trash", isDirectory: true)
  let vol = root.appendingPathComponent("ExtVol", isDirectory: true)
  let volTrash = vol.appendingPathComponent(".Trashes/501", isDirectory: true)
  let restricted = root.appendingPathComponent("RestrictedTrash", isDirectory: true)
  try FileManager.default.createDirectory(at: homeTrash, withIntermediateDirectories: true)
  try FileManager.default.createDirectory(at: volTrash, withIntermediateDirectories: true)
  try FileManager.default.createDirectory(at: restricted, withIntermediateDirectories: true)
  defer {
    _ = restricted.withUnsafeFileSystemRepresentation { p in p.map { chmod($0, 0o700) } ?? -1 }
    try? FileManager.default.removeItem(at: root)
  }

  let fileA = homeTrash.appendingPathComponent("old-note.txt")
  let fileB = volTrash.appendingPathComponent("DSC001.ARW")
  let hiddenUserFile = homeTrash.appendingPathComponent(".env")
  let dsStore = homeTrash.appendingPathComponent(".DS_Store")
  try Data("a".utf8).write(to: fileA)
  try Data("b".utf8).write(to: fileB)
  try Data("h".utf8).write(to: hiddenUserFile)
  try Data("ds".utf8).write(to: dsStore)

  // trashDirectories collects primary home Trash plus mounted external volume .Trashes/<uid>.
  let dirs = DirectoryService.trashDirectories(homeTrash: homeTrash, mountedVolumes: [URL(fileURLWithPath: "/"), vol], uid: 501)
  #expect(dirs.map(\.path) == [homeTrash.standardizedFileURL.path, volTrash.standardizedFileURL.path])

  // trashEntries combines items across all Trash directories cleanly.
  let service = DirectoryService()
  let combined = try await service.trashEntries(in: dirs, includingHidden: false)
  #expect(!combined.permissionDenied)
  #expect(combined.inaccessibleDirectories.isEmpty)
  #expect(combined.entries.map(\.name) == ["DSC001.ARW", "old-note.txt"])

  // Real user hidden files appear when includingHidden is true, while Finder's .DS_Store is excluded.
  let withHidden = try await service.trashEntries(in: dirs, includingHidden: true)
  #expect(withHidden.entries.map(\.name) == [".env", "DSC001.ARW", "old-note.txt"])

  // Permission-denied Trash directory sets permissionDenied when no directory is readable.
  _ = restricted.withUnsafeFileSystemRepresentation { p in p.map { chmod($0, 0o000) } ?? -1 }
  let denied = try await service.trashEntries(in: [restricted], includingHidden: false)
  #expect(denied.permissionDenied)
  #expect(denied.entries.isEmpty)
  #expect(denied.inaccessibleDirectories.count == 1)

  // Partial access reports readable items while counting inaccessible volume directories.
  let partial = try await service.trashEntries(in: [homeTrash, restricted], includingHidden: false)
  #expect(!partial.permissionDenied)
  #expect(partial.entries.map(\.name) == ["old-note.txt"])
  #expect(partial.inaccessibleDirectories.count == 1)

  // Path detection recognizes ~/.Trash and /.Trashes/ items accurately.
  #expect(DirectoryService.isPathInTrash(fileA, homeTrash: homeTrash))
  #expect(DirectoryService.isPathInTrash(homeTrash, homeTrash: homeTrash))
  #expect(DirectoryService.isPathInTrash(fileB, homeTrash: homeTrash))
  #expect(!DirectoryService.isPathInTrash(root.appendingPathComponent("normal.jpg"), homeTrash: homeTrash))
}

@Test func fileOperationsEmptyTrashDeletesOnlyInsideTrashPreservesSymlinkTargetsAndRefusesNonTrash() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("cove-empty-trash-\(UUID().uuidString)", isDirectory: true)
  let homeTrash = root.appendingPathComponent(".Trash", isDirectory: true)
  let outsideDir = root.appendingPathComponent("ImportantPhotos", isDirectory: true)
  let outsideFile = outsideDir.appendingPathComponent("keep.arw")
  let trashedSubdir = homeTrash.appendingPathComponent("ReadOnlyFolder", isDirectory: true)
  let journal = root.appendingPathComponent("ops.jsonl")
  try FileManager.default.createDirectory(at: trashedSubdir, withIntermediateDirectories: true)
  try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
  try Data("precious".utf8).write(to: outsideFile)
  try Data("trash-file".utf8).write(to: homeTrash.appendingPathComponent("discard.txt"))
  try Data("nested".utf8).write(to: trashedSubdir.appendingPathComponent("inner.txt"))
  let linkToOutside = homeTrash.appendingPathComponent("link-to-photos")
  try FileManager.default.createSymbolicLink(atPath: linkToOutside.path, withDestinationPath: outsideDir.path)
  _ = trashedSubdir.withUnsafeFileSystemRepresentation { p in p.map { chmod($0, 0o500) } ?? -1 }
  defer {
    _ = trashedSubdir.withUnsafeFileSystemRepresentation { p in p.map { chmod($0, 0o700) } ?? -1 }
    try? FileManager.default.removeItem(at: root)
  }

  let ops = FileOperations(journalURL: journal)

  // Refuses any non-Trash directory unconditionally.
  await #expect(throws: (any Error).self) {
    _ = try await ops.emptyTrash(in: [outsideDir], homeTrash: homeTrash)
  }
  #expect(FileManager.default.fileExists(atPath: outsideFile.path))

  // Emptying Trash deletes direct children (including read-only subfolders and symlinks)
  // while keeping the Trash folder itself and all external symlink targets intact.
  let outcome = try await ops.emptyTrash(in: [homeTrash], homeTrash: homeTrash)
  #expect(outcome.removedCount == 3)
  #expect(outcome.failures.isEmpty)
  #expect(!outcome.permissionDenied)
  #expect(FileManager.default.fileExists(atPath: homeTrash.path))
  #expect(try FileManager.default.contentsOfDirectory(atPath: homeTrash.path).isEmpty)
  #expect(FileManager.default.fileExists(atPath: outsideFile.path))
  #expect(try Data(contentsOf: outsideFile) == Data("precious".utf8))

  // Audit log recorded begin:empty-trash and done:empty-trash.
  let logText = try String(contentsOf: journal, encoding: .utf8)
  #expect(logText.contains("begin:empty-trash"))
  #expect(logText.contains("done:empty-trash"))

  // .DS_Store alone must report 0 removed items (Trash already empty).
  try Data("ds".utf8).write(to: homeTrash.appendingPathComponent(".DS_Store"))
  let dsOnlyOutcome = try await ops.emptyTrash(in: [homeTrash], homeTrash: homeTrash)
  #expect(dsOnlyOutcome.removedCount == 0)
  #expect(dsOnlyOutcome.failures.isEmpty)

  // 1 user item + .DS_Store must count as exactly 1 item deleted (no +1 from Finder metadata).
  try Data("real".utf8).write(to: homeTrash.appendingPathComponent("photo.jpg"))
  let onePlusDS = try await ops.emptyTrash(in: [homeTrash], homeTrash: homeTrash)
  #expect(onePlusDS.removedCount == 1)
  #expect(onePlusDS.failures.isEmpty)
  #expect(!FileManager.default.fileExists(atPath: homeTrash.appendingPathComponent("photo.jpg").path))
  #expect(!FileManager.default.fileExists(atPath: homeTrash.appendingPathComponent(".DS_Store").path))

  // Real user hidden file (.env) + .DS_Store still counts as 1 user item and deletes cleanly.
  try Data("secret".utf8).write(to: homeTrash.appendingPathComponent(".env"))
  try Data("ds".utf8).write(to: homeTrash.appendingPathComponent(".DS_Store"))
  let hiddenOutcome = try await ops.emptyTrash(in: [homeTrash], homeTrash: homeTrash)
  #expect(hiddenOutcome.removedCount == 1)
  #expect(hiddenOutcome.failures.isEmpty)
  #expect(!FileManager.default.fileExists(atPath: homeTrash.appendingPathComponent(".env").path))
  #expect(!FileManager.default.fileExists(atPath: homeTrash.appendingPathComponent(".DS_Store").path))
}
