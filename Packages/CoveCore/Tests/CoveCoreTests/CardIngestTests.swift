import Foundation
import Testing
@testable import CoveCore

private struct IngestFixture {
  let root: URL
  let dcim: URL
  let ssd: URL
  let hdd: URL
  init() throws {
    root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent("cove-ingest-\(UUID().uuidString)")
    dcim = root.appendingPathComponent("card/DCIM")
    ssd = root.appendingPathComponent("ssd/Photos")
    hdd = root.appendingPathComponent("hdd")
    try FileManager.default.createDirectory(at: dcim, withIntermediateDirectories: true)
  }
  func clean() { try? FileManager.default.removeItem(at: root) }
  func photo(_ name: String, bytes: Data = Data("RAW-test-fixture".utf8)) throws -> URL {
    let url = dcim.appendingPathComponent(name)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try bytes.write(to: url)
    return url
  }
  var request: CardIngestRequest {
    .init(dcim: dcim, ssdRoot: ssd, hddRoot: hdd, eventName: "261113 fromis_9 Tokyo")
  }
  var service: CardIngestService {
    CardIngestService(mountValidator: { path in
      #expect(!Thread.isMainThread)
      guard path.path.hasPrefix(root.path + "/") else { throw CardIngestError.unmounted(path.path) }
    })
  }
}
private actor IngestProgressLog {
  var values: [CardIngestProgress] = []
  func append(_ value: CardIngestProgress) { values.append(value) }
}

@Test func cardIngestCreatesExactFoldersNamesAndPreservesDatesWithoutTouchingCard() async throws {
  let f = try IngestFixture(); defer { f.clean() }
  let b = try f.photo("101MSDCF/nested/DSC02.arw", bytes: Data([2, 3]))
  let a = try f.photo("100MSDCF/DSC01.ARW", bytes: Data([1, 2, 3]))
  _ = try f.photo("100MSDCF/ignore.JPG")
  let date = Date(timeIntervalSince1970: 1_600_000_000)
  try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: a.path)
  let log = IngestProgressLog()
  let result = try await f.service.run(f.request) { await log.append($0) }
  #expect(result.copied == 2 && result.skipped == 0)
  #expect(result.folders.map(\.path) == [
    f.ssd.appendingPathComponent(f.request.eventName).path,
    f.hdd.appendingPathComponent("data/" + f.request.eventName).path,
    f.hdd.appendingPathComponent("developped/" + f.request.eventName).path,
    f.hdd.appendingPathComponent("developp-logo/" + f.request.eventName).path,
  ])
  for folder in result.folders { #expect(FileManager.default.fileExists(atPath: folder.path)) }
  let dest = try #require(result.destination)
  let copied = dest.appendingPathComponent("100MSDCF_DSC01.ARW")
  #expect(try Data(contentsOf: copied) == Data(contentsOf: a))
  #expect(try Data(contentsOf: dest.appendingPathComponent("nested_DSC02.arw")) == Data(contentsOf: b))
  #expect(try FileManager.default.attributesOfItem(atPath: copied.path)[.modificationDate] as? Date == date)
  #expect(try FileManager.default.contentsOfDirectory(atPath: dest.path).count == 2)
  #expect(try Data(contentsOf: a) == Data([1, 2, 3]))
  let updates = await log.values
  #expect(updates.first?.total == 2)
  #expect(updates.compactMap(\.currentFile).first == "DSC01.ARW")
  #expect(updates.last == CardIngestProgress(copied: 2, skipped: 0, total: 2))
}

@Test func cardIngestResumesOnlyByteIdenticalFilesAndStopsBeforeOverwrite() async throws {
  let f = try IngestFixture(); defer { f.clean() }
  let source = try f.photo("100/A.ARW", bytes: Data([1, 2, 3]))
  let first = try await f.service.run(f.request)
  let second = try await f.service.run(f.request)
  #expect(second.copied == 0 && second.skipped == 1)
  let dest = try #require(first.destination).appendingPathComponent("100_A.ARW")
  try Data([1, 2, 4]).write(to: dest) // Same length, different last byte.
  _ = try f.photo("200/B.ARW")
  await #expect(throws: CardIngestError.collision(dest.path)) { try await f.service.run(f.request) }
  #expect(try Data(contentsOf: dest) == Data([1, 2, 4]))
  #expect(try Data(contentsOf: source) == Data([1, 2, 3]))
  #expect(!FileManager.default.fileExists(atPath: dest.deletingLastPathComponent().appendingPathComponent("200_B.ARW").path))
}

