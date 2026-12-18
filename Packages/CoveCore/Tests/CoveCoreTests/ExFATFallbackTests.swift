import Darwin
import Foundation
import Testing
@testable import CoveCore

private func isCollision(_ error: any Error) -> Bool {
  if case .collision = error as? CoveError { return true }
  return false
}

@Test func exclusiveRenameFallbackHandlesENOTSUPWithoutOverwriting() async throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent(
    "cove-exfat-fallback-\(UUID().uuidString)", isDirectory: true)
  try fm.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: root) }

  let ops = FileOperations(
    journalURL: root.appendingPathComponent("audit/ops.jsonl"),
    exclusiveRenameImpl: { _, _ in ENOTSUP }
  )

  // File copy + verification + fallback publish
  let source = root.appendingPathComponent("photo.txt")
  let copied = root.appendingPathComponent("copied.txt")
  try Data("frame-01".utf8).write(to: source)
  try await ops.copy(source, to: copied)
  #expect(try String(contentsOf: copied, encoding: .utf8) == "frame-01")

  // Folder copy + fallback publish
  let srcFolder = root.appendingPathComponent("folder-src", isDirectory: true)
  try fm.createDirectory(at: srcFolder, withIntermediateDirectories: true)
  try Data("nested".utf8).write(to: srcFolder.appendingPathComponent("clip.bin"))
  let dstFolder = root.appendingPathComponent("folder-dst", isDirectory: true)
  try await ops.copy(srcFolder, to: dstFolder)
  #expect(try String(contentsOf: dstFolder.appendingPathComponent("clip.bin"), encoding: .utf8) == "nested")

  // Direct fallback collision against existing file must refuse to overwrite
  let existing = root.appendingPathComponent("existing.txt")
  try Data("keep-me".utf8).write(to: existing)
  await #expect {
    try await ops.exclusiveRename(copied, existing)
  } throws: { isCollision($0) }
  #expect(try String(contentsOf: existing, encoding: .utf8) == "keep-me")
  #expect(fm.fileExists(atPath: copied.path))

  // Direct fallback collision against dangling symlink must refuse to overwrite
  let dangling = root.appendingPathComponent("dangling-link")
  try fm.createSymbolicLink(atPath: dangling.path, withDestinationPath: "/nonexistent/cove-target")
  await #expect {
    try await ops.exclusiveRename(copied, dangling)
  } throws: { isCollision($0) }
  #expect(try fm.destinationOfSymbolicLink(atPath: dangling.path) == "/nonexistent/cove-target")

  // Rename, case-only rename, and undo via fallback
  let renamed = try await ops.rename(copied, to: "Renamed.txt")
  #expect(renamed.lastPathComponent == "Renamed.txt")
  let caseRenamed = try await ops.rename(renamed, to: "renamed.txt")
  #expect(caseRenamed.lastPathComponent == "renamed.txt")
  let undoCase = try await ops.undoWithOutcome()
  #expect(undoCase.revealedURL?.lastPathComponent == "Renamed.txt")
  let undoFirst = try await ops.undoWithOutcome()
  #expect(undoFirst.revealedURL?.lastPathComponent == "copied.txt")

  // Verified move via fallback
  let movedDest = root.appendingPathComponent("moved.txt")
  try await ops.moveFile(copied, to: movedDest)
  #expect(try String(contentsOf: movedDest, encoding: .utf8) == "frame-01")
  #expect(!fm.fileExists(atPath: copied.path))
  _ = try await ops.undoWithOutcome()
  #expect(fm.fileExists(atPath: copied.path))
}

@Test func fileOperationsWorkEndToEndOnRealDisposableExFATVolume() async throws {
  let fm = FileManager.default
  let tmp = fm.temporaryDirectory.appendingPathComponent(
    "cove-real-exfat-\(UUID().uuidString)", isDirectory: true)
  try fm.createDirectory(at: tmp, withIntermediateDirectories: true)

  let dmg = tmp.appendingPathComponent("exfat.dmg")
  let mount = tmp.appendingPathComponent("mnt", isDirectory: true)
  try fm.createDirectory(at: mount, withIntermediateDirectories: true)

  func runHdiutil(_ args: [String]) throws {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
    p.arguments = args
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    try p.run()
    p.waitUntilExit()
    guard p.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
  }

  try runHdiutil(["create", "-size", "16m", "-fs", "ExFAT", "-volname", "CoveExFAT", dmg.path])
  try runHdiutil(["attach", "-nobrowse", "-mountpoint", mount.path, dmg.path])
  defer {
    try? runHdiutil(["detach", mount.path])
    try? fm.removeItem(at: tmp)
  }

  let ops = FileOperations(journalURL: tmp.appendingPathComponent("audit/ops.jsonl"))

  // 1. Copy folder from APFS (tmp) to ExFAT (mount) — reproduces user's exact scenario
  let apfsFolder = tmp.appendingPathComponent("bubble_sample", isDirectory: true)
  try fm.createDirectory(at: apfsFolder, withIntermediateDirectories: true)
  let apfsFile = apfsFolder.appendingPathComponent("clip.bin")
  try Data("exfat-payload-bytes".utf8).write(to: apfsFile)

  let exfatDir = mount.appendingPathComponent("New Folder", isDirectory: true)
  try await ops.createFolder(at: exfatDir)
  let copiedFolder = exfatDir.appendingPathComponent("bubble_sample", isDirectory: true)
  try await ops.copy(apfsFolder, to: copiedFolder)
  #expect(
    try String(contentsOf: copiedFolder.appendingPathComponent("clip.bin"), encoding: .utf8)
      == "exfat-payload-bytes")

  // 2. Collision on ExFAT must not overwrite
  await #expect {
    try await ops.copy(apfsFolder, to: copiedFolder)
  } throws: { isCollision($0) }

  // 3. Duplicate, rename, case-only rename, and undo on ExFAT
  let exfatFile = exfatDir.appendingPathComponent("sample.txt")
  try Data("hello-exfat".utf8).write(to: exfatFile)
  let dup = try await ops.duplicate(exfatFile)
  #expect(dup.lastPathComponent == "sample copy.txt")

  let renamed = try await ops.rename(dup, to: "renamed.txt")
  #expect(renamed.lastPathComponent == "renamed.txt")
  let upper = try await ops.rename(renamed, to: "RENAMED.TXT")
  #expect(upper.lastPathComponent == "RENAMED.TXT")
  let names = try fm.contentsOfDirectory(atPath: exfatDir.path)
  #expect(names.contains("RENAMED.TXT"))

  let undoneUpper = try await ops.undoWithOutcome()
  #expect(undoneUpper.revealedURL?.lastPathComponent == "renamed.txt")

  // 4. Verified file move on ExFAT
  let moved = exfatDir.appendingPathComponent("moved.txt")
  try await ops.moveFile(exfatFile, to: moved)
  #expect(try String(contentsOf: moved, encoding: .utf8) == "hello-exfat")
  #expect(!fm.fileExists(atPath: exfatFile.path))
}
