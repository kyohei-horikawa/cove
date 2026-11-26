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
  let hidden = homeTrash.appendingPathComponent(".DS_Store")
  try Data("a".utf8).write(to: fileA)
  try Data("b".utf8).write(to: fileB)
  try Data("h".utf8).write(to: hidden)

  // trashDirectories collects primary home Trash plus mounted external volume .Trashes/<uid>.
  let dirs = DirectoryService.trashDirectories(homeTrash: homeTrash, mountedVolumes: [URL(fileURLWithPath: "/"), vol], uid: 501)
  #expect(dirs.map(\.path) == [homeTrash.standardizedFileURL.path, volTrash.standardizedFileURL.path])

  // trashEntries combines items across all Trash directories cleanly.
  let service = DirectoryService()
  let combined = try await service.trashEntries(in: dirs, includingHidden: false)
  #expect(!combined.permissionDenied)
  #expect(combined.inaccessibleDirectories.isEmpty)
  #expect(combined.entries.map(\.name) == ["DSC001.ARW", "old-note.txt"])

  let withHidden = try await service.trashEntries(in: dirs, includingHidden: true)
  #expect(withHidden.entries.map(\.name) == [".DS_Store", "DSC001.ARW", "old-note.txt"])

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
