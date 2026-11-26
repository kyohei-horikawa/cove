import Foundation

/// Read-only parser for macOS `.DS_Store` (`Bud1` Buddy Allocator + `DSDB` B-tree) records.
/// Strictly read-only, bounds-checked, and capped in size to safely inspect Finder `ptbL`/`ptbN` metadata.
public struct DSStoreRecord: Equatable, Sendable {
  public let filename: String
  public let code: String
  public let stringValue: String?

  public init(filename: String, code: String, stringValue: String?) {
    self.filename = filename
    self.code = code
    self.stringValue = stringValue
  }
}

public enum DSStorePutBackReader {
  private static let maxFileBytes = 16 * 1024 * 1024
  private static let maxTreeDepth = 32
  private static let maxRecords = 100_000

  /// Parses all B-tree records from a `.DS_Store` payload. Returns empty array on invalid/corrupt data.
  public static func readRecords(from data: Data) -> [DSStoreRecord] {
    guard data.count >= 36, data.count <= maxFileBytes else { return [] }
    guard readUInt32BE(data, at: 0) == 1 else { return [] }
    guard readASCII(data, at: 4, length: 4) == "Bud1" else { return [] }
    guard
      let rootOffset = readUInt32BE(data, at: 8),
      let rootSize = readUInt32BE(data, at: 12),
      let rootOffset2 = readUInt32BE(data, at: 16),
      rootOffset == rootOffset2
    else { return [] }

    let rootStart = Int(rootOffset) + 4
    let rootEnd = rootStart + Int(rootSize)
    guard rootStart >= 36, rootEnd <= data.count, rootStart < rootEnd else { return [] }

    var cursor = rootStart
    guard let blockCount = readUInt32BE(data, at: cursor) else { return [] }
    cursor += 8 // count + 4-byte reserved zero
    let countInt = Int(blockCount)
    guard countInt > 0, countInt <= 65_536 else { return [] }

    let paddedSlots = ((countInt + 255) / 256) * 256
    let tableEnd = cursor + paddedSlots * 4
    guard tableEnd <= rootEnd else { return [] }

    var blocks: [(offset: Int, size: Int)] = []
    blocks.reserveCapacity(countInt)
    for i in 0..<countInt {
      guard let addr = readUInt32BE(data, at: cursor + i * 4) else { return [] }
      if addr == 0 {
        blocks.append((0, 0))
      } else {
        let shift = Int(addr & 0x1F)
        guard shift >= 5, shift <= 24 else {
          blocks.append((0, 0))
          continue
        }
        let size = 1 << shift
        let offset = Int(addr & ~UInt32(0x1F)) + 4
        if offset >= 36 && offset + size <= data.count {
          blocks.append((offset, size))
        } else {
          blocks.append((0, 0))
        }
      }
    }
    cursor = tableEnd

    guard let tocCount = readUInt32BE(data, at: cursor) else { return [] }
    cursor += 4
    guard tocCount <= 256 else { return [] }

    var dsdbBlockID: Int?
    for _ in 0..<tocCount {
      guard cursor < rootEnd else { return [] }
      let nameLen = Int(data[cursor])
      cursor += 1
      guard cursor + nameLen + 4 <= rootEnd else { return [] }
      let name = readASCII(data, at: cursor, length: nameLen)
      cursor += nameLen
      guard let blockID = readUInt32BE(data, at: cursor) else { return [] }
      cursor += 4
      if name == "DSDB" {
        dsdbBlockID = Int(blockID)
      }
    }

    guard let dsdbID = dsdbBlockID, blocks.indices.contains(dsdbID) else { return [] }
    let dsdb = blocks[dsdbID]
    guard dsdb.size >= 20, dsdb.offset + 20 <= data.count else { return [] }
    guard let rootNodeID = readUInt32BE(data, at: dsdb.offset) else { return [] }

    var records: [DSStoreRecord] = []
    var visitedNodes = Set<Int>()
    walkNode(
      id: Int(rootNodeID),
      depth: 0,
      data: data,
      blocks: blocks,
      visited: &visitedNodes,
      out: &records)
    return records
  }

  /// Resolves Finder's `ptbL`/`ptbN` Put Back destination for a trashed item, if present in the Trash `.DS_Store`.
  public static func putBackURL(
    for trashedURL: URL,
    homeTrash: URL = DirectoryService.homeTrashURL()
  ) -> URL? {
    let std = URL(fileURLWithPath: trashedURL.standardizedFileURL.path)
    guard DirectoryService.isPathInTrash(std, homeTrash: homeTrash) else { return nil }
    let trashDir = std.deletingLastPathComponent()
    let dsStoreURL = trashDir.appendingPathComponent(".DS_Store")
    guard
      let attrs = try? FileManager.default.attributesOfItem(atPath: dsStoreURL.path),
      let fileSize = attrs[.size] as? NSNumber,
      fileSize.intValue > 0, fileSize.intValue <= maxFileBytes,
      let data = try? Data(contentsOf: dsStoreURL, options: [.mappedIfSafe])
    else { return nil }

    let targetName = std.lastPathComponent.precomposedStringWithCanonicalMapping
    let records = readRecords(from: data)
    var putBackLocation: String?
    var putBackName: String?
    for record in records where record.filename.precomposedStringWithCanonicalMapping == targetName {
      if record.code == "ptbL", let value = record.stringValue, !value.isEmpty {
        putBackLocation = value
      } else if record.code == "ptbN", let value = record.stringValue, !value.isEmpty {
        putBackName = value
      }
    }

    guard let rawLocation = putBackLocation else { return nil }
    let finalName = putBackName ?? std.lastPathComponent
    guard (try? FileOperations.validateName(finalName)) != nil else { return nil }

    let relativeParts = rawLocation.split(separator: "/").map(String.init)
    guard !relativeParts.contains(".."), !relativeParts.contains(".") else { return nil }

    let volumeRoot = volumeRootForTrashDirectory(trashDir, homeTrash: homeTrash)
    var destDir = volumeRoot
    for part in relativeParts {
      destDir.appendPathComponent(part, isDirectory: true)
    }
    let destination = URL(fileURLWithPath: destDir.appendingPathComponent(finalName).standardizedFileURL.path)
    guard !DirectoryService.isPathInTrash(destination, homeTrash: homeTrash) else { return nil }
    return destination
  }

