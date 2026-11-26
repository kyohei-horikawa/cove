import Darwin
import Foundation

/// Read-only snapshot of user Trash contents across the home directory and mounted volumes.
public struct TrashSnapshot: Equatable, Sendable {
  public let entries: [FileEntry]
  public let scannedDirectories: [URL]
  public let inaccessibleDirectories: [URL]
  public let permissionDenied: Bool

  public init(
    entries: [FileEntry],
    scannedDirectories: [URL],
    inaccessibleDirectories: [URL],
    permissionDenied: Bool
  ) {
    self.entries = entries
    self.scannedDirectories = scannedDirectories
    self.inaccessibleDirectories = inaccessibleDirectories
    self.permissionDenied = permissionDenied
  }
}

extension DirectoryService {
  /// Returns the user's primary `~/.Trash` directory.
  public static func homeTrashURL() -> URL {
    let fm = FileManager.default
    let raw = fm.urls(for: .trashDirectory, in: .userDomainMask).first
      ?? fm.homeDirectoryForCurrentUser.appendingPathComponent(".Trash", isDirectory: true)
    return URL(fileURLWithPath: raw.standardizedFileURL.path)
  }

  /// Checks whether a path is the Trash directory itself or an item located inside Trash.
  public static func isPathInTrash(_ url: URL, homeTrash: URL = homeTrashURL()) -> Bool {
    let path = url.standardizedFileURL.path
    let primary = homeTrash.standardizedFileURL.path
    if path == primary || path.hasPrefix(primary + "/") { return true }
    if path.contains("/.Trashes/") || path.hasSuffix("/.Trashes") { return true }
    return false
  }

  /// Collects the user's home Trash plus existing `.Trashes/<uid>` directories on mounted volumes.
  /// Never follows symlinks.
  public static func trashDirectories(
    homeTrash: URL? = nil,
    mountedVolumes: [URL]? = nil,
    uid: uid_t = getuid()
  ) -> [URL] {
    let fm = FileManager.default
    var result: [URL] = []
    var seen = Set<String>()

    let primary = URL(fileURLWithPath: (homeTrash ?? homeTrashURL()).standardizedFileURL.path)
    if seen.insert(primary.path).inserted {
      result.append(primary)
    }

    let volumes = mountedVolumes ?? (fm.mountedVolumeURLs(
      includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? [])
    for volume in volumes {
      let volStd = URL(fileURLWithPath: volume.standardizedFileURL.path)
      guard volStd.path != "/" else { continue }
      let candidate = volStd.appendingPathComponent(".Trashes/\(uid)", isDirectory: true)
      let std = URL(fileURLWithPath: candidate.standardizedFileURL.path)
      guard seen.insert(std.path).inserted else { continue }
      var isDir: ObjCBool = false
      if fm.fileExists(atPath: std.path, isDirectory: &isDir), isDir.boolValue {
        if let values = try? std.resourceValues(forKeys: [.isSymbolicLinkKey]),
           values.isSymbolicLink != true
        {
          result.append(std)
        }
      }
    }
    return result
  }

  /// Detects TCC / POSIX permission denial errors (e.g. Full Disk Access required for ~/.Trash).
  public static func isTrashPermissionError(_ error: any Error) -> Bool {
    if let cocoa = error as? CocoaError, cocoa.code == .fileReadNoPermission { return true }
    let ns = error as NSError
    if ns.domain == NSCocoaErrorDomain && ns.code == NSFileReadNoPermissionError { return true }
    if ns.domain == NSPOSIXErrorDomain && [Int(EPERM), Int(EACCES)].contains(ns.code) { return true }
    if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError,
       underlying.domain == NSPOSIXErrorDomain && [Int(EPERM), Int(EACCES)].contains(underlying.code)
    {
      return true
    }
    return false
  }

  /// Enumerates items across all Trash directories off the UI thread.
  public func trashEntries(
    in directories: [URL]? = nil,
    includingHidden: Bool = false
  ) throws -> TrashSnapshot {
    try autoreleasepool {
      try Task.checkCancellation()
      let dirs = directories ?? Self.trashDirectories()
      var allEntries: [FileEntry] = []
      var scanned: [URL] = []
      var inaccessible: [URL] = []
      var sawPermissionDenied = false

      for dir in dirs {
        try Task.checkCancellation()
        let normalizedDir = URL(fileURLWithPath: dir.standardizedFileURL.path)
        do {
          let items = try entries(at: normalizedDir, includingHidden: includingHidden)
            .filter { $0.name != ".DS_Store" && $0.name != ".localized" }
          scanned.append(normalizedDir)
          allEntries.append(contentsOf: items)
        } catch let error where Self.isTrashPermissionError(error) {
          inaccessible.append(normalizedDir)
          sawPermissionDenied = true
        } catch let error as CocoaError
          where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile
        {
          continue
        } catch let error as NSError
          where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT)
        {
          continue
        } catch {
          inaccessible.append(normalizedDir)
        }
      }

      allEntries.sort { a, b in
        if a.isDirectory != b.isDirectory { return a.isDirectory }
        let nameOrder = autoreleasepool { a.name.localizedStandardCompare(b.name) }
        if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
        return autoreleasepool { a.url.path.localizedStandardCompare(b.url.path) == .orderedAscending }
      }

      return TrashSnapshot(
        entries: allEntries,
        scannedDirectories: scanned,
        inaccessibleDirectories: inaccessible,
        permissionDenied: sawPermissionDenied && scanned.isEmpty)
    }
  }
}
