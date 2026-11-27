import Darwin
import Foundation

public enum CardIngestMode: String, Codable, Sendable, CaseIterable {
  case ingest, hddFoldersOnly
}

public struct CardIngestRequest: Sendable {
  public var dcim: URL?
  public var ssdRoot: URL?
  public var hddRoot: URL?
  public var eventName: String
  public var ssdOnly: Bool
  public var mode: CardIngestMode

  public init(dcim: URL? = nil, ssdRoot: URL? = nil, hddRoot: URL? = nil,
              eventName: String, ssdOnly: Bool = false, mode: CardIngestMode = .ingest) {
    self.dcim = dcim; self.ssdRoot = ssdRoot; self.hddRoot = hddRoot
    self.eventName = eventName; self.ssdOnly = ssdOnly; self.mode = mode
  }
}

public struct CardIngestProgress: Sendable, Equatable {
  public var copied: Int = 0
  public var skipped: Int = 0
  public var total: Int = 0
  public var currentFile: String?
  public init(copied: Int = 0, skipped: Int = 0, total: Int = 0, currentFile: String? = nil) {
    self.copied = copied; self.skipped = skipped; self.total = total; self.currentFile = currentFile
  }
}

public struct CardIngestResult: Sendable, Equatable {
  public let destination: URL?
  public let folders: [URL]
  public let copied: Int
  public let skipped: Int
}

public enum CardIngestError: Error, LocalizedError, Equatable {
  case invalidEvent, invalidDestination(String), unmounted(String), unsafePath(String)
  case missingDCIM, collision(String), verification(String)
  public var errorDescription: String? {
    switch self {
    case .invalidEvent: "イベント名は空欄・.・..を避け、/ や改行を含めず入力してください。"
    case .invalidDestination(let path): "保存先は /Volumes/ 配下のドライブを指定してください: \(path)"
    case .unmounted(let path): "ドライブが接続されていません: \(path)"
    case .unsafePath(let path): "リンクやカード内の保存先は使用できません: \(path)"
    case .missingDCIM: "カードのDCIMフォルダを指定してください。"
    case .collision(let path): "内容が異なる同名ファイルがあるため停止しました（上書きなし）: \(path)"
    case .verification(let path): "コピー検証に失敗しました: \(path)"
    }
  }
}

/// All directory scans, copies and byte comparisons run on a detached utility task.
public struct CardIngestService: Sendable {
  public typealias MountValidator = @Sendable (URL) throws -> Void
  private let validateMount: MountValidator
  private let afterCopy: @Sendable (URL, URL) throws -> Void

  public init(mountValidator: @escaping MountValidator = Self.validateMountedDestination) {
    validateMount = mountValidator
    afterCopy = { _, _ in }
  }

  // Fault injection exercises the actual post-copy verification and cleanup path in tests.
  init(mountValidator: @escaping MountValidator, afterCopy: @escaping @Sendable (URL, URL) throws -> Void) {
    validateMount = mountValidator; self.afterCopy = afterCopy
  }

  public func run(_ request: CardIngestRequest,
                  progress: @escaping @Sendable (CardIngestProgress) async -> Void = { _ in }) async throws -> CardIngestResult {
    let worker = Task.detached(priority: .utility) { try await execute(request, progress: progress) }
    return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
  }

  public static func validEventName(_ name: String) -> Bool {
    !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name != "." && name != ".."
      && !name.contains("/") && !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
  }

  public static func destinationName(for source: URL) -> String {
    source.deletingLastPathComponent().lastPathComponent + "_" + source.lastPathComponent
  }

