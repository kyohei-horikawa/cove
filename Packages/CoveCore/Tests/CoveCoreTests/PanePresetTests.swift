import Foundation
import Testing
@testable import CoveCore

@Test func panePresetCatalogCrudValidationDuplicateReorderAndMigration() throws {
  var catalog = PanePresetCatalog()

  // Invalid inputs are rejected cleanly.
  #expect(throws: PanePresetError.invalidName) {
    try catalog.createPreset(name: "   ", layout: .single, folderPaths: ["/tmp"])
  }
  #expect(throws: PanePresetError.invalidFolderCount) {
    try catalog.createPreset(name: "Bad Count", layout: .columns, folderPaths: ["/tmp"])
  }
  #expect(throws: PanePresetError.invalidPath("relative/path")) {
    try catalog.createPreset(name: "Relative", layout: .single, folderPaths: ["relative/path"])
  }

  // Create 2-pane columns preset and 4-pane grid preset.
  let photo = try catalog.createPreset(
    name: "写真セレクト", layout: .columns, folderPaths: ["/Volumes/SSD/RAW/", "/Users/demo/Selected"])
  #expect(photo.folderPaths == ["/Volumes/SSD/RAW", "/Users/demo/Selected"])
  #expect(photo.paneMappings.map(\.paneIndex) == [0, 1])
  #expect(photo.folderSummary == "RAW · Selected")

  // Duplicate name is rejected case-insensitively.
  #expect(throws: PanePresetError.duplicateName("写真セレクト")) {
    try catalog.createPreset(name: "写真セレクト", layout: .single, folderPaths: ["/tmp"])
  }

  let quad = try catalog.createPreset(
    name: "4画面比較", layout: .grid,
    folderPaths: ["/Users/demo/A", "/Users/demo/B", "/Users/demo/C", "/Users/demo/D"])
  #expect(quad.paneMappings.map(\.paneIndex) == [0, 1, 2, 3])

  // Update layout & paths.
  let updated = try catalog.updatePreset(
    id: photo.id, name: "RAW現像", layout: .rows,
    folderPaths: ["/Volumes/SSD/RAW/Day1", "/Users/demo/Export"])
  #expect(updated.layout == .rows)
  #expect(catalog.preset(id: photo.id)?.name == "RAW現像")

  // Duplicate generates unique sequential copy right after source.
  let dup = try catalog.duplicatePreset(id: photo.id)
  #expect(dup.name == "RAW現像 2")
  #expect(catalog.presets.map(\.id) == [photo.id, dup.id, quad.id])

  // Reordering moves presets cleanly and refuses out-of-bounds no-ops.
  let movedUp = catalog.movePreset(id: quad.id, by: -1)
  #expect(movedUp)
  #expect(catalog.presets.map(\.id) == [photo.id, quad.id, dup.id])
  let movedOut = catalog.movePreset(id: photo.id, by: -1)
  #expect(!movedOut)

  // Path migration updates exact and descendant folder paths.
  let migrated = catalog.migratePath(from: "/Volumes/SSD/RAW", to: "/Volumes/SSD/RAW_2026")
  #expect(migrated)
  #expect(catalog.preset(id: photo.id)?.folderPaths[0] == "/Volumes/SSD/RAW_2026/Day1")
  #expect(catalog.preset(id: dup.id)?.folderPaths[0] == "/Volumes/SSD/RAW_2026/Day1")

  // JSON round-trip preserves order, layout, and paths.
  let data = try JSONEncoder().encode(catalog)
  let decoded = try JSONDecoder().decode(PanePresetCatalog.self, from: data)
  #expect(decoded == catalog)

  // Delete removes cleanly and returns false for unknown ID.
  let deleted = catalog.deletePreset(id: dup.id)
  let deletedMissing = catalog.deletePreset(id: UUID())
  #expect(deleted)
  #expect(!deletedMissing)
  #expect(catalog.presets.map(\.id) == [photo.id, quad.id])
}

@Test func panePresetCatalogSanitizesCorruptJSONGracefully() throws {
  let id1 = UUID()
  let id2 = UUID()
  let id3 = UUID()
  let corrupt = """
  {
    "presets": [
      {"id": "\(id1.uuidString)", "name": "  Valid  ", "layout": "columns", "folderPaths": ["/tmp/a/", "/tmp/b"]},
      {"id": "\(id1.uuidString)", "name": "DupID", "layout": "single", "folderPaths": ["/tmp"]},
      {"id": "\(id2.uuidString)", "name": "WrongCount", "layout": "grid", "folderPaths": ["/tmp/only-one"]},
      {"id": "\(id3.uuidString)", "name": "BadPath", "layout": "single", "folderPaths": ["relative"]}
    ]
  }
  """
  let catalog = try JSONDecoder().decode(PanePresetCatalog.self, from: Data(corrupt.utf8))
  #expect(catalog.presets.count == 1)
  #expect(catalog.presets[0].id == id1)
  #expect(catalog.presets[0].name == "Valid")
  #expect(catalog.presets[0].folderPaths == ["/tmp/a", "/tmp/b"])
}
