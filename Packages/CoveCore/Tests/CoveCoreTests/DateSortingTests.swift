import Foundation
import Testing
@testable import CoveCore

@Test func creationAndModificationDatesSortIndependently() async throws {
  let fixture = try Fixture()
  defer { fixture.cleanup() }
  let a = try fixture.write("a.txt")
  let b = try fixture.write("b.txt")
  let origin = Date(timeIntervalSince1970: 946_684_800)
  try FileManager.default.setAttributes([
    .creationDate: origin.addingTimeInterval(86_400), .modificationDate: origin.addingTimeInterval(172_800),
  ], ofItemAtPath: a.path)
  try FileManager.default.setAttributes([
    .creationDate: origin, .modificationDate: origin.addingTimeInterval(259_200),
  ], ofItemAtPath: b.path)
  let service = DirectoryService()
  let entries = try await service.entries(at: fixture.root)
  #expect(entries.allSatisfy { $0.created != nil && $0.modified != nil })
  #expect(try await service.sorted(entries: entries, by: "created", ascending: true).map(\.name) == ["b.txt", "a.txt"])
  #expect(try await service.sorted(entries: entries, by: "created", ascending: false).map(\.name) == ["a.txt", "b.txt"])
  #expect(try await service.sorted(entries: entries, by: "modified", ascending: true).map(\.name) == ["a.txt", "b.txt"])
}
