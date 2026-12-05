import Foundation
import Testing
@testable import CoveCore

@Test func volumeCapacityCalculationMatchesExFATAndAPFS() {
  // ExFAT volumes report importantAvailable = 0 on macOS; raw available must be preserved.
  let exfat = VolumeInfo.computeCapacities(
    total: 2_048_379_060_224,
    rawAvailable: 173_625_311_232,
    importantAvailable: 0)
  #expect(exfat.total == 2_048_379_060_224)
  #expect(exfat.rawAvailable == 173_625_311_232)
  #expect(exfat.purgeable == 0)
  #expect(exfat.available == 173_625_311_232)
  #expect(exfat.used == 1_874_753_748_992)

  // APFS volumes include purgeable bytes when importantAvailable exceeds rawAvailable.
  let apfs = VolumeInfo.computeCapacities(
    total: 500_000_000_000,
    rawAvailable: 40_000_000_000,
    importantAvailable: 55_000_000_000)
  #expect(apfs.rawAvailable == 40_000_000_000)
  #expect(apfs.purgeable == 15_000_000_000)
  #expect(apfs.available == 55_000_000_000)
  #expect(apfs.used == 460_000_000_000)

  // Zero / negative values clamp safely without underflow.
  let clamped = VolumeInfo.computeCapacities(total: -10, rawAvailable: 50, importantAvailable: 100)
  #expect(clamped.total == 0)
  #expect(clamped.available == 0)
  #expect(clamped.used == 0)

  // Ejectability rule covers USB external SSDs/HDDs (where macOS reports ejectable=false, internal=false),
  // removable media, disk images, and network shares while always protecting root `/`.
  #expect(!VolumeInfo.canEject(
    mountURL: URL(fileURLWithPath: "/"), isRootFileSystem: true,
    isEjectable: false, isRemovable: false, isInternal: true, isLocal: true))
  #expect(VolumeInfo.canEject(
    mountURL: URL(fileURLWithPath: "/Volumes/ExternalSSD"), isRootFileSystem: false,
    isEjectable: false, isRemovable: false, isInternal: false, isLocal: true))
  #expect(VolumeInfo.canEject(
    mountURL: URL(fileURLWithPath: "/Volumes/SDCARD"), isRootFileSystem: false,
    isEjectable: true, isRemovable: true, isInternal: false, isLocal: true))
  #expect(VolumeInfo.canEject(
    mountURL: URL(fileURLWithPath: "/Volumes/NAS"), isRootFileSystem: false,
    isEjectable: false, isRemovable: false, isInternal: true, isLocal: false))
  #expect(!VolumeInfo.canEject(
    mountURL: URL(fileURLWithPath: "/Volumes/InternalData"), isRootFileSystem: false,
    isEjectable: false, isRemovable: false, isInternal: true, isLocal: true))
}

@Test func directoryServiceReadsVolumeAndItemInfoWithoutFollowingSymlinks() async throws {
  let service = DirectoryService()

  // Root mount point returns full volume metadata.
  let rootVol = try await service.volumeInfo(at: URL(fileURLWithPath: "/"))
  #expect(rootVol.mountURL.path == "/")
  #expect(!rootVol.name.isEmpty)
  #expect(!rootVol.format.isEmpty)
  #expect(rootVol.totalBytes > 0)
  #expect(rootVol.usedBytes >= 0 && rootVol.usedBytes <= rootVol.totalBytes)
  #expect(rootVol.availableBytes >= 0 && rootVol.availableBytes <= rootVol.totalBytes)
  #expect(rootVol.usedFraction >= 0 && rootVol.usedFraction <= 1)

  let rootItem = try await service.itemInfo(at: URL(fileURLWithPath: "/"))
  #expect(rootItem.kind == .volume)
  #expect(rootItem.isVolumeRoot)
  #expect(rootItem.volume?.mountURL.path == "/")

  // Regular file, folder, and symlink (pointing to "/") preserve kind without resolving the symlink as a volume.
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("cove-volinfo-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }

  let sampleFile = root.appendingPathComponent("note.txt")
  try Data("hello".utf8).write(to: sampleFile)
  let rootLink = root.appendingPathComponent("root-link")
  try FileManager.default.createSymbolicLink(atPath: rootLink.path, withDestinationPath: "/")

  let folderInfo = try await service.itemInfo(at: root)
  #expect(folderInfo.kind == .folder)
  #expect(!folderInfo.isVolumeRoot)
  #expect(folderInfo.volume != nil)

  let fileInfo = try await service.itemInfo(at: sampleFile)
  #expect(fileInfo.kind == .file)
  #expect(fileInfo.entry?.size == 5)
  #expect(fileInfo.volume != nil)

  let linkInfo = try await service.itemInfo(at: rootLink)
  #expect(linkInfo.kind == .symbolicLink)
  #expect(!linkInfo.isVolumeRoot)
  #expect(linkInfo.symlinkTarget == "/")
  #expect(linkInfo.volume != nil)

  // Non-file URLs are rejected safely.
  await #expect(throws: (any Error).self) {
    _ = try await service.volumeInfo(at: URL(string: "https://example.com/")!)
  }
}
