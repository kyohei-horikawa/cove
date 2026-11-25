import CryptoKit
import Foundation

/// Bounded disk cache. All filesystem work stays on this actor; callers bound decoding concurrency.
public actor ThumbnailCache: ThumbnailProviding {
  private struct Record {
    let url: URL
    let bytes: Int
    var accessed: TimeInterval
  }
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
    guard let version = try version(of: url) else { return nil }
    let identity = "cove-thumbnail-v1\u{0}\(url.path)\u{0}\(version)\u{0}\(maxPixelSize)"
    let key = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
    let ready = (try? prepare()) != nil
    if ready, var record = records[key], let data = try? Data(contentsOf: record.url) {
      record.accessed = Date.timeIntervalSinceReferenceDate
      records[key] = record
      return data
    }
    // Separate MetadataService instances permit the caller's two bounded workers to run independently.
    guard let data = try await MetadataService().thumbnailPNG(at: url, maxPixelSize: maxPixelSize)
    else { return nil }
    try Task.checkCancellation()
    guard try self.version(of: url) == version else { return nil }
    if ready, entryLimit > 0, data.count <= byteLimit,
       trim(reservingBytes: data.count, reservingEntries: records[key] == nil ? 1 : 0) {
      let target = directory.appendingPathComponent(key + ".png")
      do {
        try data.write(to: target, options: .withoutOverwriting)
        if let old = records.removeValue(forKey: key) { bytes -= old.bytes }
        records[key] = Record(url: target, bytes: data.count, accessed: Date.timeIntervalSinceReferenceDate)
        bytes += data.count
      } catch {
        // Cache failure must not prevent a read-only preview.
      }
    }
    return data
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
      let values = try file.resourceValues(forKeys: [
        .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey,
      ])
      guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
      let size = values.fileSize ?? 0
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
