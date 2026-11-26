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

@Test func fileOperationsRestoresFromTrashUsingJournalAndDSStoreWithoutOverwriting() async throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent("cove-restore-trash-\(UUID().uuidString)", isDirectory: true)
  let homeTrash = root.appendingPathComponent(".Trash", isDirectory: true)
  let originDir = root.appendingPathComponent("Photos", isDirectory: true)
  let altDir = root.appendingPathComponent("Recovered", isDirectory: true)
  let journal = root.appendingPathComponent("ops.jsonl")
  try fm.createDirectory(at: homeTrash, withIntermediateDirectories: true)
  try fm.createDirectory(at: originDir, withIntermediateDirectories: true)
  try fm.createDirectory(at: altDir, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: root) }

  // 1. Persistent journal-based Put Back (simulates restarting Cove after trashing).
  let trashedViaCove = homeTrash.appendingPathComponent("DSC07706.JPG")
  let originalPath = originDir.appendingPathComponent("DSC07706.JPG")
  try Data("raw-photo-bytes".utf8).write(to: trashedViaCove)
  let journalEntry: [String: String] = [
    "date": "2026-11-26T15:00:00Z",
    "operation": "done:trash",
    "source": originalPath.standardizedFileURL.path,
    "destination": trashedViaCove.standardizedFileURL.path,
  ]
  var line = try JSONSerialization.data(withJSONObject: journalEntry, options: [.sortedKeys])
  line.append(0x0A)
  try line.write(to: journal)

  // Fresh FileOperations actor (empty in-memory undoStack) must still find original path from journal.
  let ops = FileOperations(journalURL: journal)
  let resolved = await ops.originalLocationForTrashedItem(trashedViaCove, homeTrash: homeTrash)
  #expect(resolved?.path == originalPath.standardizedFileURL.path)

  // Refuses to overwrite if a file already exists at the original path.
  try Data("existing".utf8).write(to: originalPath)
  await #expect(throws: CoveError.self) {
    _ = try await ops.putBackFromTrash(trashedViaCove, homeTrash: homeTrash)
  }
  #expect(fm.fileExists(atPath: trashedViaCove.path))
  #expect(try Data(contentsOf: originalPath) == Data("existing".utf8))
  try fm.removeItem(at: originalPath)

  // Put Back atomically moves the item back to its original path and logs done:restore-trash.
  let putBackDest = try await ops.putBackFromTrash(trashedViaCove, homeTrash: homeTrash)
  #expect(putBackDest.path == originalPath.standardizedFileURL.path)
  #expect(!fm.fileExists(atPath: trashedViaCove.path))
  #expect(try Data(contentsOf: originalPath) == Data("raw-photo-bytes".utf8))
  let logText = try String(contentsOf: journal, encoding: .utf8)
  #expect(logText.contains("done:restore-trash"))

  // 2. Restore to an arbitrary folder works even when original location is unknown (and handles folders).
  let trashedFolder = homeTrash.appendingPathComponent("AlbumToSave", isDirectory: true)
  try fm.createDirectory(at: trashedFolder, withIntermediateDirectories: true)
  try Data("nested-data".utf8).write(to: trashedFolder.appendingPathComponent("shot.arw"))
  #expect(await ops.originalLocationForTrashedItem(trashedFolder, homeTrash: homeTrash) == nil)
  let restoredFolder = try await ops.restoreFromTrash(
    trashedFolder, to: altDir.appendingPathComponent("AlbumToSave"), homeTrash: homeTrash)
  #expect(!fm.fileExists(atPath: trashedFolder.path))
  #expect(try Data(contentsOf: restoredFolder.appendingPathComponent("shot.arw")) == Data("nested-data".utf8))

  // 3. Refuses restoring non-Trash items or restoring back into Trash.
  await #expect(throws: CoveError.self) {
    _ = try await ops.restoreFromTrash(originalPath, to: altDir.appendingPathComponent("x.jpg"), homeTrash: homeTrash)
  }
  try Data("z".utf8).write(to: homeTrash.appendingPathComponent("z.jpg"))
  await #expect(throws: CoveError.self) {
    _ = try await ops.restoreFromTrash(
      homeTrash.appendingPathComponent("z.jpg"),
      to: homeTrash.appendingPathComponent("z2.jpg"),
      homeTrash: homeTrash)
  }

  // 4. Read-only DSStorePutBackReader parses synthetic Bud1 + DSDB B-tree with ptbL/ptbN accurately.
  let dsData = makeSyntheticDSStore(records: [
    ("finder-pic.jpg", "ptbL", "Users/kyohei/Downloads/"),
    ("finder-pic.jpg", "ptbN", "original-name.jpg"),
  ])
  let parsed = DSStorePutBackReader.readRecords(from: dsData)
  #expect(parsed.count == 2)
  #expect(parsed[0] == DSStoreRecord(filename: "finder-pic.jpg", code: "ptbL", stringValue: "Users/kyohei/Downloads/"))
  #expect(parsed[1] == DSStoreRecord(filename: "finder-pic.jpg", code: "ptbN", stringValue: "original-name.jpg"))

  let finderTrash = root.appendingPathComponent("ExtVol/.Trashes/501", isDirectory: true)
  try fm.createDirectory(at: finderTrash, withIntermediateDirectories: true)
  try dsData.write(to: finderTrash.appendingPathComponent(".DS_Store"))
  let finderItem = finderTrash.appendingPathComponent("finder-pic.jpg")
  try Data("f".utf8).write(to: finderItem)
  let putBackFromDS = DSStorePutBackReader.putBackURL(for: finderItem, homeTrash: homeTrash)
  #expect(putBackFromDS?.path == root.appendingPathComponent("ExtVol/Users/kyohei/Downloads/original-name.jpg").standardizedFileURL.path)

  // Also verify read-only parsing of a real macOS .DS_Store if present on this machine (no crash/error).
  let desktopDS = fm.homeDirectoryForCurrentUser.appendingPathComponent("Desktop/.DS_Store")
  if let realData = try? Data(contentsOf: desktopDS) {
    let realRecords = DSStorePutBackReader.readRecords(from: realData)
    #expect(!realRecords.isEmpty)
  }
}

