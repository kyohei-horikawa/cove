import Foundation
import Testing
@testable import CoveCore

@Test func photoKindFilterCombinesWithNameAndExcludesLinks() async throws {
  let fixture = try Fixture()
  defer { fixture.cleanup() }
  for name in ["DSC001.ARW", "DSC001.JPG", "DSC002.jpeg", "DSC001.xmp", "scene.MOV", "other.png"] {
    _ = try fixture.write(name)
  }
  try FileManager.default.createDirectory(at: fixture.root.appendingPathComponent("folder.ARW"), withIntermediateDirectories: false)
  try FileManager.default.createSymbolicLink(at: fixture.root.appendingPathComponent("link.ARW"), withDestinationURL: fixture.root.appendingPathComponent("DSC001.ARW"))
  let service = DirectoryService()
  let entries = try await service.entries(at: fixture.root)
  #expect(try await service.filtered(in: entries, query: "", kind: .raw).map(\.name) == ["DSC001.ARW"])
  #expect(try await service.filtered(in: entries, query: "001", kind: .jpeg).map(\.name) == ["DSC001.JPG"])
  #expect(try await service.filtered(in: entries, query: "", kind: .images).count == 4)
  #expect(try await service.filtered(in: entries, query: "", kind: .videos).map(\.name) == ["scene.MOV"])
  #expect(try await service.filtered(in: entries, query: "", kind: .folders).map(\.name) == ["folder.ARW"])
  #expect(try await service.filtered(in: entries, query: "", kind: .sidecars).map(\.name) == ["DSC001.xmp"])
  #expect(try await service.filtered(in: entries, query: "", kind: .all).count == 8)
}
