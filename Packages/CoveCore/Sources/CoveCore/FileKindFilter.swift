import Foundation

public enum FileKindFilter: String, CaseIterable, Codable, Sendable {
  case all, raw, jpeg, images, videos, folders, sidecars

  public var title: String {
    switch self {
    case .all: "すべて"
    case .raw: "RAW"
    case .jpeg: "JPEG"
    case .images: "画像"
    case .videos: "動画"
    case .folders: "フォルダ"
    case .sidecars: "XMP"
    }
  }
  public func includes(_ entry: FileEntry) -> Bool {
    if self == .all { return true }
    guard !entry.isSymbolicLink else { return false }
    if self == .folders { return entry.isDirectory }
    guard !entry.isDirectory else { return false }
    switch self {
    case .raw: return Self.rawExtensions.contains(entry.fileExtension)
    case .jpeg: return Self.jpegExtensions.contains(entry.fileExtension)
    case .images: return Self.rawExtensions.contains(entry.fileExtension)
      || Self.imageExtensions.contains(entry.fileExtension)
    case .videos: return Self.videoExtensions.contains(entry.fileExtension)
    case .sidecars: return entry.fileExtension == "xmp"
    default: return false
    }
  }
  public static let rawExtensions: Set<String> = ["arw", "cr2", "cr3", "dng", "raf", "nef", "nrw", "orf", "rw2", "pef", "srw", "rwl", "3fr", "iiq"]
  public static let jpegExtensions: Set<String> = ["jpg", "jpeg", "jpe"]
  public static let imageExtensions: Set<String> = ["jpg", "jpeg", "jpe", "heic", "heif", "png", "tif", "tiff", "gif", "bmp", "webp", "avif"]
  public static let videoExtensions: Set<String> = ["mp4", "mov", "m4v", "avi", "mkv", "mts", "m2ts"]
}

extension DirectoryService {
  public func filtered(
    in entries: [FileEntry],
    query: String,
    kind: FileKindFilter,
    tag: TagFilterMatcher = .all
  ) throws -> [FileEntry] {
    let matches = try search(in: entries, query: query)
    guard kind != .all || tag.isActive else { return matches }
    return try matches.filter {
      try Task.checkCancellation()
      return kind.includes($0) && tag.includes($0)
    }
  }
}
