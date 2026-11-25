import CoveCore
import Foundation
import Testing
@testable import Cove

@Test @MainActor func inspectorModelSummarizesMultiSelectionAndReadsSymlinkTarget() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("cove-insp-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }

  let a = root.appendingPathComponent("a.txt")
  let b = root.appendingPathComponent("b.txt")
  let dir = root.appendingPathComponent("sub", isDirectory: true)
  let link = root.appendingPathComponent("shortcut")
  try Data("12345".utf8).write(to: a)
  try Data("1234567890".utf8).write(to: b)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
  try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "/tmp/example-target")

  let entries = [try FileEntry(url: a), try FileEntry(url: b), try FileEntry(url: dir), try FileEntry(url: link)]
  let model = InspectorModel()
  model.update(entries)
  #expect(model.selectionCount == 4)
  #expect(model.fileCount == 2)
  #expect(model.folderCount == 1)
  #expect(model.symlinkCount == 1)
  #expect(model.totalFileBytes == 15)
  #expect(model.commonParentPath == root.path)
  #expect(!model.showsPhotoMetadata)

  // Single symlink resolves destination string without following.
  model.update([entries[3]])
  for _ in 0..<50 where model.symlinkTarget == nil {
    try await Task.sleep(for: .milliseconds(10))
  }
  #expect(model.symlinkTarget == "/tmp/example-target")
  #expect(!model.showsPhotoMetadata)
}

@Test func paletteMatcherRanksTitleMatchesAboveKeywordAndPathMatches() {
  let exact = PaletteMatcher.score(title: "Home", detail: "Locations · /Users/a", keywords: "", query: "home", tokens: ["home"])
  let prefix = PaletteMatcher.score(title: "Home Backup", detail: "Locations · /Volumes/x", keywords: "", query: "home", tokens: ["home"])
  let keyword = PaletteMatcher.score(title: "Go to Folder", detail: "Command", keywords: "home directory", query: "home", tokens: ["home"])
  let pathOnly = PaletteMatcher.score(title: "Photos", detail: "Locations · /Users/home/Photos", keywords: "", query: "home", tokens: ["home"])
  let miss = PaletteMatcher.score(title: "Downloads", detail: "Locations · /Users/a/Downloads", keywords: "", query: "home", tokens: ["home"])

  #expect(exact != nil && prefix != nil && keyword != nil && pathOnly != nil && miss == nil)
  #expect(exact! > prefix!)
  #expect(prefix! > keyword!)
  #expect(keyword! > pathOnly!)
}

@Test @MainActor func statisticsAndHistoryFormattersSortAndDisplayClearly() {
  var stats = FolderStatistics()
  stats.files = 3
  stats.folders = 1
  stats.symbolicLinks = 2
  stats.bytes = 11_000
  stats.countsByExtension = ["txt": 2, "arw": 1]
  stats.bytesByExtension = ["txt": 1_000, "arw": 10_000]
  let summary = BrowserWindowController.formatStatisticsSummary(stats)
  let arwPos = summary.range(of: "ARW:")?.lowerBound
  let txtPos = summary.range(of: "TXT:")?.lowerBound
  #expect(arwPos != nil && txtPos != nil && arwPos! < txtPos!)

  let jsonl = """
  {"date":"2026-11-26T01:00:00Z","destination":"","operation":"begin:create-folder","source":"/tmp/a"}
  {"date":"2026-11-26T01:00:01Z","destination":"/tmp/b","operation":"done:rename","source":"/tmp/a"}
  """
  let formatted = BrowserWindowController.formatHistoryText(jsonl, rawMode: false)
  let lines = formatted.split(separator: "\n")
  #expect(lines.count == 2)
  #expect(lines[0].contains("✓ [done:rename]"))
  #expect(lines[0].contains("/tmp/a  →  /tmp/b"))
  #expect(lines[1].contains("⋯ [begin:create-folder]"))
  let raw = BrowserWindowController.formatHistoryText(jsonl, rawMode: true)
  #expect(raw.split(separator: "\n").first?.contains("done:rename") == true)
}
