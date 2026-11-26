import Darwin
import Foundation

/// Read-only snapshot of a mounted volume's capacity, format, and device attributes.
public struct VolumeInfo: Equatable, Codable, Sendable {
  public let mountURL: URL
  public let name: String
  public let format: String
  public let fileSystemType: String
  public let deviceNode: String
  public let totalBytes: Int64
  public let availableBytes: Int64
  public let rawAvailableBytes: Int64
  public let purgeableBytes: Int64
  public let usedBytes: Int64
  public let isInternal: Bool
  public let isRemovable: Bool
  public let isEjectable: Bool
  public let isReadOnly: Bool
  public let isLocal: Bool
  public let supportsCaseSensitiveNames: Bool?
  public let created: Date?
  public let modified: Date?

  public init(
    mountURL: URL,
    name: String,
    format: String,
    fileSystemType: String,
    deviceNode: String,
    totalBytes: Int64,
    availableBytes: Int64,
    rawAvailableBytes: Int64,
    purgeableBytes: Int64,
    usedBytes: Int64,
    isInternal: Bool,
    isRemovable: Bool,
    isEjectable: Bool,
    isReadOnly: Bool,
    isLocal: Bool,
    supportsCaseSensitiveNames: Bool?,
    created: Date?,
    modified: Date?
  ) {
    self.mountURL = mountURL
    self.name = name
    self.format = format
    self.fileSystemType = fileSystemType
    self.deviceNode = deviceNode
    self.totalBytes = totalBytes
    self.availableBytes = availableBytes
    self.rawAvailableBytes = rawAvailableBytes
    self.purgeableBytes = purgeableBytes
    self.usedBytes = usedBytes
    self.isInternal = isInternal
    self.isRemovable = isRemovable
    self.isEjectable = isEjectable
    self.isReadOnly = isReadOnly
    self.isLocal = isLocal
    self.supportsCaseSensitiveNames = supportsCaseSensitiveNames
    self.created = created
    self.modified = modified
  }

  public var usedFraction: Double {
    guard totalBytes > 0 else { return 0 }
    return min(1, max(0, Double(usedBytes) / Double(totalBytes)))
  }

  /// Whether this volume should expose an Eject action in the UI (never true for `/`).
  public var canEject: Bool {
    Self.canEject(
      mountURL: mountURL,
      isRootFileSystem: mountURL.standardizedFileURL.path == "/",
      isEjectable: isEjectable,
      isRemovable: isRemovable,
      isInternal: isInternal,
      isLocal: isLocal)
  }

  /// Pure ejectability rule matching macOS Finder: external drives (`isInternal == false`),
  /// removable media, ejectable disk images, and network shares are ejectable; `/` is never ejectable.
  public static func canEject(
    mountURL: URL,
    isRootFileSystem: Bool?,
    isEjectable: Bool?,
    isRemovable: Bool?,
    isInternal: Bool?,
    isLocal: Bool?
  ) -> Bool {
    let path = mountURL.standardizedFileURL.path
    if path == "/" || isRootFileSystem == true { return false }
    return isEjectable == true || isRemovable == true || isInternal == false || isLocal == false
  }

  /// Pure capacity calculation matching macOS Finder Get Info across APFS and ExFAT/FAT volumes.
  /// Note: macOS returns `0` (not `nil`) for `volumeAvailableCapacityForImportantUsage` on ExFAT,
  /// so purgeable space is only counted when `importantAvailable > rawAvailable`.
  public static func computeCapacities(
    total: Int64,
    rawAvailable: Int64,
    importantAvailable: Int64?
  ) -> (total: Int64, available: Int64, rawAvailable: Int64, purgeable: Int64, used: Int64) {
    let safeTotal = max(0, total)
    let safeRaw = min(safeTotal, max(0, rawAvailable))
    let purgeable: Int64
    if let important = importantAvailable, important > safeRaw {
      purgeable = min(safeTotal - safeRaw, important - safeRaw)
    } else {
      purgeable = 0
    }
    let available = min(safeTotal, safeRaw + purgeable)
    let used = max(0, safeTotal - safeRaw)
    return (safeTotal, available, safeRaw, purgeable, used)
  }
}

