import Foundation
import Testing
@testable import CoveCore

private final class ProgressRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private var items: [FileTransferProgress] = []
  func record(_ value: FileTransferProgress) {
    lock.lock()
    items.append(value)
    lock.unlock()
  }
  func snapshot() -> [FileTransferProgress] {
    lock.lock()
    defer { lock.unlock() }
    return items
  }
}

@Test func unverifiedCopySkipsManifestRereadsAndDoesNotTrashSource() async throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent(
    "cove-unverified-copy-\(UUID().uuidString)", isDirectory: true)
  try fm.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: root) }

  let journal = root.appendingPathComponent("audit/ops.jsonl")
  let ops = FileOperations(journalURL: journal)
  let payload = Data("frame-unverified".utf8)
  let source = root.appendingPathComponent("clip.bin")
  let destination = root.appendingPathComponent("clip-copy.bin")
  try payload.write(to: source)

  let recorder = ProgressRecorder()
  let reads = ManifestReadTrace.Box()
  try await ManifestReadTrace.$box.withValue(reads) {
    try await ops.copy(source, to: destination, progress: { recorder.record($0) }, verify: false)
  }

  let events = recorder.snapshot()
  #expect(reads.snapshot().isEmpty)
  #expect(!events.contains(where: { $0.phase == .verifying }))
  #expect(!events.contains(where: { $0.phase == .trashingSource }))
  #expect(events.contains(where: { $0.phase == .copying && $0.fractionCompleted == 1.0 }))
  #expect(try Data(contentsOf: destination) == payload)
  #expect(try Data(contentsOf: source) == payload)

  let album = root.appendingPathComponent("album", isDirectory: true)
  try fm.createDirectory(at: album, withIntermediateDirectories: true)
  try Data("nested".utf8).write(to: album.appendingPathComponent("a.txt"))
  try fm.createSymbolicLink(
    atPath: album.appendingPathComponent("link").path, withDestinationPath: "a.txt")
  let albumCopy = root.appendingPathComponent("album-copy", isDirectory: true)
  let albumReads = ManifestReadTrace.Box()
  try await ManifestReadTrace.$box.withValue(albumReads) {
    try await ops.copy(album, to: albumCopy, verify: false)
  }
  #expect(albumReads.snapshot().isEmpty)
  #expect(try String(contentsOf: albumCopy.appendingPathComponent("a.txt"), encoding: .utf8) == "nested")
  #expect(try fm.destinationOfSymbolicLink(atPath: albumCopy.appendingPathComponent("link").path) == "a.txt")

  let moveSource = root.appendingPathComponent("keep-me.bin")
  let moveDestination = root.appendingPathComponent("kept-copy.bin")
  try payload.write(to: moveSource)
  let moveRecorder = ProgressRecorder()
  let moveReads = ManifestReadTrace.Box()
  try await ManifestReadTrace.$box.withValue(moveReads) {
    try await ops.moveFile(moveSource, to: moveDestination, progress: { moveRecorder.record($0) }, verify: false)
  }
  let moveEvents = moveRecorder.snapshot()
  #expect(moveReads.snapshot().isEmpty)
  #expect(!moveEvents.contains(where: { $0.phase == .verifying || $0.phase == .trashingSource }))
  #expect(moveEvents.last?.fractionCompleted == 1.0)
  #expect(fm.fileExists(atPath: moveSource.path))
  #expect(try Data(contentsOf: moveDestination) == payload)
  #expect(try Data(contentsOf: moveSource) == payload)

  let journalText = try String(contentsOf: journal, encoding: .utf8)
  #expect(journalText.contains("done:unverified-copy"))
  #expect(journalText.contains("done:unverified-copy-kept-source"))
  #expect(!journalText.contains("done:trash"))
  #expect(!journalText.contains("done:verified-move"))
}

@Test func verifiedCopyStillRereadsBothManifestsAndMoveTrashesSource() async throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent(
    "cove-verified-copy-\(UUID().uuidString)", isDirectory: true)
  try fm.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: root) }

  let ops = FileOperations(journalURL: root.appendingPathComponent("audit/ops.jsonl"))
  let payload = Data("frame-verified".utf8)
  let source = root.appendingPathComponent("clip.bin")
  let destination = root.appendingPathComponent("clip-copy.bin")
  try payload.write(to: source)

  let recorder = ProgressRecorder()
  let reads = ManifestReadTrace.Box()
  try await ManifestReadTrace.$box.withValue(reads) {
    try await ops.copy(source, to: destination) { recorder.record($0) }
  }
  let paths = reads.snapshot()
  let events = recorder.snapshot()
  #expect(paths.count == 2)
  #expect(paths[0].contains(".cove-stage-"))
  #expect(paths[0].hasSuffix("/payload"))
  #expect(paths[1] == source.standardizedFileURL.path)
  #expect(events.contains(where: { $0.phase == .verifying && $0.fractionCompleted == 1.0 }))
  #expect(events.contains(where: { $0.phase == .copying && $0.fractionCompleted == 0.5 }))
  #expect(try Data(contentsOf: destination) == payload)
  #expect(try Data(contentsOf: source) == payload)

  let moveSource = root.appendingPathComponent("move-me.bin")
  let moveDestination = root.appendingPathComponent("moved.bin")
  try payload.write(to: moveSource)
  let moveReads = ManifestReadTrace.Box()
  let moveRecorder = ProgressRecorder()
  try await ManifestReadTrace.$box.withValue(moveReads) {
    try await ops.moveFile(moveSource, to: moveDestination) { moveRecorder.record($0) }
  }
  #expect(moveReads.snapshot().count == 2)
  #expect(moveReads.snapshot().last == moveSource.standardizedFileURL.path)
  let moveEvents = moveRecorder.snapshot()
  #expect(moveEvents.contains(where: { $0.phase == .verifying }))
  #expect(moveEvents.last?.phase == .trashingSource)
  #expect(!fm.fileExists(atPath: moveSource.path))
  #expect(try Data(contentsOf: moveDestination) == payload)
}
