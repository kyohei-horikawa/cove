import CoreServices
import Foundation

/// FSEvents watches recursively; a shallow file list only needs its own directory and children.
struct DirectoryEventScope: Sendable {
  let path: String
  init(path: String) { self.path = (path as NSString).standardizingPath }
  func affectsListing(eventPath: String, flags: FSEventStreamEventFlags) -> Bool {
    let lost = kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped
      | kFSEventStreamEventFlagEventIdsWrapped | kFSEventStreamEventFlagRootChanged
    if flags & FSEventStreamEventFlags(lost) != 0 { return true }
    if flags & FSEventStreamEventFlags(kFSEventStreamEventFlagHistoryDone) != 0 { return false }
    let event = (eventPath as NSString).standardizingPath
    if event == path || (event as NSString).deletingLastPathComponent == path { return true }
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
    init(path: String, callback: @escaping @Sendable () -> Void) {
      scope = DirectoryEventScope(path: path)
      self.callback = callback
    }
  }
  private static let eventQueue = DispatchQueue(label: "dev.kyohei.cove.folder-events", qos: .utility)
  private var stream: FSEventStreamRef?
  public init(url: URL, onChange: @escaping @Sendable () -> Void) throws {
    let path = url.resolvingSymlinksInPath().standardizedFileURL.path
    let box = CallbackBox(path: path, callback: onChange)
    var context = FSEventStreamContext(
      version: 0, info: Unmanaged.passUnretained(box).toOpaque(),
      retain: { pointer in
        guard let pointer else { return nil }
        return UnsafeRawPointer(Unmanaged<CallbackBox>.fromOpaque(pointer).retain().toOpaque())
      },
      release: { pointer in
        if let pointer { Unmanaged<CallbackBox>.fromOpaque(pointer).release() }
      }, copyDescription: nil)
    let flags = FSEventStreamCreateFlags(
      kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot
        | kFSEventStreamCreateFlagUseCFTypes)
    stream = FSEventStreamCreate(
      nil,
      { _, info, count, eventPaths, eventFlags, _ in
        guard let info else { return }
        let box = Unmanaged<CallbackBox>.fromOpaque(info).takeUnretainedValue()
        let paths = unsafeBitCast(eventPaths, to: NSArray.self)
        for index in 0..<min(count, paths.count) {
          if let path = paths[index] as? String,
             box.scope.affectsListing(eventPath: path, flags: eventFlags[index]) {
            box.callback()
            break
          }
        }
      }, &context, [path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.25,
      flags)
    guard let stream else { throw CoveError.io("ファイル監視を作成できません。") }
    FSEventStreamSetDispatchQueue(stream, Self.eventQueue)
    guard FSEventStreamStart(stream) else {
      FSEventStreamInvalidate(stream)
      FSEventStreamRelease(stream)
      self.stream = nil
      throw CoveError.io("ファイル監視を開始できません。")
    }
  }
  deinit {
    if let stream {
      FSEventStreamStop(stream)
      FSEventStreamInvalidate(stream)
      FSEventStreamRelease(stream)
    }
  }
}
