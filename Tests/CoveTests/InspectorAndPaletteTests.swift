import AppKit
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

  // Updating with identical entries preserves resolved symlinkTarget instead of clearing & reloading.
  model.update([entries[3]])
  #expect(model.symlinkTarget == "/tmp/example-target")

  // clear() resets all selection fields so re-expanding a collapsed inspector never shows stale data.
  model.clear()
  #expect(model.entry == nil)
  #expect(model.entries.isEmpty)
  #expect(model.selectionCount == 0)
  #expect(model.symlinkTarget == nil)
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

  // Raw JSONL mode caps huge logs at 1000 lines with a summary header.
  let huge = (0..<1205).map { "{\"n\":\($0)}" }.joined(separator: "\n")
  let cappedRaw = BrowserWindowController.formatHistoryText(huge, rawMode: true)
  #expect(cappedRaw.split(separator: "\n").count == 1001)
  #expect(cappedRaw.contains("1,000"))
}

@Test @MainActor func leadingGridLayoutPacksRowsFromLeadingEdgeWithFixedSpacing() throws {
  final class StubDataSource: NSObject, NSCollectionViewDataSource {
    let count: Int
    init(count: Int) { self.count = count }
    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { count }
    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
      NSCollectionViewItem()
    }
  }
  let layout = LeadingGridLayout()
  layout.itemSize = LeadingGridLayout.tileSize(for: 30) // 120x164
  layout.minimumInteritemSpacing = 12
  layout.minimumLineSpacing = 12
  layout.sectionInset = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
  let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 500, height: 600))
  let grid = NSCollectionView(frame: NSRect(x: 0, y: 0, width: 500, height: 600))
  grid.collectionViewLayout = layout
  let source = StubDataSource(count: 5)
  grid.dataSource = source
  scroll.documentView = grid
  let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 600),
    styleMask: [.titled], backing: .buffered, defer: false)
  window.contentView = scroll
  grid.reloadData()
  layout.prepare()
  window.layoutIfNeeded()

  let attrs = layout.layoutAttributesForElements(in: NSRect(x: 0, y: 0, width: 500, height: 600))
    .sorted { ($0.indexPath?.item ?? 0) < ($1.indexPath?.item ?? 0) }
  try #require(attrs.count == 5)
  // Row 1: items 0, 1, 2 at x = 12, 144, 276 (3 * 120 + 2 * 12 + 24 = 408 <= 500, 4 items would need 540 > 500)
  #expect(abs(attrs[0].frame.origin.x - 12) < 0.5)
  #expect(abs(attrs[1].frame.origin.x - 144) < 0.5)
  #expect(abs(attrs[2].frame.origin.x - 276) < 0.5)
  // Row 2: items 3, 4 restart at x = 12, 144
  #expect(abs(attrs[3].frame.origin.x - 12) < 0.5)
  #expect(abs(attrs[4].frame.origin.x - 144) < 0.5)
  #expect(attrs[3].frame.origin.y > attrs[0].frame.origin.y)
}
