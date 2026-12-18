import Foundation

public struct FileEntry: Identifiable, Hashable, Codable, Sendable {
  public var id: URL { url }
  public let url: URL
  public let isDirectory: Bool
  public let isSymbolicLink: Bool
  public let size: Int64
  public let modified: Date?
  public let created: Date?
  public let name: String
  public let fileExtension: String
  public var kind: String {
    isSymbolicLink ? "リンク" : isDirectory ? "フォルダ" : fileExtension.uppercased()
  }
  public init(url: URL) throws {
    try self.init(url: url, displayURL: url)
  }
  /// Listing entry that does not exist on the local disk yet (iPhone projection).
  public init(
    listedAt url: URL,
    isDirectory: Bool,
    isSymbolicLink: Bool = false,
    size: Int64 = 0,
    modified: Date? = nil,
    created: Date? = nil
  ) {
    let normalized = URL(fileURLWithPath: url.standardizedFileURL.path)
    self.url = normalized
    name = normalized.lastPathComponent.isEmpty ? "/" : normalized.lastPathComponent
    fileExtension = normalized.pathExtension.lowercased()
    self.isSymbolicLink = isSymbolicLink
    self.isDirectory = isDirectory && !isSymbolicLink
    self.size = (self.isDirectory || self.isSymbolicLink) ? 0 : size
    self.modified = modified
    self.created = created
  }
  init(url: URL, displayURL: URL) throws {
    let v = try url.resourceValues(forKeys: [
      .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey,
      .creationDateKey,
    ])
    let normalized = URL(fileURLWithPath: displayURL.standardizedFileURL.path)
    self.url = normalized
    name = normalized.lastPathComponent
    fileExtension = normalized.pathExtension.lowercased()
    isSymbolicLink = v.isSymbolicLink ?? false
    isDirectory = (v.isDirectory ?? false) && !isSymbolicLink
    size = (isDirectory || isSymbolicLink) ? 0 : Int64(v.fileSize ?? 0)
    modified = v.contentModificationDate
    created = v.creationDate
  }
}
public struct FolderStatistics: Codable, Sendable {
  public var files = 0, folders = 0, symbolicLinks = 0
  public var bytes: Int64 = 0
  public var countsByExtension: [String: Int] = [:]
  public var bytesByExtension: [String: Int64] = [:]
  public var inaccessible: [String] = []
  public init() {}
}
public struct MetadataField: Identifiable, Codable, Sendable, Equatable {
  public var id: String { label }
  public let label: String
  public let value: String
  public init(_ label: String, _ value: String) {
    self.label = label
    self.value = value
  }
}
public struct PhotoMetadata: Codable, Sendable {
  public let fields: [MetadataField]
  /// EXIF wall time, deliberately not coerced to file creation time or UTC.
  public let captureDate: String?
  public init(fields: [MetadataField], captureDate: String?) {
    self.fields = fields
    self.captureDate = captureDate
  }
  public func formattedCaptureDate(_ format: String) -> String? {
    guard let captureDate else { return nil }
    let parser = DateFormatter()
    parser.calendar = Calendar(identifier: .gregorian)
    parser.locale = Locale(identifier: "en_US_POSIX")
    parser.timeZone = TimeZone(secondsFromGMT: 0)
    parser.dateFormat = "yyyy:MM:dd HH:mm:ss"
    parser.isLenient = false
    guard let date = parser.date(from: captureDate) else { return nil }
    parser.dateFormat = format
    return parser.string(from: date)
  }
}
public protocol DirectoryListing: Sendable {
  func entries(at folder: URL, includingHidden: Bool) async throws -> [FileEntry]
  func statistics(at folder: URL) async throws -> FolderStatistics
}
public protocol MetadataReading: Sendable {
  func metadata(at url: URL) async throws -> PhotoMetadata
}
public protocol FileSearching: Sendable {
  func search(in entries: [FileEntry], query: String, regularExpression: Bool) async throws
    -> [FileEntry]
}
public protocol ThumbnailProviding: Sendable {
  func thumbnailPNG(at url: URL, maxPixelSize: Int) async throws -> Data?
}
// Contracts for subsequent phases; deliberately no fake production implementations.
public protocol MetadataCaching: Sendable {
  func value(for url: URL, modified: Date?) async throws -> PhotoMetadata?
  func store(_ value: PhotoMetadata, for url: URL, modified: Date?) async throws
}
public protocol TransferManaging: Sendable {
  func copy(_ source: URL, to destination: URL) async throws
}
public protocol FileOperating: TransferManaging {
  func createFolder(at url: URL) async throws
  func rename(_ source: URL, to name: String) async throws -> URL
  func trash(_ url: URL) async throws
  func undo() async throws -> String
}
public enum CoveError: LocalizedError, Sendable {
  case invalidName
  case collision(String)
  case unsupported(String)
  case changed(String)
  case noUndo, verificationFailed
  case io(String)
  public var errorDescription: String? {
    switch self {
    case .invalidName: return "名前には空文字・/・:・改行・.・..を使用できません。"
    case .collision(let p): return "同名の項目が存在します。上書きしません: \(p)"
    case .unsupported(let s): return s
    case .changed(let s): return "操作後に項目が変更されたため、安全に続行できません: \(s)"
    case .noUndo: return "取り消せる操作がありません。"
    case .verificationFailed: return "コピーの整合性検証に失敗しました。移動元は保持されています。"
    case .io(let s): return s
    }
  }
}
