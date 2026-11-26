import CoreServices
import Foundation
import Testing
@testable import CoveCore

@Test func directoryEventsIgnoreDeepRootAndHomeChanges() {
  let root = DirectoryEventScope(path: "/")
  #expect(root.affectsListing(eventPath: "/Applications", flags: 0))
  #expect(root.affectsListing(eventPath: "/", flags: 0))
  #expect(!root.affectsListing(eventPath: "/Users/example/Library/Caches/cache.png", flags: 0))
  #expect(!root.affectsListing(eventPath: "/private/var/log/system.log", flags: 0))
  let home = DirectoryEventScope(path: "/Users/example")
  #expect(home.affectsListing(eventPath: "/Users/example/new.jpg", flags: 0))
  #expect(home.affectsListing(eventPath: "/Users/example/Documents/", flags: 0))
  #expect(!home.affectsListing(eventPath: "/Users/example/Library/Caches/cache.png", flags: 0))
  #expect(!home.affectsListing(eventPath: "/Users/example2", flags: 0))
  let coalesced = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs)
  #expect(home.affectsListing(eventPath: "/Users", flags: coalesced))
  #expect(!home.affectsListing(eventPath: "/Users/example/Library/Caches", flags: coalesced))
  #expect(home.affectsListing(eventPath: "/unrelated", flags: FSEventStreamEventFlags(kFSEventStreamEventFlagUserDropped)))
  #expect(home.affectsListing(eventPath: "/Users/example", flags: FSEventStreamEventFlags(kFSEventStreamEventFlagRootChanged)))
  #expect(!home.affectsListing(eventPath: "/Users/example", flags: FSEventStreamEventFlags(kFSEventStreamEventFlagHistoryDone)))
}

@Test func backgroundSnapshotDetectsRealChangesOnly() async throws {
  let fixture = try Fixture()
  defer { fixture.cleanup() }
  let file = try fixture.write("photo.txt", "before")
  let service = DirectoryService()
  let before = try await service.entries(at: fixture.root)
  #expect(try await service.changedEntries(at: fixture.root, previous: before) == nil)
  try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: file.path)
  let modified = try #require(await service.changedEntries(at: fixture.root, previous: before))
  #expect(modified.count == 1 && modified[0].modified != before[0].modified)
  _ = try fixture.write("another.txt")
  let added = try #require(await service.changedEntries(at: fixture.root, previous: modified))
  #expect(added.count == 2)
  #expect(try await service.changedEntries(at: fixture.root, previous: added) == nil)
}

private actor DirectoryEventCounter {
  private(set) var count = 0
  func record() { count += 1 }
  func reset() { count = 0 }
}

@Test func realWatcherIgnoresDeepWritesButDetectsDirectChildren() async throws {
  let fixture = try Fixture()
  defer { fixture.cleanup() }
  let nested = fixture.root.appendingPathComponent("cache/nested")
  try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
  let file = try fixture.write("cache/nested/log.txt")
  let counter = DirectoryEventCounter()
  let watcher = try FolderWatcher(url: fixture.root) { Task { await counter.record() } }
  // Let setup events settle before exercising writes to an existing deep file.
  try await Task.sleep(for: .milliseconds(650))
  await counter.reset()
  for index in 0..<10 { try Data("log \(index)".utf8).write(to: file) }
  try await Task.sleep(for: .milliseconds(650))
  #expect(await counter.count == 0)
  _ = try fixture.write("visible.txt")
  for _ in 0..<20 {
    if await counter.count > 0 { break }
    try await Task.sleep(for: .milliseconds(100))
  }
  #expect(await counter.count > 0)
  withExtendedLifetime(watcher) {}
}

@Test func directoryEventsRefreshOnlyExpandedDescendantListings() {
  let scope = DirectoryEventScope(path: "/private/tmp/cove-watch-test")
  let expanded: Set<String> = ["Parent", "Parent/Nested"]
  #expect(scope.affectsExpandedListing(
    eventPath: "/tmp/cove-watch-test/Parent/Nested/photo.txt", flags: 0, expandedRelativePaths: expanded))
  #expect(!scope.affectsExpandedListing(
    eventPath: "/tmp/cove-watch-test/Parent/Closed/photo.txt", flags: 0, expandedRelativePaths: expanded))
  #expect(!scope.affectsExpandedListing(
    eventPath: "/tmp/cove-watch-test-other/Parent/Nested/photo.txt", flags: 0, expandedRelativePaths: expanded))
  #expect(scope.affectsExpandedListing(
    eventPath: "/tmp/cove-watch-test/Parent", flags: FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs),
    expandedRelativePaths: ["Parent/Nested"]))
}
