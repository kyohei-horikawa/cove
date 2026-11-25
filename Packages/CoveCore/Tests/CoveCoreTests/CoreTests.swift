import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import CoveCore

struct Fixture {
  let root: URL
  init() throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "cove-test-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  }
  func write(_ path: String, _ text: String = "cove") throws -> URL {
    let u = root.appendingPathComponent(path)
    try Data(text.utf8).write(to: u)
    return u
  }
  func operations() -> FileOperations {
    FileOperations(journalURL: root.appendingPathComponent("audit/log.jsonl"))
  }
  func cleanup() { try? FileManager.default.removeItem(at: root) }
}
@Test func listSearchAndHidden() async throws {
  let f = try Fixture()
  defer { f.cleanup() }
  _ = try f.write("写真 001.ARW")
  _ = try f.write(".hidden")
  _ = try f.write("写真 002.JPG")
  let s = DirectoryService()
  let entries = try await s.entries(at: f.root)
  #expect(entries.count == 2)
  #expect(try await s.entries(at: f.root, includingHidden: true).count == 3)
  #expect(try await s.search(in: entries, query: "\\.arw$", regularExpression: true).count == 1)
  await #expect(throws: (any Error).self) {
    try await s.search(in: entries, query: "[", regularExpression: true)
  }
}
@Test func recursiveStatisticsAvoidSymlinkCycles() async throws {
  let f = try Fixture()
  defer { f.cleanup() }
  try FileManager.default.createDirectory(
    at: f.root.appendingPathComponent("child"), withIntermediateDirectories: false)
  _ = try f.write("one.ARW", "12345")
  _ = try f.write("child/two.JPG", "123")
  try FileManager.default.createSymbolicLink(
    at: f.root.appendingPathComponent("child/loop"), withDestinationURL: f.root)
  let stats = try await DirectoryService().statistics(at: f.root)
  #expect(stats.bytes == 8)
  #expect(stats.files == 2)
  #expect(stats.folders == 1)
  #expect(stats.symbolicLinks == 1)
}
@Test func verifiedCopyNeverOverwritesAndCopiesLinksWithoutFollowing() async throws {
  let f = try Fixture()
  defer { f.cleanup() }
  let source = f.root.appendingPathComponent("source")
  let target = f.root.appendingPathComponent("コピー 写真")
  try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
  _ = try f.write("source/file a.txt", "original")
  try FileManager.default.createSymbolicLink(
    at: source.appendingPathComponent("loop"), withDestinationURL: source)
  let ops = f.operations()
  try await ops.copy(source, to: target)
  #expect(try FileIntegrity.manifest(at: source) == FileIntegrity.manifest(at: target))
  await #expect(throws: (any Error).self) { try await ops.copy(source, to: target) }
  await #expect(throws: (any Error).self) {
    try await ops.copy(source, to: source.appendingPathComponent("nested"))
  }
  #expect(
    try String(contentsOf: source.appendingPathComponent("file a.txt"), encoding: .utf8)
      == "original")
}
@Test func danglingDestinationIsNotOverwritten() async throws {
  let f = try Fixture()
  defer { f.cleanup() }
  let source = try f.write("source.txt")
  let target = f.root.appendingPathComponent("dangling")
  try FileManager.default.createSymbolicLink(
    atPath: target.path, withDestinationPath: "/nonexistent-cove-target")
  await #expect(throws: (any Error).self) { try await f.operations().copy(source, to: target) }
  #expect(
    try FileManager.default.destinationOfSymbolicLink(atPath: target.path)
      == "/nonexistent-cove-target")
}
@Test func renameUndoAndCollisionSafety() async throws {
  let f = try Fixture()
  defer { f.cleanup() }
  let source = try f.write("元 写真.txt")
  let ops = f.operations()
  let renamed = try await ops.rename(source, to: "変更 写真.txt")
  _ = try f.write("元 写真.txt", "new occupant")
  await #expect(throws: (any Error).self) { try await ops.undo() }
  #expect(try String(contentsOf: source, encoding: .utf8) == "new occupant")
  try FileManager.default.removeItem(at: source)
  _ = try await ops.undo()
  #expect(FileManager.default.fileExists(atPath: source.path))
  #expect(!FileManager.default.fileExists(atPath: renamed.path))
  for name in ["../outside", "", ".", "..", "bad:name", "line\nbreak"] {
    #expect(throws: (any Error).self) { try FileOperations.validateName(name) }
  }
}
@Test func folderUndoRejectsNonemptyOrReplaced() async throws {
  let f = try Fixture()
  defer { f.cleanup() }
  let folder = f.root.appendingPathComponent("created")
  let ops = f.operations()
  try await ops.createFolder(at: folder)
  _ = try f.write("created/valuable.txt")
  await #expect(throws: (any Error).self) { try await ops.undo() }
  #expect(
    FileManager.default.fileExists(atPath: folder.appendingPathComponent("valuable.txt").path))
}
@Test func cancelledCopyDoesNotPublish() async throws {
  let f = try Fixture()
  defer { f.cleanup() }
  let source = try f.write("source")
  let target = f.root.appendingPathComponent("target")
  let ops = f.operations()
  let task = Task {
    withUnsafeCurrentTask { $0?.cancel() }
    try await ops.copy(source, to: target)
  }
  await #expect(throws: CancellationError.self) { try await task.value }
  #expect(!FileManager.default.fileExists(atPath: target.path))
}
@Test func standardSHAAndCaptureDateAreCorrect() throws {
  let f = try Fixture()
  defer { f.cleanup() }
  let file = try f.write("abc", "abc")
  #expect(
    try FileIntegrity.sha256(at: file)
      == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
  let m = PhotoMetadata(fields: [], captureDate: "2026:11:15 19:05:03")
  #expect(m.formattedCaptureDate("yyMMdd") == "261115")
  #expect(m.formattedCaptureDate("yyyy/MM/dd HH:mm:ss") == "2026/11/15 19:05:03")
  #expect(PhotoMetadata(fields: [], captureDate: nil).formattedCaptureDate("yyMMdd") == nil)
}
@Test func imageIOMetadataUsesExifNotFilesystemDate() async throws {
  let f = try Fixture()
  defer { f.cleanup() }
  let u = f.root.appendingPathComponent("fixture.jpg")
  let space = CGColorSpaceCreateDeviceRGB()
  let context = try #require(
    CGContext(
      data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 128, space: space,
      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
  let image = try #require(context.makeImage())
  let destination = try #require(
    CGImageDestinationCreateWithURL(u as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
  CGImageDestinationAddImage(
    destination, image,
    [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2020:03:04 05:06:07"]]
      as CFDictionary)
  #expect(CGImageDestinationFinalize(destination))
  let service = MetadataService()
  let meta = try await service.metadata(at: u)
  #expect(meta.captureDate == "2020:03:04 05:06:07")
  #expect(try await service.thumbnailPNG(at: u, maxPixelSize: 128) != nil)
}
@Test func watcherReportsRealFilesystemChange() async throws {
  let f = try Fixture()
  defer { f.cleanup() }
  let events = AsyncStream<Void>.makeStream()
  let watcher = try FolderWatcher(url: f.root) { events.continuation.yield(()) }
  let writer = Task {
    try await Task.sleep(for: .milliseconds(400))
    _ = try f.write("watch.txt")
  }
  let received = await withTaskGroup(of: Bool.self) { group in
    group.addTask {
      for await _ in events.stream { return true }
      return false
    }
    group.addTask {
      try? await Task.sleep(for: .seconds(5))
      return false
    }
    let first = await group.next() ?? false
    group.cancelAll()
    return first
  }
  try await writer.value
  withExtendedLifetime(watcher) { #expect(received) }
}
@Test func trashRestoresAndVerifiedMoveRetainsRecoverableOriginal() async throws {
  let f = try Fixture()
  defer { f.cleanup() }
  let source = try f.write("trash roundtrip 日本語.txt", "original")
  let ops = f.operations()
  try await ops.trash(source)
  #expect(!FileManager.default.fileExists(atPath: source.path))
  _ = try await ops.undo()
  #expect(try String(contentsOf: source, encoding: .utf8) == "original")
  let dest = f.root.appendingPathComponent("moved.txt")
  try await ops.moveFile(source, to: dest)
  #expect(!FileManager.default.fileExists(atPath: source.path))
  #expect(
    try FileIntegrity.sha256(at: dest)
      == "0682c5f2076f099c34cfdd15a9e063849ed437a49677e6fcc5b4198c76575be5")
  _ = try await ops.undo()
  #expect(FileManager.default.fileExists(atPath: source.path))
  #expect(FileManager.default.fileExists(atPath: dest.path))
}
@Test func unsafeDirectoryMoveAndSpecialFileHashAreRefused() async throws {
  let f = try Fixture()
  defer { f.cleanup() }
  let ops = f.operations()
  let folder = f.root.appendingPathComponent("folder")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
  await #expect(throws: (any Error).self) {
    try await ops.moveFile(folder, to: f.root.appendingPathComponent("moved"))
  }
  #expect(FileManager.default.fileExists(atPath: folder.path))
  #expect(throws: (any Error).self) { try FileIntegrity.sha256(at: folder) }
}
