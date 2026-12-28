import CryptoKit
import Darwin
import Foundation

public enum FileIntegrity {
  struct ManifestItem: Codable {
    let path: String
    let kind: String
    let digest: String
  }

  public static func sha256(at url: URL) throws -> String {
    try sha256(at: url) { _ in }
  }

  static func sha256(at url: URL, onRead: (Int64) -> Void) throws -> String {
    let fd = url.withUnsafeFileSystemRepresentation { ptr -> Int32 in
      guard let ptr else { return -1 }
      return Darwin.open(ptr, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    }
    if fd < 0 {
      let err = errno
      if err == ELOOP {
        throw CoveError.unsupported("SHA-256の対象は通常ファイルのみです。")
      }
      throw NSError(
        domain: NSPOSIXErrorDomain, code: Int(err),
        userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(err))])
    }
    defer { Darwin.close(fd) }
    var st = stat()
    guard fstat(fd, &st) == 0 else {
      let err = errno
      throw NSError(
        domain: NSPOSIXErrorDomain, code: Int(err),
        userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(err))])
    }
    guard (st.st_mode & S_IFMT) == S_IFREG else {
      throw CoveError.unsupported("SHA-256の対象は通常ファイルのみです。")
    }
    var hash = SHA256()
    var buffer = [UInt8](repeating: 0, count: 1_048_576)
    while true {
      try Task.checkCancellation()
      let readCount = buffer.withUnsafeMutableBytes { raw -> Int in
        guard let base = raw.baseAddress else { return 0 }
        return Darwin.read(fd, base, raw.count)
      }
      if readCount > 0 {
        hash.update(data: Data(buffer.prefix(readCount)))
        onRead(Int64(readCount))
      } else if readCount == 0 {
        break
      } else {
        let err = errno
        if err == EINTR { continue }
        throw NSError(
          domain: NSPOSIXErrorDomain, code: Int(err),
          userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(err))])
      }
    }
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
  }

  static func digest(for items: [ManifestItem]) throws -> String {
    let sorted = items.sorted { $0.path < $1.path }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return SHA256.hash(data: try encoder.encode(sorted)).map { String(format: "%02x", $0) }.joined()
  }

  public static func manifest(at root: URL) throws -> String {
    try manifest(at: root) { _, _ in }
  }

  static func manifest(at root: URL, onRead: (Int64, String) -> Void) throws -> String {
    // Tests set this for the current task to prove which roots a copy re-reads.
    // Production leaves it unset, so this is a nil check.
    ManifestReadTrace.box?.add(root.standardizedFileURL.path)
    var items: [ManifestItem] = []
    var pending: [(URL, String)] = [(URL(fileURLWithPath: root.standardizedFileURL.path), "")]
    while let (url, relative) = pending.popLast() {
      try Task.checkCancellation()
      let fresh = URL(fileURLWithPath: url.path)
      let entry = try FileEntry(url: fresh)
      if entry.isSymbolicLink {
        items.append(
          ManifestItem(
            path: relative, kind: "link",
            digest: try FileManager.default.destinationOfSymbolicLink(atPath: fresh.path)))
      } else if entry.isDirectory {
        items.append(ManifestItem(path: relative, kind: "directory", digest: ""))
        for child in try FileManager.default.contentsOfDirectory(
          at: fresh, includingPropertiesForKeys: nil)
        {
          pending.append((URL(fileURLWithPath: child.path), relative + "/" + child.lastPathComponent))
        }
      } else {
        let name = fresh.lastPathComponent
        let fileDigest = try sha256(at: fresh) { bytes in
          onRead(bytes, name)
        }
        items.append(ManifestItem(path: relative, kind: "file", digest: fileDigest))
      }
    }
    return try digest(for: items)
  }
}

/// Counts `FileIntegrity.manifest` calls on the current task. Unset unless a test opts in.
enum ManifestReadTrace {
  @TaskLocal static var box: Box?
  final class Box: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []
    func add(_ path: String) {
      lock.lock()
      values.append(path)
      lock.unlock()
    }
    func snapshot() -> [String] {
      lock.lock()
      defer { lock.unlock() }
      return values
    }
  }
}

public enum FileTransferPhase: String, Sendable, Equatable {
  case preparing
  case copying
  case verifying
  case trashingSource
}

public struct FileTransferProgress: Sendable, Equatable {
  public let phase: FileTransferPhase
  public let completedBytes: Int64
  public let totalBytes: Int64
  /// Monotonic 0...1 progress across this item's transfer (nil while indeterminate).
  public let fractionCompleted: Double?
  /// Phase-local 0...1 progress for single-item display (nil while indeterminate).
  public let phaseFraction: Double?
  public let currentFileName: String?

  public init(
    phase: FileTransferPhase,
    completedBytes: Int64 = 0,
    totalBytes: Int64 = 0,
    fractionCompleted: Double? = nil,
    phaseFraction: Double? = nil,
    currentFileName: String? = nil
  ) {
    self.phase = phase
    self.completedBytes = completedBytes
    self.totalBytes = totalBytes
    self.fractionCompleted = fractionCompleted
    self.phaseFraction = phaseFraction
    self.currentFileName = currentFileName
  }
}

public struct UndoOutcome: Sendable, Equatable {
  public let message: String
  public let revealedURL: URL?
  public let previousURL: URL?
  public let isDirectory: Bool
  public init(message: String, revealedURL: URL?, previousURL: URL? = nil, isDirectory: Bool = false) {
    self.message = message
    self.revealedURL = revealedURL
    self.previousURL = previousURL
    self.isDirectory = isDirectory
  }
}

public struct EmptyTrashFailure: Sendable, Equatable {
  public let path: String
  public let reason: String
  public init(path: String, reason: String) {
    self.path = path
    self.reason = reason
  }
}

