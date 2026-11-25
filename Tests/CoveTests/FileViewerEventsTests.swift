import AppKit
import Carbon
import Testing
@testable import Cove

@Test @MainActor func fileViewerEventsDecodeListsAndIgnoreRemoteURLs() throws {
  let url = URL(fileURLWithPath: "/tmp/日本語 space ' $()/file.txt")
  let descriptor = try #require(NSAppleEventDescriptor(descriptorType: typeFileURL, data: Data(url.absoluteString.utf8)))
  let list = NSAppleEventDescriptor.list()
  list.insert(descriptor, at: 1)
  list.insert(NSAppleEventDescriptor(string: "https://example.com/"), at: 2)
  let remote = try #require(NSAppleEventDescriptor(descriptorType: typeFileURL, data: Data("https://example.com/".utf8)))
  list.insert(remote, at: 3)
  #expect(FileViewerEvents.urls(from: list) == [url])
  #expect(FileViewerEvents.urls(from: NSAppleEventDescriptor.list()).isEmpty)
}
