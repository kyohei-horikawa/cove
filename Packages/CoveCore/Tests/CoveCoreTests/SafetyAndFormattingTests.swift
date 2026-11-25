import Foundation
import Testing
@testable import CoveCore

@Test func duplicateGeneratesUniqueNamesForFilesFoldersAndDotfiles() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("cove-dup-" + UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: root) }

  let ops = FileOperations(journalURL: root.appendingPathComponent("audit/log.jsonl"))
  let photo = root.appendingPathComponent("DSC001.ARW")
  try Data("raw-data".utf8).write(to: photo)

  let first = try await ops.duplicate(photo)
  let second = try await ops.duplicate(photo)
  let third = try await ops.duplicate(photo)
  #expect(first.lastPathComponent == "DSC001 copy.ARW")
  #expect(second.lastPathComponent == "DSC001 copy 2.ARW")
  #expect(third.lastPathComponent == "DSC001 copy 3.ARW")
  #expect(try FileIntegrity.sha256(at: photo) == FileIntegrity.sha256(at: third))

  // Directory with dots in its name keeps the full directory name before " copy".
  let versionDir = root.appendingPathComponent("release v1.0", isDirectory: true)
  try FileManager.default.createDirectory(at: versionDir, withIntermediateDirectories: false)
  try Data("ok".utf8).write(to: versionDir.appendingPathComponent("note.txt"))
  let dirCopy1 = try await ops.duplicate(versionDir)
  let dirCopy2 = try await ops.duplicate(versionDir)
  #expect(dirCopy1.lastPathComponent == "release v1.0 copy")
  #expect(dirCopy2.lastPathComponent == "release v1.0 copy 2")

  // Dotfile without extension
  let dotfile = root.appendingPathComponent(".gitignore")
  try Data(".build/\n".utf8).write(to: dotfile)
  let dotCopy = try await ops.duplicate(dotfile)
  #expect(dotCopy.lastPathComponent == ".gitignore copy")
}

@Test func caseOnlyRenameAndUndoWorkSafelyWithoutOverwriting() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("cove-case-" + UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: root) }

  let ops = FileOperations(journalURL: root.appendingPathComponent("audit/log.jsonl"))
  #expect(await ops.canUndo == false)

  let original = root.appendingPathComponent("readme.txt")
  try Data("hello".utf8).write(to: original)
  let renamed = try await ops.rename(original, to: "README.txt")
  #expect(await ops.canUndo == true)
  #expect(renamed.lastPathComponent == "README.txt")
  let namesAfterRename = try FileManager.default.contentsOfDirectory(atPath: root.path)
  #expect(namesAfterRename.contains("README.txt"))
  #expect(!namesAfterRename.contains("readme.txt"))

  let outcome = try await ops.undoWithOutcome()
  #expect(outcome.revealedURL?.lastPathComponent == "readme.txt")
  #expect(await ops.canUndo == false)
  let namesAfterUndo = try FileManager.default.contentsOfDirectory(atPath: root.path)
  #expect(namesAfterUndo.contains("readme.txt"))
  #expect(!namesAfterUndo.contains("README.txt"))
  #expect(try String(contentsOf: original, encoding: .utf8) == "hello")
}

@Test func copyAllowsCopyingSymlinkIntoItsTargetDirectory() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("cove-linkcopy-" + UUID().uuidString)
  let targetDir = root.appendingPathComponent("folder", isDirectory: true)
  try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }

  let link = root.appendingPathComponent("folder-link")
  try FileManager.default.createSymbolicLink(at: link, withDestinationURL: targetDir)
  let copiedLink = targetDir.appendingPathComponent("folder-link")

  let ops = FileOperations(journalURL: root.appendingPathComponent("audit/log.jsonl"))
  try await ops.copy(link, to: copiedLink)
  #expect(try FileManager.default.destinationOfSymbolicLink(atPath: copiedLink.path) == targetDir.path)
}

@Test func sortUsesDeterministicAscendingNameTieBreakers() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("cove-sort-" + UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: root) }

  try FileManager.default.createDirectory(at: root.appendingPathComponent("alpha"), withIntermediateDirectories: false)
  try FileManager.default.createDirectory(at: root.appendingPathComponent("beta"), withIntermediateDirectories: false)
  for name in ["c.jpg", "a.jpg", "b.jpg"] {
    try Data("1234".utf8).write(to: root.appendingPathComponent(name))
  }
  try Data("12345678".utf8).write(to: root.appendingPathComponent("big.jpg"))

  let service = DirectoryService()
  let entries = try await service.entries(at: root)
  let bySizeDesc = try await service.sorted(entries: entries, by: "size", ascending: false)
  // Directories stay first in ascending A->Z name order; equal-size files also break ties A->Z.
  #expect(bySizeDesc.map(\.name) == ["alpha", "beta", "big.jpg", "a.jpg", "b.jpg", "c.jpg"])

  let byKindDesc = try await service.sorted(entries: entries, by: "kind", ascending: false)
  #expect(byKindDesc.map(\.name) == ["alpha", "beta", "a.jpg", "b.jpg", "big.jpg", "c.jpg"])
}

@Test func metadataFormattingAvoidsFloatNoiseAndFormatsExposureAccurately() {
  #expect(MetadataService.formatDecimal(50.0, maxFractionDigits: 1) == "50")
  #expect(MetadataService.formatDecimal(1.4000000000000001, maxFractionDigits: 1) == "1.4")
  #expect(MetadataService.formatDecimal(-0.3333333333333333, maxFractionDigits: 1, signed: true) == "-0.3")
  #expect(MetadataService.formatDecimal(0.3333333333333333, maxFractionDigits: 1, signed: true) == "+0.3")
  #expect(MetadataService.formatDecimal(0.0, maxFractionDigits: 1, signed: true) == "0")
  #expect(MetadataService.formatExposure(0.001) == "1/1000 s")
  #expect(MetadataService.formatExposure(0.5) == "1/2 s")
  #expect(MetadataService.formatExposure(0.8) == "0.8 s")
  #expect(MetadataService.formatExposure(2.0) == "2 s")
  #expect(FileKindFilter.rawExtensions.contains("orf"))
  #expect(FileKindFilter.rawExtensions.contains("rw2"))
  #expect(FileKindFilter.rawExtensions.contains("iiq"))
}