private func makeSyntheticDSStore(records: [(String, String, String)]) -> Data {
  func appendUInt32BE(_ buf: inout Data, _ v: UInt32) {
    buf.append(UInt8((v >> 24) & 0xFF))
    buf.append(UInt8((v >> 16) & 0xFF))
    buf.append(UInt8((v >> 8) & 0xFF))
    buf.append(UInt8(v & 0xFF))
  }

  // Leaf node block (block ID 2, size 4096 at body offset 0x1000)
  var leaf = Data()
  appendUInt32BE(&leaf, 0) // nextP = 0 (leaf)
  appendUInt32BE(&leaf, UInt32(records.count))
  for (name, code, value) in records {
    let nameUTF16 = name.data(using: .utf16BigEndian)!
    appendUInt32BE(&leaf, UInt32(nameUTF16.count / 2))
    leaf.append(nameUTF16)
    leaf.append(code.data(using: .ascii)!)
    leaf.append("ustr".data(using: .ascii)!)
    let valUTF16 = value.data(using: .utf16BigEndian)!
    appendUInt32BE(&leaf, UInt32(valUTF16.count / 2))
    leaf.append(valUTF16)
  }
  leaf.append(Data(repeating: 0, count: max(0, 4096 - leaf.count)))

  // DSDB superblock (block ID 1, size 32 at body offset 0x2000)
  var dsdb = Data()
  appendUInt32BE(&dsdb, 2) // rootNodeID = 2
  appendUInt32BE(&dsdb, 0) // treeHeight = 0
  appendUInt32BE(&dsdb, UInt32(records.count))
  appendUInt32BE(&dsdb, 1) // nodeCount = 1
  appendUInt32BE(&dsdb, 0x1000) // pageSize
  dsdb.append(Data(repeating: 0, count: 32 - dsdb.count))

  // Root block (block ID 0, size 2048 at body offset 0x2800)
  var rootBlock = Data()
  appendUInt32BE(&rootBlock, 3) // blockCount = 3
  appendUInt32BE(&rootBlock, 0) // reserved
  // block 0: offset 0x2800, size 2048 (1<<11)
  appendUInt32BE(&rootBlock, 0x2800 | 11)
  // block 1 (DSDB): offset 0x2000, size 32 (1<<5)
  appendUInt32BE(&rootBlock, 0x2000 | 5)
  // block 2 (leaf): offset 0x1000, size 4096 (1<<12)
  appendUInt32BE(&rootBlock, 0x1000 | 12)
  // pad to 256 block address entries
  for _ in 3..<256 { appendUInt32BE(&rootBlock, 0) }
  // TOC: 1 entry ("DSDB" -> block 1)
  appendUInt32BE(&rootBlock, 1)
  rootBlock.append(4)
  rootBlock.append("DSDB".data(using: .ascii)!)
  appendUInt32BE(&rootBlock, 1)
  rootBlock.append(Data(repeating: 0, count: 2048 - rootBlock.count))

  // Assemble full file (4-byte alignment prefix + body)
  var body = Data(repeating: 0, count: 0x3000)
  body.replaceSubrange(0..<4, with: "Bud1".data(using: .ascii)!)
  var hdr = Data()
  appendUInt32BE(&hdr, 0x2800)
  appendUInt32BE(&hdr, 2048)
  appendUInt32BE(&hdr, 0x2800)
  body.replaceSubrange(4..<16, with: hdr)
  body.replaceSubrange(0x1000..<(0x1000 + leaf.count), with: leaf)
  body.replaceSubrange(0x2000..<(0x2000 + dsdb.count), with: dsdb)
  body.replaceSubrange(0x2800..<(0x2800 + rootBlock.count), with: rootBlock)

  var file = Data()
  appendUInt32BE(&file, 1)
  file.append(body)
  return file
}
