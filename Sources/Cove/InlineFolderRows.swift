import CoveCore
import Foundation

enum InlineFolderListing {
  case loaded([FileEntry])
  case unavailable

  var statusKey: String? {
    switch self {
    case .loaded(let entries): entries.isEmpty ? "このフォルダは空です" : nil
    case .unavailable: "このフォルダを読み込めません"
    }
  }
}

struct InlineFolderRows {
  var entries: [FileEntry] = []
  var depths: [URL: Int] = [:]
  var listings: [URL: InlineFolderListing] = [:]

  mutating func retainMatches(_ kind: FileKindFilter, tag: TagFilterMatcher = .all) throws -> Int {
    let expandedParents = Set(listings.keys)
    var parents: Set<String> = []
    var matchingCount = 0
    var retained: [FileEntry] = []
    for entry in entries.reversed() {
      try Task.checkCancellation()
      // Under "Untagged", expanded parent folders act as hierarchy containers unless explicitly filtering for folders.
      let isExpandedContainer = tag.filter == .untagged && kind != .folders && expandedParents.contains(entry.url)
      let matches = !isExpandedContainer && kind.includes(entry) && tag.includes(entry)
      if matches { matchingCount += 1 }
      guard matches || parents.contains(entry.url.path) else {
        depths.removeValue(forKey: entry.url)
        continue
      }
      retained.append(entry)
      if depths[entry.url] != nil {
        parents.insert(entry.url.deletingLastPathComponent().path)
      }
    }
    entries = retained.reversed()
    return matchingCount
  }

  static func build(
    roots: [FileEntry], rootFolder: URL, expanded: Set<URL>, cached: [URL: InlineFolderListing],
    service: DirectoryService, includingHidden: Bool, sortKey: String?, ascending: Bool,
    folderSizes: [String: Int64]
  ) async throws -> Self {
    guard !expanded.isEmpty else { return Self(entries: roots) }

    var result = Self()
    var pending = [(entries: roots[...], depth: 0)]
    while let group = pending.popLast() {
      try Task.checkCancellation()
      var siblings = group.entries
      while let entry = siblings.popFirst() {
        try Task.checkCancellation()
        result.entries.append(entry)
        if group.depth > 0 { result.depths[entry.url] = group.depth }
        guard entry.isDirectory, !entry.isSymbolicLink, expanded.contains(entry.url) else { continue }

        let listing: InlineFolderListing
        if let previous = cached[entry.url] {
          listing = previous
        } else {
          do {
            let children = try await service.entries(
              inChildFolder: entry.url, of: rootFolder, includingHidden: includingHidden)
            listing = .loaded(children)
          } catch {
            try Task.checkCancellation()
            listing = .unavailable
          }
        }
        result.listings[entry.url] = listing
        guard case .loaded(let children) = listing, !children.isEmpty else { continue }
        let ordered: [FileEntry]
        if let sortKey, sortKey != "name" || !ascending {
          ordered = try await service.sorted(
            entries: children, by: sortKey, ascending: ascending, folderSizes: folderSizes)
        } else {
          ordered = children
        }
        pending.append((siblings, group.depth))
        pending.append((ordered[...], group.depth + 1))
        break
      }
    }
    return result
  }
}
