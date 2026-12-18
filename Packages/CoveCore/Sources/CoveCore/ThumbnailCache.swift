import CryptoKit
import Darwin
import Foundation

/// Bounded disk cache. All filesystem work stays on this actor; callers bound decoding concurrency.
public actor ThumbnailCache: ThumbnailProviding {
  private struct Record {
    let url: URL
    let bytes: Int
    var accessed: TimeInterval
  }
  private static let imageExtensions: Set<String> = [
    "jpg", "jpeg", "jpe", "png", "gif", "heic", "heif", "tif", "tiff", "webp", "bmp",
  ]
  private let directory: URL
  private let byteLimit: Int
  private let entryLimit: Int
  private var records: [String: Record] = [:]
  private var indexed = false
  private var bytes = 0

  public init(directory: URL, byteLimit: Int = 256 * 1024 * 1024, entryLimit: Int = 2048) {
    self.directory = directory
    self.byteLimit = max(0, byteLimit)
    self.entryLimit = max(0, entryLimit)
  }

  public func thumbnailPNG(at url: URL, maxPixelSize: Int = 512) async throws -> Data? {
    guard (32...2048).contains(maxPixelSize) else {
      throw CoveError.unsupported("サムネイルサイズは32〜2048pxです。")
    }
    try Task.checkCancellation()
    if IPhoneBrowser.shared.isManaged(url),
       Self.imageExtensions.contains(url.pathExtension.lowercased())
    {
      try IPhoneBrowser.shared.materialize(url)
    }
    guard let version = try version(of: url) else { return nil }
    let identity = "cove-thumbnail-v1\u{0}\(url.path)\u{0}\(version)\u{0}\(maxPixelSize)"
    let key = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
    let ready = (try? prepare()) != nil
    if ready, var record = records[key] {
      if let data = try? Data(contentsOf: record.url), !data.isEmpty {
        record.accessed = Date.timeIntervalSinceReferenceDate
        records[key] = record
        return data
      } else {
        records.removeValue(forKey: key)
        bytes = max(0, bytes - record.bytes)
      }
    }
    // Separate MetadataService instances permit the caller's two bounded workers to run independently.
    guard let data = try await MetadataService().thumbnailPNG(at: url, maxPixelSize: maxPixelSize),
          !data.isEmpty
    else { return nil }
    try Task.checkCancellation()
    guard try self.version(of: url) == version else { return nil }
    if ready, entryLimit > 0, data.count <= byteLimit {
      if var existing = records[key] {
        existing.accessed = Date.timeIntervalSinceReferenceDate
        records[key] = existing
      } else if trim(reservingBytes: data.count, reservingEntries: 1) {
        publishCacheFile(data: data, key: key)
      }
    }
    return data
  }

  private func publishCacheFile(data: Data, key: String) {
    let target = directory.appendingPathComponent(key + ".png")
    let temp = directory.appendingPathComponent(".tmp-\(UUID().uuidString).png")
    do {
      try data.write(to: temp, options: [])
      let err: Int32 = temp.withUnsafeFileSystemRepresentation { from in
        target.withUnsafeFileSystemRepresentation { to in
          guard let from, let to else { return EINVAL }
          let rc = renamex_np(from, to, UInt32(RENAME_EXCL))
          return rc == 0 ? 0 : errno
        }
      }
      if err == 0 {
        records[key] = Record(
          url: target, bytes: data.count, accessed: Date.timeIntervalSinceReferenceDate)
        bytes += data.count
      } else {
        try? FileManager.default.removeItem(at: temp)
        if err == EEXIST,
           let values = try? URL(fileURLWithPath: target.path).resourceValues(
             forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
           values.isRegularFile == true, values.isSymbolicLink != true,
           let existingSize = values.fileSize, existingSize > 0
        {
          if let old = records.removeValue(forKey: key) { bytes = max(0, bytes - old.bytes) }
          records[key] = Record(
            url: target, bytes: existingSize, accessed: Date.timeIntervalSinceReferenceDate)
          bytes += existingSize
        }
      }
    } catch {
      try? FileManager.default.removeItem(at: temp)
    }
  }

  private func version(of url: URL) throws -> String? {
    let values = try URL(fileURLWithPath: url.path).resourceValues(forKeys: [
      .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey,
    ])
    guard values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
    return "\(values.fileSize ?? 0):\(values.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0)"
  }

  private func prepare() throws {
    if indexed { return }
    let fm = FileManager.default
    try fm.createDirectory(at: directory, withIntermediateDirectories: true)
    let files = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [
      .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey,
    ])
    var scanned: [String: Record] = [:]
    var scannedBytes = 0
    for file in files where file.pathExtension == "png" {
      let name = file.deletingPathExtension().lastPathComponent
      guard name.count == 64, name.allSatisfy({ $0.isHexDigit }) else { continue }
      guard let values = try? file.resourceValues(forKeys: [
        .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey,
      ]) else { continue }
      guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
      let size = values.fileSize ?? 0
      guard size > 0 else { continue }
      scanned[name] = Record(
        url: file, bytes: size, accessed: values.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0)
      scannedBytes += size
    }
    records = scanned
    bytes = scannedBytes
    indexed = true
    _ = trim()
  }

  private func trim(reservingBytes: Int = 0, reservingEntries: Int = 0) -> Bool {
    while bytes + reservingBytes > byteLimit || records.count + reservingEntries > entryLimit {
      guard let oldest = records.min(by: { $0.value.accessed < $1.value.accessed }) else { return false }
      // Only derived cache files in this dedicated directory are discarded.
      if FileManager.default.fileExists(atPath: oldest.value.url.path) {
        do { try FileManager.default.removeItem(at: oldest.value.url) } catch { return false }
      }
      records.removeValue(forKey: oldest.key)
      bytes -= oldest.value.bytes
    }
    return true
  }
}
