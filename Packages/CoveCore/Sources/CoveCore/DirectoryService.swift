import Foundation

public actor DirectoryService: DirectoryListing, FileSearching {
  private let iPhone: IPhoneBrowser
  public init(iPhone: IPhoneBrowser = .shared) { self.iPhone = iPhone }
  public func entries(at folder: URL, includingHidden: Bool = false) throws -> [FileEntry] {
    if let remote = try iPhone.entries(at: folder, includingHidden: includingHidden) {
      return remote
    }
    return try autoreleasepool {
      try Task.checkCancellation()
      let keys: [URLResourceKey] = [
        .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey,
        .creationDateKey,
      ]
      let normalizedFolder = URL(fileURLWithPath: folder.standardizedFileURL.path)
      let urls = try FileManager.default.contentsOfDirectory(
        at: folder, includingPropertiesForKeys: keys,
        options: includingHidden ? [] : [.skipsHiddenFiles])
      var result: [FileEntry] = []
      result.reserveCapacity(urls.count)
      for url in urls {
        try Task.checkCancellation()
        let displayURL = normalizedFolder.appendingPathComponent(url.lastPathComponent)
        do { result.append(try FileEntry(url: url, displayURL: displayURL)) } catch let error as CocoaError
          where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile
            || error.code == .fileReadNoPermission
        { continue } catch let error as NSError
          where error.domain == NSPOSIXErrorDomain
            && [Int(ENOENT), Int(ESTALE), Int(EACCES), Int(EPERM)].contains(error.code)
        { continue }
      }
      result.sort { a, b in
        if a.isDirectory != b.isDirectory { return a.isDirectory }
        let nameOrder = autoreleasepool { a.name.localizedStandardCompare(b.name) }
        if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
        return autoreleasepool { a.url.path.localizedStandardCompare(b.url.path) == .orderedAscending }
      }
      return result
    }
  }
  /// The pane's root can be a user-chosen link. Inline expansion never traverses links below it.
  public func entries(inChildFolder folder: URL, of root: URL, includingHidden: Bool) throws -> [FileEntry] {
    let rootPath = root.standardizedFileURL.path
    let folderPath = folder.standardizedFileURL.path
    let prefix = rootPath == "/" ? "/" : rootPath + "/"
    guard folderPath != rootPath, folderPath.hasPrefix(prefix) else {
      throw CoveError.unsupported("フォルダを指定してください。")
    }
    if iPhone.isManaged(folder) {
      return try entries(at: folder, includingHidden: includingHidden)
    }
    var directory = URL(fileURLWithPath: rootPath)
    for component in folderPath.dropFirst(prefix.count).split(separator: "/") {
      try Task.checkCancellation()
      directory.appendPathComponent(String(component), isDirectory: true)
      let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
      guard values.isDirectory == true, values.isSymbolicLink != true else {
        throw CoveError.unsupported("フォルダを指定してください。")
      }
    }
    return try entries(at: folder, includingHidden: includingHidden)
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
  public func sorted(
    entries: [FileEntry],
    by key: String,
    ascending: Bool,
    folderSizes: [String: Int64] = [:]
  ) throws -> [FileEntry] {
    try autoreleasepool {
      try entries.sorted { a, b in
        try Task.checkCancellation()
        if a.isDirectory != b.isDirectory { return a.isDirectory }
        let comparison: ComparisonResult = autoreleasepool {
          switch key {
          case "size":
            if a.isDirectory && b.isDirectory {
              let sa = folderSizes[a.url.path]
              let sb = folderSizes[b.url.path]
              switch (sa, sb) {
              case let (la?, lb?):
                return la == lb ? .orderedSame : (la < lb ? .orderedAscending : .orderedDescending)
              case (.some, .none):
                return ascending ? .orderedAscending : .orderedDescending
              case (.none, .some):
                return ascending ? .orderedDescending : .orderedAscending
              case (.none, .none):
                return .orderedSame
              }
            }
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
          let nameOrder = autoreleasepool { a.name.localizedStandardCompare(b.name) }
          if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
          return autoreleasepool { a.url.path.localizedStandardCompare(b.url.path) == .orderedAscending }
        }
        return ascending ? comparison == .orderedAscending : comparison == .orderedDescending
      }
    }
  }
  public func statistics(at folder: URL) throws -> FolderStatistics {
    if iPhone.isManaged(folder) {
      throw CoveError.unsupported("iPhoneのフォルダ統計は計算しません。")
    }
    var result = FolderStatistics()
    let root = URL(fileURLWithPath: folder.standardizedFileURL.path)
    let rootValues = try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
    guard rootValues.isSymbolicLink != true else {
      throw CoveError.unsupported("リンク先の再帰走査は行いません。")
    }
    guard rootValues.isDirectory == true else {
      throw CoveError.unsupported("フォルダを指定してください。")
    }
    let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
    var pending = [root]
    while let directory = pending.popLast() {
      try autoreleasepool {
        try Task.checkCancellation()
        let children: [URL]
        do {
          children = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: keys, options: [])
        } catch {
          if directory == root { throw error }
          result.inaccessible.append(directory.path)
          return
        }
        for child in children {
          try Task.checkCancellation()
          do {
            let values = try child.resourceValues(forKeys: Set(keys))
            if values.isSymbolicLink == true {
              result.symbolicLinks += 1
            } else if values.isDirectory == true {
              result.folders += 1
              pending.append(child)
            } else if values.isRegularFile == true {
              let size = Int64(values.fileSize ?? 0)
              result.files += 1
              result.bytes += size
              let rawExt = child.pathExtension.lowercased()
              let ext = rawExt.isEmpty ? "(なし)" : rawExt
              result.countsByExtension[ext, default: 0] += 1
              result.bytesByExtension[ext, default: 0] += size
            }
          } catch { result.inaccessible.append(child.path) }
        }
      }
    }
    return result
  }
}
