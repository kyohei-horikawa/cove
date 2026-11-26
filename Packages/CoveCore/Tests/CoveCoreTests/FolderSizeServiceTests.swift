import CoveCore
import Darwin
import Foundation
import Testing

@Test func folderSizeServiceMeasuresRecursivelySkipsSymlinksAndCachesWithInvalidation() async throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent("cove-foldersize-\(UUID().uuidString)")
  try fm.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: root) }

  let externalDir = root.appendingPathComponent("ExternalTarget", isDirectory: true)
  try fm.createDirectory(at: externalDir, withIntermediateDirectories: true)
  try Data(repeating: 0xAA, count: 4096).write(to: externalDir.appendingPathComponent("outside.bin"))

  let album = root.appendingPathComponent("Album", isDirectory: true)
  let nested = album.appendingPathComponent("RAW", isDirectory: true)
  let emptySub = album.appendingPathComponent("Empty", isDirectory: true)
  try fm.createDirectory(at: nested, withIntermediateDirectories: true)
  try fm.createDirectory(at: emptySub, withIntermediateDirectories: true)
  try Data(repeating: 0x01, count: 1200).write(to: album.appendingPathComponent("a.jpg"))
  try Data(repeating: 0x02, count: 3500).write(to: nested.appendingPathComponent("b.arw"))
  // Symlink cycle + symlink to external directory must NOT be followed.
  try fm.createSymbolicLink(at: nested.appendingPathComponent("cycle"), withDestinationURL: album)
  try fm.createSymbolicLink(at: album.appendingPathComponent("ext-link"), withDestinationURL: externalDir)

  // Measure directly and compare with DirectoryService.statistics.
  let measured = try #require(try FolderSizeService.measure(at: album, skipVolumeRoots: true))
  let stats = try await DirectoryService().statistics(at: album)
  #expect(measured.bytes == 4700)
  #expect(measured.bytes == stats.bytes)
  #expect(measured.fileCount == 2)
  #expect(measured.inaccessibleCount == 0)
  #expect(!measured.isPartial)

  // Symlink root must be refused.
  #expect(throws: CoveError.self) {
    _ = try FolderSizeService.measure(at: album.appendingPathComponent("ext-link"))
  }

  // Regular file root must be refused.
  #expect(throws: CoveError.self) {
    _ = try FolderSizeService.measure(at: album.appendingPathComponent("a.jpg"))
  }

  // Volume root `/` must be skipped when skipVolumeRoots is true.
  let rootSkipped = try FolderSizeService.measure(at: URL(fileURLWithPath: "/"), skipVolumeRoots: true)
  #expect(rootSkipped == nil)

  // Unreadable subdirectory counts as partial without failing the parent walk.
  let lockedSub = album.appendingPathComponent("Locked", isDirectory: true)
  try fm.createDirectory(at: lockedSub, withIntermediateDirectories: true)
  try Data(repeating: 0x03, count: 500).write(to: lockedSub.appendingPathComponent("secret.bin"))
  chmod(lockedSub.path, 0o000)
  defer { chmod(lockedSub.path, 0o700) }
  let partial = try #require(try FolderSizeService.measure(at: album, skipVolumeRoots: true))
  #expect(partial.bytes == 4700)
  #expect(partial.inaccessibleCount >= 1)
  #expect(partial.isPartial)
  chmod(lockedSub.path, 0o700)

  // Caching + modification date miss + ancestor invalidation.
  let service = FolderSizeService(maxConcurrent: 2, maxCacheEntries: 16)
  let mod1 = Date(timeIntervalSince1970: 1_700_000_000)
  let first = try #require(try await service.size(for: album, modified: mod1, skipVolumeRoots: true))
  #expect(first.bytes == 5200)
  #expect(await service.cachedSize(for: album, modified: mod1) == first)
  #expect(await service.cachedSize(for: album, modified: mod1.addingTimeInterval(1)) == nil)

  // Add another file and invalidate via a descendant path -> ancestor cache entry must clear.
  try Data(repeating: 0x04, count: 800).write(to: nested.appendingPathComponent("c.jpg"))
  await service.invalidate(affecting: [nested.appendingPathComponent("c.jpg")])
  #expect(await service.cachedSize(for: album, modified: mod1) == nil)
  let refreshed = try #require(try await service.size(for: album, modified: mod1, skipVolumeRoots: true))
  #expect(refreshed.bytes == 6000)
}

@Test func directoryServiceSortsFoldersByComputedSizeWithUnknownLast() async throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent("cove-foldersort-\(UUID().uuidString)")
  try fm.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: root) }

  let small = root.appendingPathComponent("Small", isDirectory: true)
  let big = root.appendingPathComponent("Big", isDirectory: true)
  let pending = root.appendingPathComponent("Pending", isDirectory: true)
  let file = root.appendingPathComponent("note.txt")
  for dir in [small, big, pending] {
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
  }
  try Data(repeating: 0x11, count: 50).write(to: file)

  let service = DirectoryService()
  let entries = try await service.entries(at: root)
  let sizes: [String: Int64] = [
    small.standardizedFileURL.path: 1_000,
    big.standardizedFileURL.path: 9_000,
  ]

  let asc = try await service.sorted(entries: entries, by: "size", ascending: true, folderSizes: sizes)
  #expect(asc.map(\.name) == ["Small", "Big", "Pending", "note.txt"])

  let desc = try await service.sorted(entries: entries, by: "size", ascending: false, folderSizes: sizes)
  #expect(desc.map(\.name) == ["Big", "Small", "Pending", "note.txt"])
}
