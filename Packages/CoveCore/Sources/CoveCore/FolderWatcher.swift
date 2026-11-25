import CoreServices
import Foundation

/// The FSEvents context retains its callback independently of the watcher lifetime.
/// Event delivery invalidates a directory snapshot, rather than replaying a change log.
public final class FolderWatcher: @unchecked Sendable {
  private final class CallbackBox {
    let callback: @Sendable () -> Void
    init(_ callback: @escaping @Sendable () -> Void) { self.callback = callback }
  }
  private var stream: FSEventStreamRef?
  public init(url: URL, onChange: @escaping @Sendable () -> Void) throws {
    let box = CallbackBox(onChange)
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
      { _, info, _, _, _, _ in
        guard let info else { return }
        Unmanaged<CallbackBox>.fromOpaque(info).takeUnretainedValue().callback()
      }, &context, [url.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.25,
      flags)
    guard let stream else { throw CoveError.io("ファイル監視を作成できません。") }
    FSEventStreamSetDispatchQueue(stream, DispatchQueue.main)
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