public struct EmptyTrashOutcome: Sendable, Equatable {
  public let removedCount: Int
  public let failures: [EmptyTrashFailure]
  public let inaccessibleDirectories: [URL]
  public let permissionDenied: Bool

  public init(
    removedCount: Int,
    failures: [EmptyTrashFailure] = [],
    inaccessibleDirectories: [URL] = [],
    permissionDenied: Bool = false
  ) {
    self.removedCount = removedCount
    self.failures = failures
    self.inaccessibleDirectories = inaccessibleDirectories
    self.permissionDenied = permissionDenied
  }
}

public actor FileOperations: FileOperating {
  typealias ExclusiveRenameImpl = @Sendable (UnsafePointer<CChar>, UnsafePointer<CChar>) -> Int32
  private let fm = FileManager.default
  private let journalURL: URL
  private let iPhone: IPhoneBrowser
  private let exclusiveRenameImpl: ExclusiveRenameImpl
  private enum Undo: Sendable {
    case folder(URL, String)
    case rename(URL, URL, String, Bool)
    case trash(URL, URL, String)
  }
  private var undoStack: [Undo] = []
  public var canUndo: Bool { !undoStack.isEmpty }
  public init(journalURL: URL, iPhone: IPhoneBrowser = .shared) {
    self.journalURL = journalURL
    self.iPhone = iPhone
    self.exclusiveRenameImpl = Self.systemExclusiveRename
  }
  init(journalURL: URL, exclusiveRenameImpl: @escaping ExclusiveRenameImpl, iPhone: IPhoneBrowser = .shared) {
    self.journalURL = journalURL
    self.iPhone = iPhone
    self.exclusiveRenameImpl = exclusiveRenameImpl
  }
  private static func systemExclusiveRename(
    _ from: UnsafePointer<CChar>,
    _ to: UnsafePointer<CChar>
  ) -> Int32 {
    let code = renamex_np(from, to, UInt32(RENAME_EXCL))
    return code == 0 ? 0 : errno
  }
  public static func validateName(_ name: String) throws {
    guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      ![".", ".."].contains(name),
      name.rangeOfCharacter(from: CharacterSet(charactersIn: "/:\0\n\r")) == nil
    else { throw CoveError.invalidName }
  }
  public static func duplicateCandidateName(for name: String, isDirectory: Bool, attempt: Int) -> String {
    let suffix = attempt <= 1 ? " copy" : " copy \(attempt)"
    if isDirectory { return name + suffix }
    let url = URL(fileURLWithPath: "/" + name)
    let ext = url.pathExtension
    guard !ext.isEmpty else { return name + suffix }
    let stem = url.deletingPathExtension().lastPathComponent
    guard !stem.isEmpty else { return name + suffix }
    return stem + suffix + "." + ext
  }
  private func exists(_ url: URL) -> Bool { (try? fm.attributesOfItem(atPath: url.path)) != nil }
  private func ensureFree(_ url: URL) throws {
    if exists(url) { throw CoveError.collision(url.path) }
  }
  private func identity(_ url: URL) throws -> String {
    let a = try fm.attributesOfItem(atPath: url.path)
    guard let dev = a[.systemNumber] as? NSNumber, let ino = a[.systemFileNumber] as? NSNumber else {
      throw CoveError.unsupported("ファイル識別子を取得できないボリュームです: \(url.path)")
    }
    return "\(dev.uint64Value):\(ino.uint64Value)"
  }
  private func same(_ url: URL, _ id: String) throws {
    guard try identity(url) == id else { throw CoveError.changed(url.path) }
  }
  private func isCaseOnlySameEntry(_ source: URL, _ target: URL) -> Bool {
    let sourceParent = source.deletingLastPathComponent().standardizedFileURL
    let targetParent = target.deletingLastPathComponent().standardizedFileURL
    guard sourceParent == targetParent else { return false }
    let sourceName = source.lastPathComponent
    let targetName = target.lastPathComponent
    guard sourceName != targetName,
      sourceName.caseInsensitiveCompare(targetName) == .orderedSame
    else { return false }
    guard let sourceID = try? identity(source), let targetID = try? identity(target),
      sourceID == targetID
    else { return false }
    guard let siblings = try? fm.contentsOfDirectory(atPath: sourceParent.path) else { return false }
    return siblings.contains(sourceName) && !siblings.contains(targetName)
  }
  private func caseOnlyRename(_ source: URL, to target: URL) throws {
    let temp = source.deletingLastPathComponent().appendingPathComponent(
      ".cove-rename-" + UUID().uuidString)
    try exclusiveRename(source, temp)
    do {
      try exclusiveRename(temp, target)
    } catch {
      try? exclusiveRename(temp, source)
      throw error
    }
  }
  private func log(_ kind: String, _ source: URL, _ target: URL? = nil) throws {
    try fm.createDirectory(
      at: journalURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let record: [String: String] = [
      "date": ISO8601DateFormatter().string(from: Date()), "operation": kind, "source": source.path,
      "destination": target?.path ?? "",
    ]
    var data = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
    data.append(0x0A)
    let fd = journalURL.withUnsafeFileSystemRepresentation { ptr -> Int32 in
      guard let ptr else { return -1 }
      return Darwin.open(ptr, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW, 0o600)
    }
    guard fd >= 0 else {
      let err = errno
      throw CoveError.io("操作ログを書き込めません: \(String(cString: strerror(err)))")
    }
    defer { Darwin.close(fd) }
    try data.withUnsafeBytes { raw in
      guard let base = raw.baseAddress else { return }
      var written = 0
      while written < raw.count {
        let rc = Darwin.write(fd, base.advanced(by: written), raw.count - written)
        if rc > 0 {
          written += rc
        } else {
          let err = errno
          if err == EINTR { continue }
          throw CoveError.io("操作ログを書き込めません: \(String(cString: strerror(err)))")
        }
      }
    }
    _ = fsync(fd)
  }
  private func logBestEffort(_ kind: String, _ source: URL, _ target: URL? = nil) {
    do { try log(kind, source, target) } catch {
      NSLog("Cove journal warning (%@): %@", kind, error.localizedDescription)
    }
  }
  /// Atomic non-overwriting publication, including dangling symlinks at destination.
  /// On volumes without `RENAME_EXCL` (such as ExFAT/FAT32), falls back to an `lstat` collision check
  /// followed immediately by `rename(2)` while preserving non-overwriting behavior.
  func exclusiveRename(_ source: URL, _ destination: URL) throws {
    let err: Int32 = source.withUnsafeFileSystemRepresentation { from in
      destination.withUnsafeFileSystemRepresentation { to in
        guard let from, let to else { return EINVAL }
        return exclusiveRenameImpl(from, to)
      }
    }
    if err != 0 {
      if err == EEXIST { throw CoveError.collision(destination.path) }
      if err == ENOTSUP || err == EOPNOTSUPP {
        try nonAtomicExclusiveRenameFallback(source, destination)
        return
      }
      throw NSError(
        domain: NSPOSIXErrorDomain, code: Int(err),
        userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(err))])
    }
  }
  private func nonAtomicExclusiveRenameFallback(_ source: URL, _ destination: URL) throws {
    let err: Int32 = source.withUnsafeFileSystemRepresentation { from in
      destination.withUnsafeFileSystemRepresentation { to in
        guard let from, let to else { return EINVAL }
        var destStat = stat()
        if lstat(to, &destStat) == 0 {
          return EEXIST
        }
        let statErr = errno
        if statErr != ENOENT {
          return statErr
        }
        let code = Darwin.rename(from, to)
        return code == 0 ? 0 : errno
      }
    }
    if err != 0 {
      if err == EEXIST { throw CoveError.collision(destination.path) }
      throw NSError(
        domain: NSPOSIXErrorDomain, code: Int(err),
        userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(err))])
    }
  }
  private func removeStagingTree(_ container: URL) {
    // Restore owner write bits on read-only staged subdirectories without following symlinks.
    var stack: [URL] = [container]
    while let dir = stack.popLast() {
      _ = dir.withUnsafeFileSystemRepresentation { ptr -> Int32 in
        guard let ptr else { return -1 }
        return chmod(ptr, 0o700)
      }
      if let children = try? fm.contentsOfDirectory(
        at: dir, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
      {
        for child in children {
          if let v = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
             v.isDirectory == true, v.isSymbolicLink != true {
            stack.append(child)
          }
        }
      }
    }
    try? fm.removeItem(at: container)
  }
  public func createFolder(at url: URL) throws {
    try iPhone.denyWrite(url)
    try Self.validateName(url.lastPathComponent)
    try ensureFree(url)
    try log("begin:create-folder", url)
    try fm.createDirectory(at: url, withIntermediateDirectories: false)
    if let id = try? identity(url) { undoStack.append(.folder(url, id)) }
    logBestEffort("done:create-folder", url)
  }
  public func rename(_ source: URL, to name: String) throws -> URL {
    try iPhone.denyWrite(source)
    try Self.validateName(name)
    let normalizedSource = URL(fileURLWithPath: source.standardizedFileURL.path)
    let target = normalizedSource.deletingLastPathComponent().appendingPathComponent(name)
    guard normalizedSource.path != target.standardizedFileURL.path else { return normalizedSource }
    let caseOnly = isCaseOnlySameEntry(normalizedSource, target)
    if !caseOnly { try ensureFree(target) }
    let id = try identity(normalizedSource)
    let isDir = (try? FileEntry(url: normalizedSource).isDirectory) ?? false
    try log("begin:rename", normalizedSource, target)
    if caseOnly {
      try caseOnlyRename(normalizedSource, to: target)
    } else {
      try exclusiveRename(normalizedSource, target)
    }
    undoStack.append(.rename(target, normalizedSource, id, isDir))
    logBestEffort("done:rename", normalizedSource, target)
    return target
  }
  public func duplicate(_ source: URL) throws -> URL {
    try duplicate(source, progress: nil)
  }
  public func duplicate(
    _ source: URL,
    progress: (@Sendable (FileTransferProgress) -> Void)?
  ) throws -> URL {
    try Task.checkCancellation()
    try iPhone.denyWrite(source)
    let freshSource = URL(fileURLWithPath: source.standardizedFileURL.path)
    let entry = try FileEntry(url: freshSource)
    let parent = freshSource.deletingLastPathComponent()
    for attempt in 1...1000 {
      try Task.checkCancellation()
      let candidateName = Self.duplicateCandidateName(
        for: entry.name, isDirectory: entry.isDirectory, attempt: attempt)
      let destination = parent.appendingPathComponent(candidateName)
      if exists(destination) { continue }
      do {
        try copy(source, to: destination, progress: progress)
        return destination
      } catch CoveError.collision {
        continue
      }
    }
    throw CoveError.collision(parent.appendingPathComponent(entry.name + " copy").path)
  }
  /// Computes logical regular-file byte total without following symlinks.
  public func logicalBytes(of source: URL) throws -> Int64 {
    var total: Int64 = 0
    var pending: [URL] = [URL(fileURLWithPath: source.standardizedFileURL.path)]
    while let url = pending.popLast() {
      try Task.checkCancellation()
      let fresh = URL(fileURLWithPath: url.path)
      let entry = try FileEntry(url: fresh)
      if entry.isSymbolicLink {
        continue
      } else if entry.isDirectory {
        for child in try fm.contentsOfDirectory(at: fresh, includingPropertiesForKeys: nil) {
          pending.append(URL(fileURLWithPath: child.path))
        }
      } else {
        total += max(0, entry.size)
      }
    }
    return total
  }
  private func streamCopyRegularFile(
    from source: URL,
    to destination: URL,
    onBytes: (Int64) -> Void
  ) throws -> String {
    let srcFD = source.withUnsafeFileSystemRepresentation { ptr -> Int32 in
      guard let ptr else { return -1 }
      return Darwin.open(ptr, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    }
    if srcFD < 0 {
      let err = errno
      if err == ELOOP {
        throw CoveError.unsupported("SHA-256の対象は通常ファイルのみです。")
      }
      throw NSError(
        domain: NSPOSIXErrorDomain, code: Int(err),
        userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(err))])
    }
    defer { Darwin.close(srcFD) }
    var st = stat()
    guard fstat(srcFD, &st) == 0 else {
      let err = errno
      throw NSError(
        domain: NSPOSIXErrorDomain, code: Int(err),
        userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(err))])
    }
    guard (st.st_mode & S_IFMT) == S_IFREG else {
      throw CoveError.unsupported("SHA-256の対象は通常ファイルのみです。")
    }

    let dstFD = destination.withUnsafeFileSystemRepresentation { ptr -> Int32 in
      guard let ptr else { return -1 }
      return Darwin.open(ptr, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
    }
    if dstFD < 0 {
      let err = errno
      if err == EEXIST { throw CoveError.collision(destination.path) }
      throw NSError(
        domain: NSPOSIXErrorDomain, code: Int(err),
        userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(err))])
    }
    defer { Darwin.close(dstFD) }

    var hash = SHA256()
    var buffer = [UInt8](repeating: 0, count: 1_048_576)
    while true {
      try Task.checkCancellation()
      let readCount = buffer.withUnsafeMutableBytes { raw -> Int in
        guard let base = raw.baseAddress else { return 0 }
        return Darwin.read(srcFD, base, raw.count)
      }
      if readCount > 0 {
        hash.update(data: Data(buffer.prefix(readCount)))
        try buffer.withUnsafeBytes { raw in
          guard let base = raw.baseAddress else { return }
          var written = 0
          while written < readCount {
            try Task.checkCancellation()
            let rc = Darwin.write(dstFD, base.advanced(by: written), readCount - written)
            if rc > 0 {
              written += rc
            } else {
              let err = errno
              if err == EINTR { continue }
              throw NSError(
                domain: NSPOSIXErrorDomain, code: Int(err),
                userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(err))])
            }
          }
        }
        onBytes(Int64(readCount))
      } else if readCount == 0 {
        break
      } else {
        let err = errno
        if err == EINTR { continue }
        throw NSError(
          domain: NSPOSIXErrorDomain, code: Int(err),
          userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(err))])
      }
    }

    if fcopyfile(srcFD, dstFD, nil, copyfile_flags_t(COPYFILE_STAT | COPYFILE_XATTR)) != 0 {
      let metaErr = errno
      if metaErr == ENOTSUP || metaErr == EOPNOTSUPP || metaErr == EPERM || metaErr == EINVAL {
        _ = fcopyfile(srcFD, dstFD, nil, copyfile_flags_t(COPYFILE_STAT))
      }
    }
    _ = fsync(dstFD)
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
  }
  private func streamCopyTree(
    from source: URL,
    to staging: URL,
    onBytes: (Int64, String) -> Void
  ) throws -> String {
    var items: [FileIntegrity.ManifestItem] = []
    var copiedDirectories: [(URL, URL)] = []
    var pending: [(URL, URL, String)] = [(URL(fileURLWithPath: source.standardizedFileURL.path), staging, "")]
    while let (src, dst, relative) = pending.popLast() {
      try Task.checkCancellation()
      let freshSrc = URL(fileURLWithPath: src.path)
      let entry = try FileEntry(url: freshSrc)
      if entry.isSymbolicLink {
        let linkTarget = try fm.destinationOfSymbolicLink(atPath: freshSrc.path)
        try fm.createSymbolicLink(atPath: dst.path, withDestinationPath: linkTarget)
        items.append(FileIntegrity.ManifestItem(path: relative, kind: "link", digest: linkTarget))
      } else if entry.isDirectory {
        try fm.createDirectory(
          at: dst, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        copiedDirectories.append((freshSrc, dst))
        items.append(FileIntegrity.ManifestItem(path: relative, kind: "directory", digest: ""))
        for child in try fm.contentsOfDirectory(at: freshSrc, includingPropertiesForKeys: nil) {
          let childName = child.lastPathComponent
          pending.append((
            URL(fileURLWithPath: child.path),
            dst.appendingPathComponent(childName),
            relative + "/" + childName
          ))
        }
      } else {
        let fileName = freshSrc.lastPathComponent
        let fileDigest = try streamCopyRegularFile(from: freshSrc, to: dst) { bytes in
          onBytes(bytes, fileName)
        }
        items.append(FileIntegrity.ManifestItem(path: relative, kind: "file", digest: fileDigest))
      }
    }
    // Restore directory metadata bottom-up so read-only parents stay writable while populating children.
    for (srcDir, dstDir) in copiedDirectories.reversed() {
      srcDir.withUnsafeFileSystemRepresentation { s in
        dstDir.withUnsafeFileSystemRepresentation { d in
          guard let s, let d else { return }
          _ = copyfile(s, d, nil, copyfile_flags_t(COPYFILE_STAT))
        }
      }
    }
    return try FileIntegrity.digest(for: items)
  }
  public func copy(_ source: URL, to destination: URL) throws {
    try copy(source, to: destination, progress: nil, verify: true)
  }
  public func copy(_ source: URL, to destination: URL, verify: Bool) throws {
    try copy(source, to: destination, progress: nil, verify: verify)
  }
  public func copy(
    _ source: URL,
    to destination: URL,
    progress: (@Sendable (FileTransferProgress) -> Void)?,
    verify: Bool = true
  ) throws {
    try Task.checkCancellation()
    try iPhone.denyWrite(destination)
    try Self.validateName(destination.lastPathComponent)
    try ensureFree(destination)
    let normalizedSource = URL(fileURLWithPath: source.standardizedFileURL.path)
    // iPhone copies always re-check. The preference does not apply to them.
    let shouldVerify = verify || iPhone.isManaged(normalizedSource)
    // Verified copies still report copying as the first half and verification as the second.
    let copyFractionScale = shouldVerify ? 0.5 : 1.0
    if iPhone.isManaged(normalizedSource) {
      progress?(FileTransferProgress(phase: .preparing, currentFileName: normalizedSource.lastPathComponent))
      try iPhone.materialize(normalizedSource)
    }
    let sourceEntry = try FileEntry(url: normalizedSource)
    if sourceEntry.isDirectory && !sourceEntry.isSymbolicLink {
      let sourcePath = source.resolvingSymlinksInPath().standardizedFileURL.path
      let parent = destination.deletingLastPathComponent().resolvingSymlinksInPath()
        .standardizedFileURL.path
      guard sourcePath != "/" && parent != sourcePath && !parent.hasPrefix(sourcePath + "/") else {
        throw CoveError.unsupported("フォルダを自身の内側へコピーできません。")
      }
    }
    let rootName = normalizedSource.lastPathComponent
    progress?(FileTransferProgress(phase: .preparing, currentFileName: rootName))
    let totalBytes = try logicalBytes(of: normalizedSource)
    try log("begin:copy", source, destination)
    let container = destination.deletingLastPathComponent().appendingPathComponent(
      ".cove-stage-" + UUID().uuidString)
    try fm.createDirectory(
      at: container, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let staging = container.appendingPathComponent("payload")
    // Only this operation's successfully created private staging tree is removed.
    defer { removeStagingTree(container) }

    var lastEmitTime: CFAbsoluteTime = 0
    func emitThrottled(_ value: FileTransferProgress, force: Bool = false) {
      guard let progress else { return }
      let now = CFAbsoluteTimeGetCurrent()
      if force || now - lastEmitTime >= 0.06 {
        lastEmitTime = now
        progress(value)
      }
    }

    emitThrottled(
      FileTransferProgress(
        phase: .copying,
        completedBytes: 0,
        totalBytes: totalBytes,
        fractionCompleted: 0,
        phaseFraction: 0,
        currentFileName: rootName),
      force: true)

    var copiedBytes: Int64 = 0
    let before = try streamCopyTree(from: normalizedSource, to: staging) { delta, name in
      copiedBytes += delta
      let phaseFrac = totalBytes > 0 ? min(1.0, Double(copiedBytes) / Double(totalBytes)) : 1.0
      emitThrottled(
        FileTransferProgress(
          phase: .copying,
          completedBytes: min(copiedBytes, totalBytes),
          totalBytes: totalBytes,
          fractionCompleted: copyFractionScale * phaseFrac,
          phaseFraction: phaseFrac,
          currentFileName: name))
    }
    emitThrottled(
      FileTransferProgress(
        phase: .copying,
        completedBytes: totalBytes,
        totalBytes: totalBytes,
        fractionCompleted: copyFractionScale,
        phaseFraction: 1.0,
        currentFileName: rootName),
      force: true)

    if shouldVerify {
      emitThrottled(
        FileTransferProgress(
          phase: .verifying,
          completedBytes: 0,
          totalBytes: totalBytes,
          fractionCompleted: 0.5,
          phaseFraction: 0,
          currentFileName: rootName),
        force: true)

      let verifyTotalBytes = totalBytes * 2
      var verifiedReadBytes: Int64 = 0
      let copied = try FileIntegrity.manifest(at: staging) { delta, name in
        verifiedReadBytes += delta
        let phaseFrac = verifyTotalBytes > 0
          ? min(1.0, Double(verifiedReadBytes) / Double(verifyTotalBytes)) : 1.0
        let displayBytes = min(totalBytes, verifiedReadBytes / 2)
        emitThrottled(
          FileTransferProgress(
            phase: .verifying,
            completedBytes: displayBytes,
            totalBytes: totalBytes,
            fractionCompleted: 0.5 + 0.5 * phaseFrac,
            phaseFraction: phaseFrac,
            currentFileName: name))
      }
      let recheckedSource = try FileIntegrity.manifest(at: normalizedSource) { delta, name in
        verifiedReadBytes += delta
        let phaseFrac = verifyTotalBytes > 0
          ? min(1.0, Double(verifiedReadBytes) / Double(verifyTotalBytes)) : 1.0
        let displayBytes = min(totalBytes, verifiedReadBytes / 2)
        emitThrottled(
          FileTransferProgress(
            phase: .verifying,
            completedBytes: displayBytes,
            totalBytes: totalBytes,
            fractionCompleted: 0.5 + 0.5 * phaseFrac,
            phaseFraction: phaseFrac,
            currentFileName: name))
      }
      guard before == copied, recheckedSource == before else {
        throw CoveError.verificationFailed
      }
      emitThrottled(
        FileTransferProgress(
          phase: .verifying,
          completedBytes: totalBytes,
          totalBytes: totalBytes,
          fractionCompleted: 1.0,
          phaseFraction: 1.0,
          currentFileName: rootName),
        force: true)
    }

    try Task.checkCancellation()
    try exclusiveRename(staging, destination)
    logBestEffort(shouldVerify ? "done:verified-copy" : "done:unverified-copy", source, destination)
  }
  public func moveFile(_ source: URL, to destination: URL) throws {
    try moveFile(source, to: destination, progress: nil, verify: true)
  }
  public func moveFile(_ source: URL, to destination: URL, verify: Bool) throws {
    try moveFile(source, to: destination, progress: nil, verify: verify)
  }
  public func moveFile(
    _ source: URL,
    to destination: URL,
    progress: (@Sendable (FileTransferProgress) -> Void)?,
    verify: Bool = true
  ) throws {
    if iPhone.isManaged(source) { throw CoveError.unsupported(IPhoneBrowser.moveMessage) }
    try iPhone.denyWrite(destination)
    let normalizedSource = URL(fileURLWithPath: source.standardizedFileURL.path)
    let e = try FileEntry(url: normalizedSource)
    guard !e.isDirectory && !e.isSymbolicLink else {
      throw CoveError.unsupported("初期版の検証付き移動は通常ファイルのみ対応します。フォルダはコピーをご利用ください。")
    }
    if !verify {
      // Leave the source. An unverified copy is not a reason to trash it.
      try copy(source, to: destination, progress: progress, verify: false)
      logBestEffort("done:unverified-copy-kept-source", source, destination)
      return
    }
    let id = try identity(source)
    try copy(source, to: destination, progress: progress, verify: true)
    try same(source, id)
    progress?(
      FileTransferProgress(
        phase: .trashingSource,
        completedBytes: e.size,
        totalBytes: e.size,
        fractionCompleted: 1.0,
        phaseFraction: 1.0,
        currentFileName: e.name))
    try Task.checkCancellation()
    try trash(source)  // Reversible source removal only after verification.
    logBestEffort("done:verified-move", source, destination)
  }
  public func trash(_ url: URL) throws {
    try iPhone.denyWrite(url)
    let id = try identity(url)
    try log("begin:trash", url)
    var result: NSURL?
    try fm.trashItem(at: url, resultingItemURL: &result)
    if let trashed = result as URL? { undoStack.append(.trash(trashed, url, id)) }
    logBestEffort("done:trash", url, result as URL?)
  }

  /// Permanently removes direct children of verified Trash directories only.
  /// Never removes the Trash directory itself, never deletes outside Trash, and never follows symlinks.
  public func emptyTrash(
    in directories: [URL]? = nil,
    homeTrash: URL = DirectoryService.homeTrashURL()
  ) throws -> EmptyTrashOutcome {
    try Task.checkCancellation()
    let dirs = directories ?? DirectoryService.trashDirectories(homeTrash: homeTrash)
    var removedCount = 0
    var failures: [EmptyTrashFailure] = []
    var inaccessible: [URL] = []
    var scannedCount = 0
    var sawPermissionDenied = false

    for rawDir in dirs {
      try Task.checkCancellation()
      let dir = URL(fileURLWithPath: rawDir.standardizedFileURL.path)
      guard DirectoryService.isPathInTrash(dir, homeTrash: homeTrash) else {
        throw CoveError.unsupported("ゴミ箱以外のフォルダは空にできません: \(dir.path)")
      }
      let dirValues: URLResourceValues
      do {
        dirValues = try dir.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
      } catch let error where DirectoryService.isTrashPermissionError(error) {
        inaccessible.append(dir)
        sawPermissionDenied = true
        continue
      } catch {
        continue
      }
      guard dirValues.isSymbolicLink != true else {
        inaccessible.append(dir)
        continue
      }
      if dirValues.isDirectory != true {
        continue
      }

      let children: [URL]
      do {
        children = try fm.contentsOfDirectory(
          at: dir,
          includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
          options: [])
        scannedCount += 1
      } catch let error where DirectoryService.isTrashPermissionError(error) {
        inaccessible.append(dir)
        sawPermissionDenied = true
        continue
      } catch let error as CocoaError
        where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile
      {
        continue
      } catch {
        inaccessible.append(dir)
        continue
      }

      let allNames = Set(children.map(\.lastPathComponent))
      var userChildren: [URL] = []
      var companionMetadata: [URL] = []
      for child in children {
        let name = child.lastPathComponent
        if name == ".localized" {
          continue
        }
        if name == ".DS_Store" {
          companionMetadata.append(child)
          continue
        }
        if name.hasPrefix("._") && allNames.contains(String(name.dropFirst(2))) {
          companionMetadata.append(child)
          continue
        }
        userChildren.append(child)
      }

      guard !userChildren.isEmpty else { continue }
      try log("begin:empty-trash", dir)
      for child in userChildren {
        try Task.checkCancellation()
        let childURL = URL(fileURLWithPath: dir.appendingPathComponent(child.lastPathComponent).standardizedFileURL.path)
        guard DirectoryService.isPathInTrash(childURL, homeTrash: homeTrash), childURL.path != dir.path else {
          continue
        }
        let childValues = try? childURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        if childValues?.isDirectory == true && childValues?.isSymbolicLink != true {
          // Make read-only trashed subdirectories writable without following symlinks.
          var stack: [URL] = [childURL]
          while let currentDir = stack.popLast() {
            _ = currentDir.withUnsafeFileSystemRepresentation { ptr -> Int32 in
              guard let ptr else { return -1 }
              return chmod(ptr, 0o700)
            }
            if let grandChildren = try? fm.contentsOfDirectory(
              at: currentDir, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [])
            {
              for gc in grandChildren {
                if let v = try? gc.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                   v.isDirectory == true, v.isSymbolicLink != true
                {
                  stack.append(gc)
                }
              }
            }
          }
        }
        do {
          try fm.removeItem(at: childURL)
          removedCount += 1
        } catch {
          failures.append(EmptyTrashFailure(path: childURL.path, reason: error.localizedDescription))
        }
      }
      for meta in companionMetadata {
        let metaURL = URL(fileURLWithPath: dir.appendingPathComponent(meta.lastPathComponent).standardizedFileURL.path)
        guard DirectoryService.isPathInTrash(metaURL, homeTrash: homeTrash), metaURL.path != dir.path else {
          continue
        }
        try? fm.removeItem(at: metaURL)
      }
      logBestEffort("done:empty-trash", dir)
    }

    // Prune undo entries whose trashed files were just permanently deleted.
    undoStack.removeAll { item in
      if case .trash(let trashedURL, _, _) = item {
        return !exists(trashedURL)
      }
      return false
    }

    return EmptyTrashOutcome(
      removedCount: removedCount,
      failures: failures,
      inaccessibleDirectories: inaccessible,
      permissionDenied: sawPermissionDenied && scannedCount == 0)
  }

  /// Resolves the original location of a trashed item using:
  /// 1. In-memory Undo history
  /// 2. Persistent Cove audit journal (`operations.jsonl`, survives restarts)
  /// 3. Read-only Finder `.DS_Store` (`ptbL`/`ptbN`) metadata fallback
  public func originalLocationForTrashedItem(
    _ trashedURL: URL,
    homeTrash: URL = DirectoryService.homeTrashURL()
  ) -> URL? {
    let std = URL(fileURLWithPath: trashedURL.standardizedFileURL.path)
    guard DirectoryService.isPathInTrash(std, homeTrash: homeTrash) else { return nil }

    // 1. In-memory undo stack (newest first).
    for item in undoStack.reversed() {
      if case .trash(let current, let original, _) = item,
         current.standardizedFileURL.path == std.path
      {
        let resolved = URL(fileURLWithPath: original.standardizedFileURL.path)
        if !DirectoryService.isPathInTrash(resolved, homeTrash: homeTrash) {
          return resolved
        }
      }
    }

    // 2. Persistent operations.jsonl journal (newest first, survives app restarts).
    if let journalMatch = latestJournalOriginalPath(forTrashedPath: std.path) {
      let resolved = URL(fileURLWithPath: journalMatch).standardizedFileURL
      if !DirectoryService.isPathInTrash(resolved, homeTrash: homeTrash) {
        return URL(fileURLWithPath: resolved.path)
      }
    }

    // 3. Read-only Finder .DS_Store ptbL/ptbN fallback.
    return DSStorePutBackReader.putBackURL(for: std, homeTrash: homeTrash)
  }

  /// Batch-resolves original locations for multiple trashed items in a single journal / `.DS_Store` pass.
  public func originalLocationsForTrashedItems(
    _ trashedURLs: [URL],
    homeTrash: URL = DirectoryService.homeTrashURL()
  ) -> [String: URL] {
    guard !trashedURLs.isEmpty else { return [:] }
    var resolved: [String: URL] = [:]
    var remaining = Set<String>()
    var urlByPath: [String: URL] = [:]
    for raw in trashedURLs {
      let std = URL(fileURLWithPath: raw.standardizedFileURL.path)
      guard DirectoryService.isPathInTrash(std, homeTrash: homeTrash) else { continue }
      remaining.insert(std.path)
      urlByPath[std.path] = std
    }
    guard !remaining.isEmpty else { return [:] }

    // 1. In-memory undo stack (newest first).
    for item in undoStack.reversed() where !remaining.isEmpty {
      if case .trash(let current, let original, _) = item {
        let key = current.standardizedFileURL.path
        if remaining.contains(key) {
          let dest = URL(fileURLWithPath: original.standardizedFileURL.path)
          if !DirectoryService.isPathInTrash(dest, homeTrash: homeTrash) {
            resolved[key] = dest
            remaining.remove(key)
          }
        }
      }
    }

    // 2. Single-pass persistent operations.jsonl scan (newest first).
    if !remaining.isEmpty,
       let raw = try? String(contentsOf: journalURL, encoding: .utf8),
       !raw.isEmpty
    {
      var superseded = Set<String>()
      for line in raw.split(whereSeparator: \.isNewline).reversed() where !remaining.isEmpty {
        guard let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let op = obj["operation"] as? String
        else { continue }
        let source = obj["source"] as? String ?? ""
        let destination = obj["destination"] as? String ?? ""
        if op == "done:trash", !source.isEmpty, !destination.isEmpty {
          let key = URL(fileURLWithPath: destination).standardizedFileURL.path
          if remaining.contains(key) && !superseded.contains(key) {
            let dest = URL(fileURLWithPath: source).standardizedFileURL
            if !DirectoryService.isPathInTrash(dest, homeTrash: homeTrash) {
              resolved[key] = URL(fileURLWithPath: dest.path)
              remaining.remove(key)
            }
          }
        } else if (op == "done:restore-trash" || op == "done:undo-restore"), !source.isEmpty {
          let key = URL(fileURLWithPath: source).standardizedFileURL.path
          if remaining.contains(key) {
            superseded.insert(key)
          }
        } else if op == "done:empty-trash", !source.isEmpty {
          let emptiedDir = URL(fileURLWithPath: source).standardizedFileURL.path
          let prefix = emptiedDir == "/" ? "/" : emptiedDir + "/"
          for key in remaining where key == emptiedDir || key.hasPrefix(prefix) {
            superseded.insert(key)
          }
        }
      }
    }

    // 3. Read-only Finder .DS_Store fallback.
    for key in remaining {
      if let url = urlByPath[key],
         let dest = DSStorePutBackReader.putBackURL(for: url, homeTrash: homeTrash)
      {
        resolved[key] = dest
      }
    }
    return resolved
  }

  private func latestJournalOriginalPath(forTrashedPath trashedPath: String) -> String? {
    guard let raw = try? String(contentsOf: journalURL, encoding: .utf8), !raw.isEmpty else {
      return nil
    }
    let lines = raw.split(whereSeparator: \.isNewline)
    for line in lines.reversed() {
      guard let data = line.data(using: .utf8),
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            let op = obj["operation"] as? String
      else { continue }
      let source = obj["source"] as? String ?? ""
      let destination = obj["destination"] as? String ?? ""
      if op == "done:trash",
         URL(fileURLWithPath: destination).standardizedFileURL.path == trashedPath,
         !source.isEmpty
      {
        return source
      }
      if (op == "done:restore-trash" || op == "done:undo-restore"),
         URL(fileURLWithPath: source).standardizedFileURL.path == trashedPath
      {
        return nil
      }
      if op == "done:empty-trash", !source.isEmpty {
        let emptiedDir = URL(fileURLWithPath: source).standardizedFileURL.path
        let prefix = emptiedDir == "/" ? "/" : emptiedDir + "/"
        if trashedPath == emptiedDir || trashedPath.hasPrefix(prefix) {
          return nil
        }
      }
    }
    return nil
  }

  /// Restores a trashed item back to its known original path without overwriting.
  public func putBackFromTrash(
    _ trashedURL: URL,
    homeTrash: URL = DirectoryService.homeTrashURL()
  ) throws -> URL {
    guard let original = originalLocationForTrashedItem(trashedURL, homeTrash: homeTrash) else {
      throw CoveError.unsupported("元の場所の情報が見つかりません。「指定フォルダへ復元…」で復元先を選択できます。")
    }
    return try restoreFromTrash(trashedURL, to: original, homeTrash: homeTrash)
  }

  /// Moves a trashed item out of Trash to a specific destination URL without overwriting.
  /// Uses atomic `RENAME_EXCL` on the same volume, or verified SHA-256 copy + Trash removal across volumes.
  public func restoreFromTrash(
    _ trashedURL: URL,
    to destinationURL: URL,
    homeTrash: URL = DirectoryService.homeTrashURL()
  ) throws -> URL {
    try Task.checkCancellation()
    let source = URL(fileURLWithPath: trashedURL.standardizedFileURL.path)
    let destination = URL(fileURLWithPath: destinationURL.standardizedFileURL.path)
    guard DirectoryService.isPathInTrash(source, homeTrash: homeTrash) else {
      throw CoveError.unsupported("ゴミ箱内の項目のみ復元できます: \(source.path)")
    }
    guard !DirectoryService.isPathInTrash(destination, homeTrash: homeTrash) else {
      throw CoveError.unsupported("ゴミ箱の中へは復元できません: \(destination.path)")
    }
    try Self.validateName(destination.lastPathComponent)
    guard exists(source) else {
      throw CoveError.io("復元する項目が見つかりません: \(source.path)")
    }
    let parent = destination.deletingLastPathComponent()
    let parentValues = try? parent.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
    guard parentValues?.isDirectory == true, parentValues?.isSymbolicLink != true else {
      throw CoveError.io("復元先フォルダが見つかりません: \(parent.path)")
    }
    try ensureFree(destination)
    try log("begin:restore-trash", source, destination)

    do {
      try exclusiveRename(source, destination)
    } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(EXDEV) {
      // Cross-volume restore: verified copy first, then remove trashed source only after verification succeeds.
      try copy(source, to: destination)
      removeTrashedItemWithoutFollowingSymlinks(source)
    }

    undoStack.removeAll { item in
      if case .trash(let current, _, _) = item {
        return current.standardizedFileURL.path == source.path || !exists(current)
      }
      return false
    }
    logBestEffort("done:restore-trash", source, destination)
    return destination
  }

  private func removeTrashedItemWithoutFollowingSymlinks(_ url: URL) {
    let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
    if values?.isDirectory == true && values?.isSymbolicLink != true {
      var stack: [URL] = [url]
      while let currentDir = stack.popLast() {
        _ = currentDir.withUnsafeFileSystemRepresentation { ptr -> Int32 in
          guard let ptr else { return -1 }
          return chmod(ptr, 0o700)
        }
        if let children = try? fm.contentsOfDirectory(
          at: currentDir, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [])
        {
          for child in children {
            if let v = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
               v.isDirectory == true, v.isSymbolicLink != true
            {
              stack.append(child)
            }
          }
        }
      }
    }
    try? fm.removeItem(at: url)
  }
  public func undo() throws -> String {
    try undoWithOutcome().message
  }
  public func undoWithOutcome() throws -> UndoOutcome {
    guard let last = undoStack.last else { throw CoveError.noUndo }
    let revealed: URL?
    let previous: URL?
    let isDir: Bool
    switch last {
    case .folder(let url, let id):
      try same(url, id)
      guard try fm.contentsOfDirectory(atPath: url.path).isEmpty else {
        throw CoveError.changed(url.path)
      }
      try log("begin:undo-create", url)
      // Trash rather than permanently delete; never recursively remove user data.
      try fm.trashItem(at: url, resultingItemURL: nil)
      undoStack.removeLast()
      logBestEffort("done:undo-create", url)
      revealed = nil
      previous = nil
      isDir = true
    case .rename(let current, let original, let id, let wasDir):
      try same(current, id)
      let caseOnly = isCaseOnlySameEntry(current, original)
      if !caseOnly { try ensureFree(original) }
      try log("begin:undo-restore", current, original)
      if caseOnly {
        try caseOnlyRename(current, to: original)
      } else {
        // Restore atomically without overwriting. Cross-volume restore is conservatively refused.
        try exclusiveRename(current, original)
      }
      undoStack.removeLast()
      logBestEffort("done:undo-restore", current, original)
      revealed = original
      previous = current
      isDir = wasDir
    case .trash(let current, let original, let id):
      try same(current, id)
      try ensureFree(original)
      try log("begin:undo-restore", current, original)
      // Restore atomically without overwriting. Cross-volume restore is conservatively refused.
      try exclusiveRename(current, original)
      undoStack.removeLast()
      logBestEffort("done:undo-restore", current, original)
      revealed = original
      previous = nil
      isDir = false
    }
    return UndoOutcome(
      message: "操作を取り消しました", revealedURL: revealed, previousURL: previous, isDirectory: isDir)
  }
}