@Test func cardIngestActuallyVerifiesCopiedBytesAndRemovesFailedCopy() async throws {
  let f = try IngestFixture(); defer { f.clean() }
  let source = try f.photo("100/A.ARW", bytes: Data(repeating: 7, count: 2_100_000))
  let service = CardIngestService(mountValidator: { _ in }, afterCopy: { _, dest in
    let handle = try FileHandle(forWritingTo: dest)
    try handle.seek(toOffset: 1_100_000)
    try handle.write(contentsOf: Data([8]))
    try handle.close()
  })
  await #expect(throws: CardIngestError.verification(source.path)) { try await service.run(f.request) }
  let target = f.ssd.appendingPathComponent(f.request.eventName + "/100_A.ARW")
  #expect(!FileManager.default.fileExists(atPath: target.path))
  #expect(try Data(contentsOf: source) == Data(repeating: 7, count: 2_100_000))
  #expect(try await f.service.run(f.request).copied == 1)
}

@Test func cardIngestRejectsMissingMountBeforeCreatingAnyFolders() async throws {
  let f = try IngestFixture(); defer { f.clean() }
  let service = CardIngestService(mountValidator: { path in
    if path == f.hdd { throw CardIngestError.unmounted(path.path) }
  })
  await #expect(throws: CardIngestError.unmounted(f.hdd.path)) { try await service.run(f.request) }
  #expect(!FileManager.default.fileExists(atPath: f.ssd.path))
  #expect(!FileManager.default.fileExists(atPath: f.hdd.path))
  #expect(throws: CardIngestError.self) {
    try CardIngestService.validateMountedDestination(URL(fileURLWithPath: "/Volumes/Cove-Missing-\(UUID().uuidString)/Photos"))
  }
  #expect(throws: CardIngestError.self) { try CardIngestService.validateMountedDestination(f.ssd) }
}

