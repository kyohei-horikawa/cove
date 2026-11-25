import Foundation
import Testing
@testable import CoveCore

@Test func favoritesAcceptOnlyDirectoriesWithoutFollowingLinks() throws {
  let base = FileManager.default.temporaryDirectory.appendingPathComponent("cove-favorites-" + UUID().uuidString)
  try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: base) }
  let folder = base.appendingPathComponent("日本語 space")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
  let file = base.appendingPathComponent("photo.jpg")
  try Data("fixture".utf8).write(to: file)
  let link = base.appendingPathComponent("folder-link")
  try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
  let missing = base.appendingPathComponent("missing")
  let remote = URL(string: "https://example.com/folder")!
  let result = FavoriteFolders.validate([folder, folder, file, link, missing, remote])
  #expect(result.urls == [folder.standardizedFileURL])
  #expect(result.rejectedCount == 4)
  #expect(try Data(contentsOf: file) == Data("fixture".utf8))
  #expect(FavoriteFolders.validate([]).urls.isEmpty)
}
