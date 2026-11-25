import Foundation

public struct OpenLocation: Equatable, Sendable {
  public let folder: URL
  public var selection: [URL]
  public init(folder: URL, selection: [URL] = []) {
    self.folder = folder; self.selection = selection
  }
}

extension DirectoryService {
  /// Validate incoming paths off the UI thread before changing a pane.
  public func openLocations(for urls: [URL], revealing: Bool = false) throws -> [OpenLocation] {
    var locations: [OpenLocation] = []
    for original in urls {
      try Task.checkCancellation()
      guard original.isFileURL else { throw CoveError.unsupported("ローカルのパスを指定してください。") }
      let url = URL(fileURLWithPath: original.standardizedFileURL.path)
      let entry = try FileEntry(url: url)
      let reveal = !entry.isDirectory || (revealing && url.path != "/")
      let folder = reveal ? URL(fileURLWithPath: url.deletingLastPathComponent().standardizedFileURL.path) : url
      let selection = reveal ? [url] : []
      if let index = locations.firstIndex(where: { $0.folder.path == folder.path }) {
        for item in selection where !locations[index].selection.contains(where: { $0.path == item.path }) {
          locations[index].selection.append(item)
        }
      } else { locations.append(OpenLocation(folder: folder, selection: selection)) }
    }
    return locations
  }
}
