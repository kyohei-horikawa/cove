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

@Test func moveAndCopyEmitMonotonicByteAndPhaseProgress() async throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent(
    "cove-progress-\(UUID().uuidString)", isDirectory: true)
  try fm.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: root) }

  let ops = FileOperations(journalURL: root.appendingPathComponent("audit/ops.jsonl"))

  // 3 MiB regular file so multiple 1 MiB streaming chunks run during copy & verify
  let payload = Data(repeating: 0x5A, count: 3 * 1_048_576)
  let srcFile = root.appendingPathComponent("clip.mp4")
  try payload.write(to: srcFile)

  let moveRecorder = ProgressRecorder()
  let movedFile = root.appendingPathComponent("moved.mp4")
  try await ops.moveFile(srcFile, to: movedFile) { moveRecorder.record($0) }

  let moveEvents = moveRecorder.snapshot()
  let phases = moveEvents.map(\.phase)
  #expect(phases.contains(.preparing))
  #expect(phases.contains(.copying))
  #expect(phases.contains(.verifying))
  #expect(phases.last == .trashingSource)

  let fractions = moveEvents.compactMap(\.fractionCompleted)
  #expect(!fractions.isEmpty)
  for idx in 1..<fractions.count {
    #expect(fractions[idx] >= fractions[idx - 1])
  }
  #expect(fractions.last == 1.0)
  #expect(moveEvents.filter { $0.phase == .copying }.last?.completedBytes == Int64(payload.count))
  #expect(moveEvents.filter { $0.phase == .verifying }.last?.completedBytes == Int64(payload.count))
  #expect(!fm.fileExists(atPath: srcFile.path))
  #expect(try Data(contentsOf: movedFile) == payload)

  // Nested directory copy reports byte totals across children
  let dir = root.appendingPathComponent("album", isDirectory: true)
  try fm.createDirectory(at: dir, withIntermediateDirectories: true)
  try Data(repeating: 0x33, count: 1_500_000).write(to: dir.appendingPathComponent("a.bin"))
  try Data(repeating: 0x44, count: 1_500_000).write(to: dir.appendingPathComponent("b.bin"))
  let copyRecorder = ProgressRecorder()
  let copiedDir = root.appendingPathComponent("album-copy", isDirectory: true)
  try await ops.copy(dir, to: copiedDir) { copyRecorder.record($0) }
  let copyEvents = copyRecorder.snapshot()
  #expect(copyEvents.contains(where: { $0.phase == .copying && $0.totalBytes == 3_000_000 }))
  #expect(copyEvents.contains(where: { $0.phase == .verifying && $0.completedBytes == 3_000_000 }))
  #expect(try FileIntegrity.manifest(at: dir) == FileIntegrity.manifest(at: copiedDir))
}

@Test func midCopyCancellationStopsTransferCleansStagingAndPreservesSource() async throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent(
    "cove-cancel-copy-\(UUID().uuidString)", isDirectory: true)
  try fm.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: root) }

  let ops = FileOperations(journalURL: root.appendingPathComponent("audit/ops.jsonl"))
  let payload = Data(repeating: 0x77, count: 8 * 1_048_576)
  let src = root.appendingPathComponent("large.bin")
  let dst = root.appendingPathComponent("large-dst.bin")
  try payload.write(to: src)

  let taskBox = LockBox<Task<Void, Error>>()
  let task = Task {
    try await ops.moveFile(src, to: dst) { progress in
      if progress.phase == .copying && progress.completedBytes > 0 {
        taskBox.get()?.cancel()
      }
    }
  }
  taskBox.set(task)

  await #expect(throws: CancellationError.self) {
    try await task.value
  }
  #expect(fm.fileExists(atPath: src.path))
  #expect(!fm.fileExists(atPath: dst.path))
  let leftovers = try fm.contentsOfDirectory(atPath: root.path).filter { $0.hasPrefix(".cove-stage-") }
  #expect(leftovers.isEmpty)
}

private final class LockBox<T: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var value: T?
  func set(_ newValue: T) {
    lock.lock()
    value = newValue
    lock.unlock()
  }
  func get() -> T? {
    lock.lock()
    defer { lock.unlock() }
    return value
  }
}
