import CoreServices
import Darwin
import Foundation

/// FSEvents watches recursively; a shallow file list only needs its own directory and children.
struct DirectoryEventScope: Sendable {
  let path: String
  init(path: String) { self.path = Self.normalize(path) }
  static func normalize(_ raw: String) -> String {
    var p = raw
    while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
    for prefix in ["/private/tmp", "/private/var", "/private/etc"] {
      if p == prefix || p.hasPrefix(prefix + "/") {
        p.removeFirst("/private".count)
        break
      }
    }
    return p.isEmpty ? "/" : p
  }
  private static func parentPath(of normalized: String) -> String {
    guard normalized != "/", let slash = normalized.lastIndex(of: "/") else { return "/" }
    return slash == normalized.startIndex ? "/" : String(normalized[..<slash])
  }
  func affectsExpandedListing(
    eventPath: String, flags: FSEventStreamEventFlags, expandedRelativePaths: Set<String>
  ) -> Bool {
    guard !expandedRelativePaths.isEmpty,
          flags & FSEventStreamEventFlags(kFSEventStreamEventFlagHistoryDone) == 0 else { return false }
    let prefix = path == "/" ? "/" : path + "/"
    let event = Self.normalize(eventPath)
    guard event.hasPrefix(prefix) else { return false }
    let relative = String(event.dropFirst(prefix.count))
    if expandedRelativePaths.contains(relative) { return true }
    if let separator = relative.lastIndex(of: "/"),
       expandedRelativePaths.contains(String(relative[..<separator])) { return true }
    guard flags & FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs) != 0 else { return false }
    return expandedRelativePaths.contains { $0.hasPrefix(relative + "/") }
  }
  func affectsListing(eventPath: String, flags: FSEventStreamEventFlags) -> Bool {
    let lost = kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped
      | kFSEventStreamEventFlagEventIdsWrapped | kFSEventStreamEventFlagRootChanged
      | kFSEventStreamEventFlagUnmount
    if flags & FSEventStreamEventFlags(lost) != 0 { return true }
    if flags & FSEventStreamEventFlags(kFSEventStreamEventFlagHistoryDone) != 0 { return false }
    let event = Self.normalize(eventPath)
    if event == path || Self.parentPath(of: event) == path { return true }
    // A coalesced ancestor notification can hide changes to this directory.
    if flags & FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs) != 0 {
      return event == "/" || path.hasPrefix(event + "/")
    }
    return false
  }
}

/// The FSEvents context retains its callback independently of the watcher lifetime.
/// Event delivery invalidates a directory snapshot, rather than replaying a change log.
public final class FolderWatcher: @unchecked Sendable {
  private final class CallbackBox {
    let callback: @Sendable () -> Void
    let scope: DirectoryEventScope
    let expandedRelativePaths: @Sendable () -> Set<String>
    init(path: String, expandedRelativePaths: @escaping @Sendable () -> Set<String>,
         callback: @escaping @Sendable () -> Void) {
      scope = DirectoryEventScope(path: path)
      self.expandedRelativePaths = expandedRelativePaths
      self.callback = callback
    }
  }
  private struct StreamBox: @unchecked Sendable { let ref: FSEventStreamRef }
  private static let queueKey = DispatchSpecificKey<UInt8>()
  private static let eventQueue: DispatchQueue = {
    let q = DispatchQueue(label: "dev.kyohei.cove.folder-events", qos: .utility)
    q.setSpecific(key: queueKey, value: 1)
    return q
  }()
  private let stream: FSEventStreamRef
  private static func resolvedWatchPath(for url: URL) -> String {
    if let resolved = realpath(url.path, nil) {
      defer { free(resolved) }
      return String(cString: resolved)
    }
    return url.resolvingSymlinksInPath().standardizedFileURL.path
  }
  public init(
    url: URL, expandedRelativePaths: @escaping @Sendable () -> Set<String> = { [] },
    onChange: @escaping @Sendable () -> Void
  ) throws {
    let path = Self.resolvedWatchPath(for: url)
    let box = CallbackBox(path: path, expandedRelativePaths: expandedRelativePaths, callback: onChange)
    let flags = FSEventStreamCreateFlags(
      kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot
        | kFSEventStreamCreateFlagUseCFTypes)
    let created: FSEventStreamRef? = withExtendedLifetime(box) {
      var context = FSEventStreamContext(
        version: 0, info: Unmanaged.passUnretained(box).toOpaque(),
        retain: { pointer in
          guard let pointer else { return nil }
          return UnsafeRawPointer(Unmanaged<CallbackBox>.fromOpaque(pointer).retain().toOpaque())
        },
        release: { pointer in
          if let pointer { Unmanaged<CallbackBox>.fromOpaque(pointer).release() }
        }, copyDescription: nil)
      return FSEventStreamCreate(
        nil,
        { _, info, count, eventPaths, eventFlags, _ in
          guard let info else { return }
          let box = Unmanaged<CallbackBox>.fromOpaque(info).takeUnretainedValue()
          let paths = unsafeBitCast(eventPaths, to: NSArray.self)
          for index in 0..<min(count, paths.count) {
            guard let path = paths[index] as? String else { continue }
            let flags = eventFlags[index]
            if box.scope.affectsListing(eventPath: path, flags: flags)
              || box.scope.affectsExpandedListing(
                eventPath: path, flags: flags, expandedRelativePaths: box.expandedRelativePaths()) {
              box.callback()
              break
            }
          }
        }, &context, [path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.25,
        flags)
    }
    guard let created else { throw CoveError.io("ファイル監視を作成できません。") }
    FSEventStreamSetDispatchQueue(created, Self.eventQueue)
    guard FSEventStreamStart(created) else {
      FSEventStreamInvalidate(created)
      FSEventStreamRelease(created)
      throw CoveError.io("ファイル監視を開始できません。")
    }
    self.stream = created
  }
  deinit {
    let boxed = StreamBox(ref: stream)
    let stop: @Sendable () -> Void = {
      FSEventStreamStop(boxed.ref)
      FSEventStreamInvalidate(boxed.ref)
      FSEventStreamRelease(boxed.ref)
    }
    if DispatchQueue.getSpecific(key: Self.queueKey) != nil {
      DispatchQueue.global(qos: .utility).async(execute: stop)
    } else {
      stop()
    }
  }
}