  public static func validateMountedDestination(_ root: URL) throws {
    let parts = root.standardizedFileURL.pathComponents
    guard root.isFileURL, parts.count >= 3, parts[1] == "Volumes" else {
      throw CardIngestError.invalidDestination(root.path)
    }
    let volume = URL(fileURLWithPath: "/Volumes").appendingPathComponent(parts[2])
    let mounted = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil) ?? []
    guard mounted.contains(where: { $0.standardizedFileURL.path == volume.path }) else {
      throw CardIngestError.unmounted(volume.path)
    }
  }

  /// Call off the main thread: querying mounted volumes and DCIM can block on device I/O.
  public static func discoverDCIM(mountedVolumes: [URL]? = nil) -> [URL] {
    let volumes = mountedVolumes ?? FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil) ?? []
    return volumes.filter { $0.standardizedFileURL.path.hasPrefix("/Volumes/") || mountedVolumes != nil }
      .compactMap { volume -> URL? in
        let dcim = volume.appendingPathComponent("DCIM", isDirectory: true)
        guard (try? checkDirectory(dcim)) != nil else { return nil }
        return dcim
      }.sorted { $0.path < $1.path }
  }

  private func execute(_ request: CardIngestRequest,
                       progress: @escaping @Sendable (CardIngestProgress) async -> Void) async throws -> CardIngestResult {
    try Task.checkCancellation()
    guard Self.validEventName(request.eventName) else { throw CardIngestError.invalidEvent }
    let fm = FileManager.default
    let ssd = request.mode == .ingest ? request.ssdRoot : nil
    let hdd = request.mode == .hddFoldersOnly || !request.ssdOnly ? request.hddRoot : nil
    if request.mode == .ingest && ssd == nil { throw CardIngestError.invalidDestination("") }
    if (request.mode == .hddFoldersOnly || !request.ssdOnly) && hdd == nil {
      throw CardIngestError.invalidDestination("")
    }
    let roots = [ssd, hdd].compactMap { $0?.standardizedFileURL }
    for root in roots { try validateMount(root); try Self.rejectSymlinkComponents(root) }
    var files: [URL] = []
    if request.mode == .ingest {
      guard let dcim = request.dcim else { throw CardIngestError.missingDCIM }
      try Self.checkDirectory(dcim)
      let card = dcim.standardizedFileURL.path
      for root in roots {
        let path = root.standardizedFileURL.path
        guard path != card, !path.hasPrefix(card + "/"), !card.hasPrefix(path + "/") else {
          throw CardIngestError.unsafePath(path)
        }
      }
      files = try Self.scan(dcim)
    }
    let destination = ssd?.appendingPathComponent(request.eventName, isDirectory: true)
    var folders = destination.map { [$0] } ?? []
    if let hdd {
      folders += ["data", "developped", "developp-logo"].map {
        hdd.appendingPathComponent($0, isDirectory: true).appendingPathComponent(request.eventName, isDirectory: true)
      }
    }
    // Validate every destination before the first mkdir; an offline HDD must not leave an SSD event behind.
    for folder in folders { try Self.rejectSymlinkComponents(folder) }
    for folder in folders {
      try Task.checkCancellation()
      for root in roots { try validateMount(root) }
      try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    var state = CardIngestProgress(total: files.count)
    await progress(state)
    for source in files {
      try Task.checkCancellation()
      for root in roots { try validateMount(root) }
      guard let destination else { break }
      try Self.checkDirectory(destination)
      let target = destination.appendingPathComponent(Self.destinationName(for: source))
      state.currentFile = source.lastPathComponent
      await progress(state)
      if Self.exists(target) {
        guard try Self.identical(source, target) else { throw CardIngestError.collision(target.path) }
        state.skipped += 1
      } else {
        try Self.copyVerified(source, target, afterCopy: afterCopy)
        state.copied += 1
      }
      await progress(state)
    }
    try Task.checkCancellation()
    state.currentFile = nil
    await progress(state)
    return CardIngestResult(destination: destination, folders: folders, copied: state.copied, skipped: state.skipped)
  }

  private static func exists(_ url: URL) -> Bool {
    var info = stat()
    return lstat(url.path, &info) == 0
  }

  private static func rejectSymlinkComponents(_ url: URL) throws {
    guard url.isFileURL else { throw CardIngestError.unsafePath(url.path) }
    var current = URL(fileURLWithPath: "/", isDirectory: true)
    for component in url.standardizedFileURL.pathComponents.dropFirst() {
      current.appendPathComponent(component)
      var info = stat()
      if lstat(current.path, &info) == 0 {
        if info.st_mode & S_IFMT == S_IFLNK {
          // Foundation canonicalizes /private/var back to /var. These OS aliases are
          // trusted ancestors for temporary test directories, never traversed card entries.
          let systemAlias = ["/var": "/private/var", "/tmp": "/private/tmp", "/etc": "/private/etc"]
          let link = try FileManager.default.destinationOfSymbolicLink(atPath: current.path)
          guard let expected = systemAlias[current.path], link == expected || "/" + link == expected else {
            throw CardIngestError.unsafePath(current.path)
          }
        }
      } else if errno != ENOENT { throw posixError() }
    }
  }

  private static func checkDirectory(_ url: URL) throws {
    try rejectSymlinkComponents(url)
    var info = stat()
    guard lstat(url.path, &info) == 0 else { throw posixError() }
    guard info.st_mode & S_IFMT == S_IFDIR else { throw CardIngestError.unsafePath(url.path) }
  }

  private static func scan(_ dcim: URL) throws -> [URL] {
    var pending = [dcim], files: [URL] = []
    while let folder = pending.popLast() {
      try Task.checkCancellation()
      try checkDirectory(folder)
      for child in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
        try Task.checkCancellation()
        var info = stat()
        guard lstat(child.path, &info) == 0 else { throw posixError() }
        switch info.st_mode & S_IFMT {
        case S_IFDIR: pending.append(child)
        case S_IFREG where child.pathExtension.lowercased() == "arw": files.append(child)
        default: break // Never traverse directory links or read file links, devices or pipes.
        }
      }
    }
    return files.sorted { $0.path < $1.path }
  }

  private static func openRegular(_ url: URL) throws -> FileHandle {
    try rejectSymlinkComponents(url)
    let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { throw posixError() }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
      close(fd); throw CardIngestError.unsafePath(url.path)
    }
    return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
  }

  static func identical(_ source: URL, _ target: URL) throws -> Bool {
    let a = try openRegular(source), b = try openRegular(target)
    defer { try? a.close(); try? b.close() }
    while true {
      try Task.checkCancellation()
      let left = try a.read(upToCount: 1024 * 1024) ?? Data()
      let right = try b.read(upToCount: 1024 * 1024) ?? Data()
      if left != right { return false }
      if left.isEmpty { return true }
    }
  }

  private static func copyVerified(_ source: URL, _ target: URL,
                                   afterCopy: @Sendable (URL, URL) throws -> Void) throws {
    let input = try openRegular(source)
    defer { try? input.close() }
    try checkDirectory(target.deletingLastPathComponent())
    let fd = open(target.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
    guard fd >= 0 else {
      if errno == EEXIST { throw CardIngestError.collision(target.path) }
      throw posixError()
    }
    let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var verified = false
    defer {
      // Never remove an unrelated replacement placed here by another process.
      if !verified {
        var created = stat(), current = stat()
        if fstat(fd, &created) == 0, lstat(target.path, &current) == 0,
           created.st_dev == current.st_dev, created.st_ino == current.st_ino,
           current.st_mode & S_IFMT == S_IFREG {
          _ = unlink(target.path)
        }
      }
      try? output.close()
    }
    while true {
      try Task.checkCancellation()
      guard let chunk = try input.read(upToCount: 1024 * 1024), !chunk.isEmpty else { break }
      try output.write(contentsOf: chunk)
    }
    guard fcopyfile(input.fileDescriptor, output.fileDescriptor, nil, copyfile_flags_t(COPYFILE_STAT)) == 0 else {
      throw posixError()
    }
    try output.synchronize()
    try afterCopy(source, target)
    guard try identical(source, target) else { throw CardIngestError.verification(source.standardizedFileURL.path) }
    try Task.checkCancellation()
    verified = true
  }

  private static func posixError() -> NSError { NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
}
