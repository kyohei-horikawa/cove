import Foundation

/// Validate a drop off the UI thread. Never follow links or enumerate contents.
public struct FavoriteFolders: Sendable {
  public let urls: [URL]
  public let rejectedCount: Int
  public static func validate(_ candidates: [URL]) -> FavoriteFolders {
    var seen = Set<String>()
    var urls: [URL] = []
    var rejected = 0
    for candidate in candidates {
      guard candidate.isFileURL else { rejected += 1; continue }
      let url = candidate.standardizedFileURL
      guard seen.insert(url.path).inserted else { continue }
      guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
            values.isDirectory == true, values.isSymbolicLink != true else {
        rejected += 1
        continue
      }
      urls.append(url)
    }
    return FavoriteFolders(urls: urls, rejectedCount: rejected)
  }
}
