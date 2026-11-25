import Foundation

public actor DirectoryService: DirectoryListing, FileSearching {
  public init() {}
  public func entries(at folder: URL, includingHidden: Bool = false) throws -> [FileEntry] {
    return try autoreleasepool {
      try Task.checkCancellation()
      let keys: [URLResourceKey] = [
        .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey,
        .creationDateKey,
      ]
      let urls = try FileManager.default.contentsOfDirectory(
        at: folder, includingPropertiesForKeys: keys,
        options: includingHidden ? [] : [.skipsHiddenFiles])
      var result: [FileEntry] = []
      result.reserveCapacity(urls.count)
      for url in urls {
        try Task.checkCancellation()
        do { result.append(try FileEntry(url: url)) } catch let error as CocoaError
          where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile
        { continue } catch let error as NSError
          where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT)
        { continue }
      }
      result.sort { a, b in
        if a.isDirectory != b.isDirectory { return a.isDirectory }
        return autoreleasepool { a.name.localizedStandardCompare(b.name) == .orderedAscending }
      }
      return result
    }
  }
  /// Keep snapshot comparison off the UI thread, including for large directories.
  public func changedEntries(at folder: URL, includingHidden: Bool = false, previous: [FileEntry]) throws -> [FileEntry]? {
    let current = try entries(at: folder, includingHidden: includingHidden)
    guard current.count == previous.count else { return current }
    for (new, old) in zip(current, previous) {
      try Task.checkCancellation()
      if new != old { return current }
    }
    return nil
  }
  public func search(in entries: [FileEntry], query: String, regularExpression: Bool = false) throws
    -> [FileEntry]
  {
    return try autoreleasepool {
      guard !query.isEmpty else { return entries }
      let regex =
        regularExpression
        ? try NSRegularExpression(pattern: query, options: [.caseInsensitive]) : nil
      return try entries.filter { entry in
        try Task.checkCancellation()
        if let regex {
          return regex.firstMatch(
            in: entry.name, range: NSRange(entry.name.startIndex..., in: entry.name)) != nil
        }
        return autoreleasepool { entry.name.localizedCaseInsensitiveContains(query) }
      }
    }
  }
  public func sorted(entries: [FileEntry], by key: String, ascending: Bool) throws -> [FileEntry] {
    try autoreleasepool {
      try entries.sorted { a, b in
        try Task.checkCancellation()
        if a.isDirectory != b.isDirectory { return a.isDirectory }
        let comparison: ComparisonResult = autoreleasepool {
          switch key {
          case "size":
            if a.isDirectory && b.isDirectory { return .orderedSame }
            return a.size == b.size
              ? .orderedSame
              : a.size < b.size ? .orderedAscending : .orderedDescending
          case "modified": return (a.modified ?? .distantPast).compare(b.modified ?? .distantPast)
          case "created": return (a.created ?? .distantPast).compare(b.created ?? .distantPast)
          case "kind": return a.kind.localizedStandardCompare(b.kind)
          default: return a.name.localizedStandardCompare(b.name)
          }
        }
        if comparison == .orderedSame {
          return autoreleasepool { a.name.localizedStandardCompare(b.name) == .orderedAscending }
        }
        return ascending ? comparison == .orderedAscending : comparison == .orderedDescending
      }
    }
  }
  public func statistics(at folder: URL) throws -> FolderStatistics {
    return try autoreleasepool {
      var result = FolderStatistics()
      guard
        try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]).isSymbolicLink
          != true
      else { throw CoveError.unsupported("リンク先の再帰走査は行いません。") }
      var pending = [folder]
      while let directory = pending.popLast() {
        try Task.checkCancellation()
        let children: [URL]
        do {
          children = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey],
            options: [])
        } catch {
          if directory == folder { throw error }
          result.inaccessible.append(directory.path)
          continue
        }
        for child in children {
          try Task.checkCancellation()
          do {
            let entry = try FileEntry(url: child)
            if entry.isSymbolicLink {
              result.symbolicLinks += 1
            } else if entry.isDirectory {
              result.folders += 1
              pending.append(child)
            } else {
              result.files += 1
              result.bytes += entry.size
              let ext = entry.fileExtension.isEmpty ? "(なし)" : entry.fileExtension
              result.countsByExtension[ext, default: 0] += 1
              result.bytesByExtension[ext, default: 0] += entry.size
            }
          } catch { result.inaccessible.append(child.path) }
        }
      }
      return result
    }
  }
}