/// Read-only inspection snapshot for Get Info (⌘I), covering volumes, folders, files, and symlinks.
public struct ItemInfoSnapshot: Equatable, Sendable {
  public enum Kind: Equatable, Sendable {
    case volume
    case folder
    case file
    case symbolicLink
  }

  public let url: URL
  public let name: String
  public let kind: Kind
  public let entry: FileEntry?
  public let symlinkTarget: String?
  public let volume: VolumeInfo?

  public var isVolumeRoot: Bool { kind == .volume }

  public init(
    url: URL,
    name: String,
    kind: Kind,
    entry: FileEntry?,
    symlinkTarget: String?,
    volume: VolumeInfo?
  ) {
    self.url = url
    self.name = name
    self.kind = kind
    self.entry = entry
    self.symlinkTarget = symlinkTarget
    self.volume = volume
  }
}

extension DirectoryService {
  private static func readStatFS(at url: URL) -> (
    mountPoint: String, deviceNode: String, fsType: String, totalBytes: Int64, freeBytes: Int64,
    availableBytes: Int64
  )? {
    var st = statfs()
    let ok = url.withUnsafeFileSystemRepresentation { ptr -> Bool in
      guard let ptr else { return false }
      return statfs(ptr, &st) == 0
    }
    guard ok else { return nil }
    let mountPoint = withUnsafePointer(to: st.f_mntonname) {
      $0.withMemoryRebound(to: CChar.self, capacity: Int(MNAMELEN)) { String(cString: $0) }
    }
    let deviceNode = withUnsafePointer(to: st.f_mntfromname) {
      $0.withMemoryRebound(to: CChar.self, capacity: Int(MNAMELEN)) { String(cString: $0) }
    }
    let fsType = withUnsafePointer(to: st.f_fstypename) {
      $0.withMemoryRebound(to: CChar.self, capacity: Int(MFSTYPENAMELEN)) { String(cString: $0) }
    }
    let blockSize = Int64(st.f_bsize)
    let total = Int64(clamping: UInt64(st.f_blocks).multipliedReportingOverflow(by: UInt64(max(0, blockSize))).partialValue)
    let free = Int64(clamping: UInt64(st.f_bfree).multipliedReportingOverflow(by: UInt64(max(0, blockSize))).partialValue)
    let avail = Int64(clamping: UInt64(st.f_bavail).multipliedReportingOverflow(by: UInt64(max(0, blockSize))).partialValue)
    return (mountPoint, deviceNode, fsType, total, free, avail)
  }