@Test func cardIngestHDDOnlyNeedsNeitherSSDNorCardAndSSDOnlyNeedsNoHDD() async throws {
  let f = try IngestFixture(); defer { f.clean() }
  let request = CardIngestRequest(hddRoot: f.hdd, eventName: "home", ssdOnly: true, mode: .hddFoldersOnly)
  let result = try await f.service.run(request)
  #expect(result.destination == nil && result.folders.count == 3 && result.copied == 0)
  #expect(!FileManager.default.fileExists(atPath: f.ssd.path))
  for folder in result.folders { #expect(FileManager.default.fileExists(atPath: folder.path)) }
  var ssdOnly = f.request; ssdOnly.ssdOnly = true; ssdOnly.hddRoot = nil
  let only = try await f.service.run(ssdOnly)
  #expect(only.folders.count == 1 && only.copied == 0)
}

@Test func cardIngestSkipsSymlinksAndRejectsLinkedDestinationsAndUnsafeNames() async throws {
  let f = try IngestFixture(); defer { f.clean() }
  let source = try f.photo("100/A.ARW")
  try FileManager.default.createSymbolicLink(atPath: f.dcim.appendingPathComponent("alias").path,
                                            withDestinationPath: source.deletingLastPathComponent().path)
  try FileManager.default.createSymbolicLink(atPath: f.dcim.appendingPathComponent("link.ARW").path,
                                            withDestinationPath: source.path)
  #expect(try await f.service.run(f.request).copied == 1)
  let linked = f.ssd.appendingPathComponent("linked")
  try FileManager.default.createSymbolicLink(atPath: linked.path, withDestinationPath: f.hdd.path)
  var request = f.request; request.eventName = "linked"
  await #expect(throws: CardIngestError.self) { try await f.service.run(request) }
  for name in ["", " ", ".", "..", "a/b", "bad\nname"] { #expect(!CardIngestService.validEventName(name)) }
  #expect(CardIngestService.validEventName("261113 fromis_9 Tokyo"))
  var insideCard = f.request; insideCard.ssdRoot = f.dcim.appendingPathComponent("output")
  await #expect(throws: CardIngestError.self) { try await f.service.run(insideCard) }
}

@Test func cardIngestCancellationKeepsVerifiedFilesAndCanResume() async throws {
  let f = try IngestFixture(); defer { f.clean() }
  _ = try f.photo("100/A.ARW"); _ = try f.photo("100/B.ARW")
  await #expect(throws: CancellationError.self) {
    try await f.service.run(f.request) { state in
      if state.copied == 1 { withUnsafeCurrentTask { $0?.cancel() } }
    }
  }
  let resumed = try await f.service.run(f.request)
  #expect(resumed.copied == 1 && resumed.skipped == 1)
}

@Test func cardIngestCancellationDuringCopyRemovesUnverifiedFile() async throws {
  let f = try IngestFixture(); defer { f.clean() }
  _ = try f.photo("100/A.ARW")
  let service = CardIngestService(mountValidator: { _ in }, afterCopy: { _, _ in
    withUnsafeCurrentTask { $0?.cancel() }
  })
  await #expect(throws: CancellationError.self) { try await service.run(f.request) }
  #expect(try FileManager.default.contentsOfDirectory(atPath: f.ssd.appendingPathComponent(f.request.eventName).path).isEmpty)
}

@Test func cardIngestFindsDCIMOnlyOnProvidedVolumes() throws {
  let f = try IngestFixture(); defer { f.clean() }
  #expect(CardIngestService.discoverDCIM(mountedVolumes: [f.hdd, f.dcim.deletingLastPathComponent()]).map { $0.standardizedFileURL.path } == [f.dcim.standardizedFileURL.path])
}

@Test func cardIngestAcceptsRealMountedVolumeAndRejectsItAfterDetach() async throws {
  let f = try IngestFixture(); defer { f.clean() }
  let name = "CoveIngest-" + UUID().uuidString
  let mount = URL(fileURLWithPath: "/Volumes").appendingPathComponent(name)
  let image = f.root.appendingPathComponent("ingest.dmg")
  func hdiutil(_ arguments: [String]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run(); process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
  }
  try hdiutil(["create", "-size", "4m", "-fs", "HFS+", "-volname", name, image.path])
  try hdiutil(["attach", "-nobrowse", image.path])
  var attached = true
  defer { if attached { try? hdiutil(["detach", mount.path]) } }
  _ = try f.photo("100/A.ARW")
  let request = CardIngestRequest(dcim: f.dcim, ssdRoot: mount.appendingPathComponent("Photos"),
                                  hddRoot: mount.appendingPathComponent("Archive"), eventName: "Event")
  try CardIngestService.validateMountedDestination(try #require(request.ssdRoot))
  let result = try await CardIngestService().run(request)
  #expect(result.copied == 1 && result.folders.count == 4)
  #expect(try await CardIngestService().run(request).skipped == 1)
  try hdiutil(["detach", mount.path]); attached = false
  await #expect(throws: CardIngestError.unmounted(mount.path)) { try await CardIngestService().run(request) }
  #expect(!FileManager.default.fileExists(atPath: mount.path))
}

@Test func cardIngestFailedVerificationDoesNotDeleteAnUnrelatedReplacement() async throws {
  let f = try IngestFixture(); defer { f.clean() }
  let source = try f.photo("100/A.ARW")
  let replacement = Data("unrelated replacement".utf8)
  let service = CardIngestService(mountValidator: { _ in }, afterCopy: { _, target in
    try FileManager.default.removeItem(at: target)
    try replacement.write(to: target)
  })
  await #expect(throws: CardIngestError.verification(source.standardizedFileURL.path)) {
    try await service.run(f.request)
  }
  let target = f.ssd.appendingPathComponent(f.request.eventName + "/100_A.ARW")
  #expect(try Data(contentsOf: target) == replacement)
}
