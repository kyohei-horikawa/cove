import Foundation
import Testing
@testable import CoveCore

@Test func pathCompletionPreservesRelativePathsAndOnlySuggestsDirectories() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  for name in ["photos one", "photos two", "日本語", ".hidden"] {
    try FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: false)
  }
  try Data().write(to: root.appendingPathComponent("photo.jpg"))
  try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("photos link"), withDestinationURL: root.appendingPathComponent("photos one"))
  let service = DirectoryService()
  #expect(try await service.completePath("pho", relativeTo: root) == ["photos one/", "photos two/"])
  #expect(try await service.completePath("./PHO", relativeTo: root) == ["./photos one/", "./photos two/"])
  #expect(try await service.completePath("日", relativeTo: root) == ["日本語/"])
  #expect(try await service.completePath(".", relativeTo: root) == [".hidden/"])
  #expect(try await service.completePath("~", relativeTo: root) == ["~/"])
  #expect(try await service.completePath("  ~  \n", relativeTo: root) == ["~/"])
  #expect(try await service.completePath("  " + root.path + "/pho", relativeTo: root) == [root.path + "/photos one/", root.path + "/photos two/"])
  #expect(try await service.completePath("photos ", relativeTo: root) == ["photos one/", "photos two/"])
  #expect(try await service.completePath("missing", relativeTo: root).isEmpty)
  #expect(try await service.completePath(root.path + "/pho", relativeTo: root) == [root.path + "/photos one/", root.path + "/photos two/"])
  #expect(try await service.completePath("", relativeTo: root) == ["photos one/", "photos two/", "日本語/"])
}

@Test func externalPathsGroupSelectionsAndDistinguishOpenFromReveal() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
  let folder = root.appendingPathComponent("日本語 space ' $()", isDirectory: true)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  let a = folder.appendingPathComponent("a.txt"), b = folder.appendingPathComponent(".hidden")
  try Data().write(to: a); try Data().write(to: b)
  let service = DirectoryService()
  let folderNoSlash = URL(fileURLWithPath: folder.path)
  #expect(try await service.openLocations(for: [folder]) == [OpenLocation(folder: folderNoSlash)])
  #expect(try await service.openLocations(for: [folder], revealing: true) == [OpenLocation(folder: URL(fileURLWithPath: root.path), selection: [folderNoSlash])])
  #expect(try await service.openLocations(for: [a, b, a]) == [OpenLocation(folder: folderNoSlash, selection: [a, b])])
  // Folder URL without isDirectory flag must still merge cleanly with a file in the same folder.
  #expect(try await service.openLocations(for: [folderNoSlash, a]) == [OpenLocation(folder: folderNoSlash, selection: [a])])
  #expect(try await service.openLocations(for: [folder, a]) == [OpenLocation(folder: folderNoSlash, selection: [a])])
  await #expect(throws: (any Error).self) { try await service.openLocations(for: [URL(string: "https://example.com/")!]) }
  await #expect(throws: (any Error).self) { try await service.openLocations(for: [folder.appendingPathComponent("missing")]) }
}