  /// Read mounted volume metadata for `url` (or its containing volume) without following symlinks.
  public func volumeInfo(at url: URL) throws -> VolumeInfo {
    try Task.checkCancellation()
    guard url.isFileURL else { throw CoveError.unsupported("ローカルのパスを指定してください。") }
    let normalized = URL(fileURLWithPath: url.standardizedFileURL.path)

    // Never follow a leaf symlink onto another volume; inspect its parent directory instead.
    let probe: URL
    if let linkValues = try? normalized.resourceValues(forKeys: [.isSymbolicLinkKey]),
       linkValues.isSymbolicLink == true
    {
      probe = normalized.deletingLastPathComponent()
    } else {
      probe = normalized
    }

    let statInfo = Self.readStatFS(at: probe)
    let probeKeys: Set<URLResourceKey> = [.volumeURLKey]
    let probeValues = try? probe.resourceValues(forKeys: probeKeys)
    let mountURL: URL
    if let vURL = probeValues?.volume {
      mountURL = URL(fileURLWithPath: vURL.standardizedFileURL.path)
    } else if let mnt = statInfo?.mountPoint, !mnt.isEmpty {
      mountURL = URL(fileURLWithPath: mnt)
    } else {
      throw CoveError.io("ボリューム情報を取得できません: \(normalized.path)")
    }

    try Task.checkCancellation()
    let keys: Set<URLResourceKey> = [
      .volumeNameKey,
      .volumeLocalizedNameKey,
      .volumeLocalizedFormatDescriptionKey,
      .volumeTotalCapacityKey,
      .volumeAvailableCapacityKey,
      .volumeAvailableCapacityForImportantUsageKey,
      .volumeIsInternalKey,
      .volumeIsRemovableKey,
      .volumeIsEjectableKey,
      .volumeIsReadOnlyKey,
      .volumeIsLocalKey,
      .volumeSupportsCaseSensitiveNamesKey,
      .volumeCreationDateKey,
      .creationDateKey,
      .contentModificationDateKey,
    ]
    let v = try mountURL.resourceValues(forKeys: keys)
    let mountStat = Self.readStatFS(at: mountURL) ?? statInfo

    let rawTotal = v.volumeTotalCapacity.map(Int64.init) ?? mountStat?.totalBytes ?? 0
    let rawAvail = v.volumeAvailableCapacity.map(Int64.init) ?? mountStat?.availableBytes ?? 0
    let importantAvail = v.volumeAvailableCapacityForImportantUsage
    let capacities = VolumeInfo.computeCapacities(
      total: rawTotal, rawAvailable: rawAvail, importantAvailable: importantAvail)

    let fsType = mountStat?.fsType ?? ""
    let format: String
    if let localizedFormat = v.volumeLocalizedFormatDescription, !localizedFormat.isEmpty {
      format = localizedFormat
    } else if !fsType.isEmpty {
      format = fsType.uppercased()
    } else {
      format = "—"
    }

    let name: String
    if let volName = v.volumeName, !volName.isEmpty {
      name = volName
    } else if let locName = v.volumeLocalizedName, !locName.isEmpty {
      name = locName
    } else {
      name = mountURL.lastPathComponent.isEmpty ? "/" : mountURL.lastPathComponent
    }

    return VolumeInfo(
      mountURL: mountURL,
      name: name,
      format: format,
      fileSystemType: fsType,
      deviceNode: mountStat?.deviceNode ?? "",
      totalBytes: capacities.total,
      availableBytes: capacities.available,
      rawAvailableBytes: capacities.rawAvailable,
      purgeableBytes: capacities.purgeable,
      usedBytes: capacities.used,
      isInternal: v.volumeIsInternal ?? true,
      isRemovable: v.volumeIsRemovable ?? false,
      isEjectable: v.volumeIsEjectable ?? false,
      isReadOnly: v.volumeIsReadOnly ?? false,
      isLocal: v.volumeIsLocal ?? true,
      supportsCaseSensitiveNames: v.volumeSupportsCaseSensitiveNames,
      created: v.creationDate ?? v.volumeCreationDate,
      modified: v.contentModificationDate
    )
  }

  /// Read item and mounted volume info for Get Info (⌘I) without following symlinks or decoding RAW.
  public func itemInfo(at url: URL) throws -> ItemInfoSnapshot {
    try Task.checkCancellation()
    guard url.isFileURL else { throw CoveError.unsupported("ローカルのパスを指定してください。") }
    let normalized = URL(fileURLWithPath: url.standardizedFileURL.path)
    let flags = try normalized.resourceValues(forKeys: [.isSymbolicLinkKey, .isVolumeKey, .isDirectoryKey])
    let isLink = flags.isSymbolicLink == true
    let isVol = !isLink && flags.isVolume == true

    if isVol {
      let vol = try volumeInfo(at: normalized)
      let entry = try? FileEntry(url: normalized)
      return ItemInfoSnapshot(
        url: vol.mountURL,
        name: vol.name,
        kind: .volume,
        entry: entry,
        symlinkTarget: nil,
        volume: vol
      )
    }

    let entry = try FileEntry(url: normalized)
    let linkTarget = isLink
      ? (try? FileManager.default.destinationOfSymbolicLink(atPath: normalized.path)) : nil
    let vol = try? volumeInfo(at: isLink ? normalized.deletingLastPathComponent() : normalized)
    let kind: ItemInfoSnapshot.Kind =
      entry.isSymbolicLink ? .symbolicLink : entry.isDirectory ? .folder : .file
    return ItemInfoSnapshot(
      url: entry.url,
      name: entry.name.isEmpty ? "/" : entry.name,
      kind: kind,
      entry: entry,
      symlinkTarget: linkTarget,
      volume: vol
    )
  }
}
