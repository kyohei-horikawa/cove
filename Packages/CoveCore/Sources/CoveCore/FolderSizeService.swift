import Darwin
import Foundation

/// Aggregated logical size of a directory tree, computed without following symlinks
/// or crossing filesystem mount boundaries.
public struct FolderSizeResult: Equatable, Hashable, Sendable {
  public let bytes: Int64
  public let fileCount: Int
  public let inaccessibleCount: Int
  public var isPartial: Bool { inaccessibleCount > 0 }

  public init(bytes: Int64, fileCount: Int, inaccessibleCount: Int = 0) {
    self.bytes = bytes
    self.fileCount = fileCount
    self.inaccessibleCount = inaccessibleCount
  }
}

/// Off-main-thread recursive folder size calculator with bounded concurrency,
/// in-flight deduplication, and modification-aware LRU caching.
public actor FolderSizeService {
  public static let shared = FolderSizeService()

  private struct CacheEntry {
    let modified: Date?
    let result: FolderSizeResult
    var accessOrder: UInt64
  }

  private struct InFlightEntry {
    let id: UUID
    let modified: Date?
    let epoch: UInt64
    let task: Task<FolderSizeResult?, any Error>
    var subscribers: Set<UUID>
  }

  private let maxConcurrent: Int
  private let maxCacheEntries: Int
  private var activeWalks = 0
  private var slotWaiters: [(id: UUID, continuation: CheckedContinuation<Void, any Error>)] = []
  private var cache: [String: CacheEntry] = [:]
  private var inFlight: [String: InFlightEntry] = [:]
  private var accessCounter: UInt64 = 0
  private var invalidationEpoch: UInt64 = 0

  public init(maxConcurrent: Int = 2, maxCacheEntries: Int = 2_000) {
    self.maxConcurrent = max(1, maxConcurrent)
    self.maxCacheEntries = max(1, maxCacheEntries)
  }

  /// Synchronously returns a cached folder size if the stored modification date still matches.
  public func cachedSize(for url: URL, modified: Date?) -> FolderSizeResult? {
    let key = Self.normalizedPath(for: url)
    guard var entry = cache[key], entry.modified == modified else { return nil }
    accessCounter &+= 1
    entry.accessOrder = accessCounter
    cache[key] = entry
    return entry.result
  }

  /// Batch lookup of cached folder sizes for a list of `(url, modified)` pairs.
  public func cachedSizes(for items: [(url: URL, modified: Date?)]) -> [String: FolderSizeResult] {
    var hits: [String: FolderSizeResult] = [:]
    for item in items {
      if let hit = cachedSize(for: item.url, modified: item.modified) {
        hits[Self.normalizedPath(for: item.url)] = hit
      }
    }
    return hits
  }

  /// Calculates (or returns from cache) the recursive logical byte size of a directory.
  /// Returns `nil` when `skipVolumeRoots` is true and `url` is a mounted volume root.
  public func size(
    for url: URL,
    modified: Date?,
    skipVolumeRoots: Bool = true
  ) async throws -> FolderSizeResult? {
    try Task.checkCancellation()
    let key = Self.normalizedPath(for: url)
    if let hit = cachedSize(for: url, modified: modified) {
      return hit
    }

    let subscriberID = UUID()
    let entryID: UUID
    let sharedTask: Task<FolderSizeResult?, any Error>
    if var existing = inFlight[key], existing.modified == modified {
      existing.subscribers.insert(subscriberID)
      inFlight[key] = existing
      entryID = existing.id
      sharedTask = existing.task
    } else {
      if let stale = inFlight.removeValue(forKey: key) {
        stale.task.cancel()
      }
      let id = UUID()
      let epoch = invalidationEpoch
      let normalizedURL = URL(fileURLWithPath: key)
      let task = Task<FolderSizeResult?, any Error> {
        try await self.acquireSlot()
        defer { self.releaseSlot() }
        let worker = Task.detached(priority: .utility) {
          try Self.measure(at: normalizedURL, skipVolumeRoots: skipVolumeRoots)
        }
        return try await withTaskCancellationHandler {
          try await worker.value
        } onCancel: {
          worker.cancel()
        }
      }
      inFlight[key] = InFlightEntry(
        id: id, modified: modified, epoch: epoch, task: task, subscribers: [subscriberID])
      entryID = id
      sharedTask = task
    }

    let result: FolderSizeResult?
    do {
      result = try await withTaskCancellationHandler {
        try await sharedTask.value
      } onCancel: {
        Task { await self.releaseSubscriber(subscriberID, for: key, id: entryID) }
      }
    } catch {
      releaseSubscriber(subscriberID, for: key, id: entryID)
      throw error
    }

    finishInFlight(subscriberID, for: key, id: entryID, modified: modified, result: result)
    return result
  }

  private static func pathMatchesOrContains(_ a: String, _ b: String) -> Bool {
    a == b || a == "/" || b == "/" || a.hasPrefix(b + "/") || b.hasPrefix(a + "/")
  }

  /// Invalidates cached sizes for the specified URLs, their ancestors, and their descendants.
  public func invalidate(affecting urls: [URL]) {
    guard !urls.isEmpty else { return }
    invalidationEpoch &+= 1
    let paths = urls.map(Self.normalizedPath(for:))
    cache = cache.filter { cachedPath, _ in
      !paths.contains { p in Self.pathMatchesOrContains(cachedPath, p) }
    }
    for (key, entry) in inFlight {
      if paths.contains(where: { p in Self.pathMatchesOrContains(key, p) }) {
        entry.task.cancel()
        inFlight.removeValue(forKey: key)
      }
    }
  }

  /// Clears all cached folder sizes and cancels any stale in-flight cache writes.
  public func invalidateAll() {
    invalidationEpoch &+= 1
    cache.removeAll(keepingCapacity: false)
    let running = Array(inFlight.values)
    inFlight.removeAll(keepingCapacity: false)
    for entry in running {
      entry.task.cancel()
    }
  }

  /// Low-level recursive folder size measurement using POSIX `fts_open`.
  /// Never follows symlinks (`FTS_PHYSICAL`), never mutates cwd (`FTS_NOCHDIR`),
  /// and never crosses mount boundaries (`FTS_XDEV`).
  public static func measure(at folder: URL, skipVolumeRoots: Bool = false) throws -> FolderSizeResult? {
    try Task.checkCancellation()
    guard folder.isFileURL else {
      throw CoveError.unsupported("ローカルフォルダのみサイズを計算できます。")
    }
    if IPhoneBrowser.shared.isManaged(folder) { return nil }
    let normalizedPath = Self.normalizedPath(for: folder)
    if skipVolumeRoots {
      if normalizedPath == "/" { return nil }
      if let isVol = try? URL(fileURLWithPath: normalizedPath)
        .resourceValues(forKeys: [.isVolumeKey]).isVolume,
         isVol
      {
        return nil
      }
    }

    var rootStat = stat()
    let lstatRC: Int32 = normalizedPath.withCString { cPath in
      lstat(cPath, &rootStat)
    }
    if lstatRC != 0 {
      let err = errno
      throw NSError(
        domain: NSPOSIXErrorDomain, code: Int(err),
        userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(err))])
    }
    let fileType = rootStat.st_mode & S_IFMT
    if fileType == S_IFLNK {
      throw CoveError.unsupported("リンク先の再帰走査は行いません。")
    }
    guard fileType == S_IFDIR else {
      throw CoveError.unsupported("フォルダを指定してください。")
    }

    guard let dup = strdup(normalizedPath) else {
      throw CoveError.io("パスメモリの確保に失敗しました。")
    }
    defer { free(dup) }

    var argv: [UnsafeMutablePointer<CChar>?] = [dup, nil]
    guard let fts = argv.withUnsafeMutableBufferPointer({ buf in
      fts_open(buf.baseAddress, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil)
    }) else {
      let err = errno
      throw NSError(
        domain: NSPOSIXErrorDomain, code: Int(err),
        userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(err))])
    }
    defer { fts_close(fts) }

    var totalBytes: Int64 = 0
    var fileCount = 0
    var inaccessibleCount = 0
    var iterations = 0

    while true {
      iterations += 1
      if iterations & 0xFF == 0 {
        try Task.checkCancellation()
      }
      errno = 0
      guard let ent = fts_read(fts) else {
        let err = errno
        if err != 0 {
          throw NSError(
            domain: NSPOSIXErrorDomain, code: Int(err),
            userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(err))])
        }
        break
      }

      let info = Int32(ent.pointee.fts_info)
      switch info {
      case FTS_F:
        if let st = ent.pointee.fts_statp,
           (st.pointee.st_mode & S_IFMT) == S_IFREG
        {
          let size = max(Int64(0), Int64(st.pointee.st_size))
          let (sum, overflow) = totalBytes.addingReportingOverflow(size)
          totalBytes = overflow ? Int64.max : sum
          fileCount += 1
        }
      case FTS_DNR, FTS_ERR, FTS_NS:
        if ent.pointee.fts_level == 0 {
          let err = ent.pointee.fts_errno != 0 ? ent.pointee.fts_errno : EACCES
          throw NSError(
            domain: NSPOSIXErrorDomain, code: Int(err),
            userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(err))])
        }
        inaccessibleCount += 1
      default:
        // Ignore FTS_D, FTS_DP, FTS_SL, FTS_SLNONE, FTS_DOT, FTS_DEFAULT.
        break
      }
    }

    try Task.checkCancellation()
    return FolderSizeResult(
      bytes: totalBytes,
      fileCount: fileCount,
      inaccessibleCount: inaccessibleCount)
  }

  private static func normalizedPath(for url: URL) -> String {
    url.standardizedFileURL.path
  }

  private func acquireSlot() async throws {
    try Task.checkCancellation()
    if activeWalks < maxConcurrent {
      activeWalks += 1
      return
    }
    let waiterID = UUID()
    try await withTaskCancellationHandler {
      try await self.waitForSlot(id: waiterID)
    } onCancel: {
      Task { await self.cancelSlotWaiter(id: waiterID) }
    }
  }

  private func waitForSlot(id: UUID) async throws {
    if Task.isCancelled { throw CancellationError() }
    if activeWalks < maxConcurrent {
      activeWalks += 1
      return
    }
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
      slotWaiters.append((id: id, continuation: continuation))
    }
  }

  private func cancelSlotWaiter(id: UUID) {
    if let index = slotWaiters.firstIndex(where: { $0.id == id }) {
      let waiter = slotWaiters.remove(at: index)
      waiter.continuation.resume(throwing: CancellationError())
    }
  }

  private func releaseSlot() {
    if !slotWaiters.isEmpty {
      let next = slotWaiters.removeFirst()
      next.continuation.resume()
    } else if activeWalks > 0 {
      activeWalks -= 1
    }
  }

  private func releaseSubscriber(_ subscriberID: UUID, for key: String, id: UUID) {
    guard var entry = inFlight[key], entry.id == id else { return }
    entry.subscribers.remove(subscriberID)
    if entry.subscribers.isEmpty {
      inFlight.removeValue(forKey: key)
      entry.task.cancel()
    } else {
      inFlight[key] = entry
    }
  }

  private func finishInFlight(
    _ subscriberID: UUID,
    for key: String,
    id: UUID,
    modified: Date?,
    result: FolderSizeResult?
  ) {
    guard var entry = inFlight[key], entry.id == id else { return }
    let validEpoch = entry.epoch == invalidationEpoch
    entry.subscribers.remove(subscriberID)
    if entry.subscribers.isEmpty {
      inFlight.removeValue(forKey: key)
    } else {
      inFlight[key] = entry
    }
    if validEpoch, let result {
      storeInCache(key: key, modified: modified, result: result)
    }
  }

  private func storeInCache(key: String, modified: Date?, result: FolderSizeResult) {
    accessCounter &+= 1
    cache[key] = CacheEntry(modified: modified, result: result, accessOrder: accessCounter)
    if cache.count > maxCacheEntries {
      let overflow = cache.count - maxCacheEntries
      let oldest = cache.sorted { $0.value.accessOrder < $1.value.accessOrder }.prefix(overflow)
      for (evictKey, _) in oldest {
        cache.removeValue(forKey: evictKey)
      }
    }
  }
}
