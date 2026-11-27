import CoveCore
import Foundation
import Testing

@Test func folderSizeServiceRootInvalidationAndInvalidateAllCancelInFlight() async throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent("cove-bugfix-fsize-\(UUID().uuidString)", isDirectory: true)
  let folder = root.appendingPathComponent("Album", isDirectory: true)
  try fm.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: root) }

  try Data(repeating: 0x11, count: 1_000).write(to: folder.appendingPathComponent("a.bin"))

  let service = FolderSizeService(maxConcurrent: 1, maxCacheEntries: 16)
  let mod = Date(timeIntervalSince1970: 1_700_000_000)

  let first = try #require(try await service.size(for: folder, modified: mod, skipVolumeRoots: true))
  #expect(first.bytes == 1_000)
  #expect(await service.cachedSize(for: folder, modified: mod) == first)

  // Invalidating "/" must match every path underneath root, not check prefix "//".
  await service.invalidate(affecting: [URL(fileURLWithPath: "/")])
  #expect(await service.cachedSize(for: folder, modified: mod) == nil)

  // Fill a larger tree so we can verify invalidateAll cancels in-flight work cleanly.
  for i in 0..<250 {
    try Data(repeating: UInt8(i & 0xFF), count: 256).write(
      to: folder.appendingPathComponent("file-\(i).bin"))
  }

  let inFlightTask = Task {
    try await service.size(for: folder, modified: mod, skipVolumeRoots: true)
  }
  await Task.yield()
  await service.invalidateAll()
  _ = try? await inFlightTask.value

  try Data(repeating: 0x22, count: 2_000).write(to: folder.appendingPathComponent("extra.bin"))
  let expectedBytes: Int64 = 1_000 + Int64(250 * 256) + 2_000
  let refreshed = try #require(try await service.size(for: folder, modified: mod, skipVolumeRoots: true))
  #expect(refreshed.bytes == expectedBytes)
}

@Test func originalLocationLookupStopsAtEmptyTrashBoundaryInJournal() async throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent("cove-bugfix-trash-\(UUID().uuidString)", isDirectory: true)
  let fakeHomeTrash = root.appendingPathComponent(".Trash", isDirectory: true)
  let oldDir = root.appendingPathComponent("OldDir", isDirectory: true)
  let newDir = root.appendingPathComponent("NewDir", isDirectory: true)
  try fm.createDirectory(at: fakeHomeTrash, withIntermediateDirectories: true)
  try fm.createDirectory(at: oldDir, withIntermediateDirectories: true)
  try fm.createDirectory(at: newDir, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: root) }

  let journalURL = root.appendingPathComponent("operations.jsonl")
  let trashedPath = fakeHomeTrash.appendingPathComponent("report.pdf")
  let oldOriginal = oldDir.appendingPathComponent("report.pdf")

  // Simulate: 1) Cove trashed /OldDir/report.pdf -> .Trash/report.pdf,
  // 2) Cove emptied .Trash, 3) later Finder trashed a different report.pdf to the same Trash path.
  let records: [[String: String]] = [
    [
      "date": "2026-11-26T10:00:00Z",
      "operation": "done:trash",
      "source": oldOriginal.standardizedFileURL.path,
      "destination": trashedPath.standardizedFileURL.path,
    ],
    [
      "date": "2026-11-26T10:05:00Z",
      "operation": "done:empty-trash",
      "source": fakeHomeTrash.standardizedFileURL.path,
      "destination": "",
    ],
  ]
  let lines = try records.map { record -> String in
    let data = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
    return String(decoding: data, as: UTF8.self)
  }.joined(separator: "\n") + "\n"
  try Data(lines.utf8).write(to: journalURL)
  try Data("new".utf8).write(to: trashedPath)

  let ops = FileOperations(journalURL: journalURL)

  // Both single-item and batch lookup must stop at done:empty-trash and NOT resolve to OldDir/report.pdf.
  let single = await ops.originalLocationForTrashedItem(trashedPath, homeTrash: fakeHomeTrash)
  #expect(single == nil)

  let batch = await ops.originalLocationsForTrashedItems([trashedPath], homeTrash: fakeHomeTrash)
  #expect(batch.isEmpty)
}