  private static func volumeRootForTrashDirectory(_ trashDir: URL, homeTrash: URL) -> URL {
    let path = trashDir.standardizedFileURL.path
    let primary = homeTrash.standardizedFileURL.path
    if path == primary {
      return URL(fileURLWithPath: "/", isDirectory: true)
    }
    if let range = path.range(of: "/.Trashes/") {
      let volPath = String(path[..<range.lowerBound])
      return URL(fileURLWithPath: volPath.isEmpty ? "/" : volPath, isDirectory: true)
    }
    return URL(fileURLWithPath: "/", isDirectory: true)
  }

  private static func walkNode(
    id: Int,
    depth: Int,
    data: Data,
    blocks: [(offset: Int, size: Int)],
    visited: inout Set<Int>,
    out: inout [DSStoreRecord]
  ) {
    guard depth <= maxTreeDepth, out.count < maxRecords else { return }
    guard blocks.indices.contains(id), visited.insert(id).inserted else { return }
    let block = blocks[id]
    guard block.size >= 8, block.offset + block.size <= data.count else { return }
    let end = block.offset + block.size
    guard
      let nextP = readUInt32BE(data, at: block.offset),
      let count = readUInt32BE(data, at: block.offset + 4)
    else { return }

    var cursor = block.offset + 8
    let isInternal = nextP != 0
    for _ in 0..<count {
      guard out.count < maxRecords else { return }
      if isInternal {
        guard cursor + 4 <= end, let childID = readUInt32BE(data, at: cursor) else { return }
        cursor += 4
        walkNode(
          id: Int(childID), depth: depth + 1, data: data, blocks: blocks,
          visited: &visited, out: &out)
      }
      guard let record = readRecord(from: data, cursor: &cursor, limit: end) else { return }
      out.append(record)
    }
    if isInternal {
      walkNode(
        id: Int(nextP), depth: depth + 1, data: data, blocks: blocks,
        visited: &visited, out: &out)
    }
  }

  private static func readRecord(from data: Data, cursor: inout Int, limit: Int) -> DSStoreRecord? {
    guard cursor + 4 <= limit, let nameChars = readUInt32BE(data, at: cursor) else { return nil }
    cursor += 4
    let nameBytes = Int(nameChars) * 2
    guard nameChars <= 4096, cursor + nameBytes + 8 <= limit else { return nil }
    guard let filename = readUTF16BE(data, at: cursor, byteCount: nameBytes) else { return nil }
    cursor += nameBytes
    guard
      let code = readASCII(data, at: cursor, length: 4),
      let type = readASCII(data, at: cursor + 4, length: 4)
    else { return nil }
    cursor += 8

    var stringValue: String?
    switch type {
    case "long", "shor", "type":
      guard cursor + 4 <= limit else { return nil }
      cursor += 4
    case "bool":
      guard cursor + 1 <= limit else { return nil }
      cursor += 1
    case "comp", "dutc":
      guard cursor + 8 <= limit else { return nil }
      cursor += 8
    case "blob":
      guard cursor + 4 <= limit, let len = readUInt32BE(data, at: cursor) else { return nil }
      cursor += 4
      let lenInt = Int(len)
      guard lenInt >= 0, cursor + lenInt <= limit else { return nil }
      cursor += lenInt
    case "ustr":
      guard cursor + 4 <= limit, let charCount = readUInt32BE(data, at: cursor) else { return nil }
      cursor += 4
      let byteCount = Int(charCount) * 2
      guard charCount <= 16_384, cursor + byteCount <= limit else { return nil }
      stringValue = readUTF16BE(data, at: cursor, byteCount: byteCount)
      cursor += byteCount
    default:
      return nil
    }
    return DSStoreRecord(filename: filename, code: code, stringValue: stringValue)
  }

  private static func readUInt32BE(_ data: Data, at offset: Int) -> UInt32? {
    guard offset >= 0, offset + 4 <= data.count else { return nil }
    return (UInt32(data[offset]) << 24)
      | (UInt32(data[offset + 1]) << 16)
      | (UInt32(data[offset + 2]) << 8)
      | UInt32(data[offset + 3])
  }

  private static func readASCII(_ data: Data, at offset: Int, length: Int) -> String? {
    guard offset >= 0, length >= 0, offset + length <= data.count else { return nil }
    return String(bytes: data[offset..<(offset + length)], encoding: .ascii)
  }

  private static func readUTF16BE(_ data: Data, at offset: Int, byteCount: Int) -> String? {
    guard offset >= 0, byteCount >= 0, byteCount % 2 == 0, offset + byteCount <= data.count else {
      return nil
    }
    return String(data: data[offset..<(offset + byteCount)], encoding: .utf16BigEndian)
  }
}
