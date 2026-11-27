import AppKit
import CoveCore
import ImageIO
import UniformTypeIdentifiers

struct ThumbnailKey: Hashable {
  let path: String
  let modified: Date?
  let bytes: Int64
  let pixels: Int
  let isDirectory: Bool
  let isSymbolicLink: Bool
  init(_ entry: FileEntry, pixels: Int) {
    path = entry.url.path
    modified = entry.modified
    bytes = entry.size
    self.pixels = pixels
    isDirectory = entry.isDirectory
    isSymbolicLink = entry.isSymbolicLink
  }
}

struct ThumbnailRequest {
  fileprivate let key: ThumbnailKey
  fileprivate let id: UUID
}

@MainActor final class ThumbnailPipeline {
  static let shared = ThumbnailPipeline()
  private struct Cached {
    let image: NSImage?
    let cost: Int
    var accessed: UInt64
  }
  private final class Job {
    let entry: FileEntry
    let pixels: Int
    var callbacks: [UUID: (NSImage?) -> Void] = [:]
    var rendering: Task<Void, Never>?
    init(_ entry: FileEntry, pixels: Int) { self.entry = entry; self.pixels = pixels }
  }
  private struct Rendered: @unchecked Sendable { let image: CGImage? }
  private let store: ThumbnailCache
  private var cache: [ThumbnailKey: Cached] = [:]
  private var jobs: [ThumbnailKey: Job] = [:]
  private var queue: [ThumbnailKey] = []
  private var workers = 0
  private var cost = 0
  private var tick: UInt64 = 0

  private init() {
    let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Cove/Thumbnails-v1", isDirectory: true)
    store = ThumbnailCache(directory: root)
  }

  static func supports(_ entry: FileEntry) -> Bool {
    guard !entry.isDirectory, !entry.isSymbolicLink else { return false }
    return FileKindFilter.rawExtensions.contains(entry.fileExtension)
      || UTType(filenameExtension: entry.fileExtension)?.conforms(to: .image) == true
  }

  @discardableResult
  func request(_ entry: FileEntry, pixels: Int, urgent: Bool = false,
               completion: @escaping (NSImage?) -> Void) -> ThumbnailRequest? {
    guard Self.supports(entry) else { completion(nil); return nil }
    let key = ThumbnailKey(entry, pixels: pixels)
    tick += 1
    if var hit = cache[key] {
      hit.accessed = tick
      cache[key] = hit
      completion(hit.image)
      return nil
    }
    let id = UUID()
    if let job = jobs[key] { job.callbacks[id] = completion }
    else {
      let job = Job(entry, pixels: pixels)
      job.callbacks[id] = completion
      jobs[key] = job
      queue.append(key)
    }
    if urgent, jobs[key]?.rendering == nil {
      queue.removeAll { $0 == key }
      queue.insert(key, at: 0)
    }
    pump()
    return ThumbnailRequest(key: key, id: id)
  }

  func cancel(_ request: ThumbnailRequest?) {
    guard let request, let job = jobs[request.key] else { return }
    job.callbacks.removeValue(forKey: request.id)
    if job.callbacks.isEmpty, job.rendering == nil {
      jobs.removeValue(forKey: request.key)
      queue.removeAll { $0 == request.key }
    }
  }

  func waitForReads(matching contains: (URL) -> Bool) async {
    let queuedToCancel = queue.filter { key in
      guard let job = jobs[key], job.rendering == nil else { return false }
      return contains(job.entry.url)
    }
    for key in queuedToCancel {
      queue.removeAll { $0 == key }
      let callbacks = jobs.removeValue(forKey: key)?.callbacks.values.map { $0 } ?? []
      for callback in callbacks { callback(nil) }
    }
    while let task = jobs.values.first(where: { contains($0.entry.url) && $0.rendering != nil })?.rendering {
      await task.value
    }
  }

  private func pump() {
    while workers < 2, !queue.isEmpty {
      let key = queue.removeFirst()
      guard let job = jobs[key], !job.callbacks.isEmpty else { continue }
      workers += 1
      let store = store
      let url = job.entry.url
      let pixels = job.pixels
      job.rendering = Task { [self] in
        let rendered = await Task.detached(priority: .utility) {
          guard let data = try? await store.thumbnailPNG(at: url, maxPixelSize: pixels) else {
            return Rendered(image: nil)
          }
          return autoreleasepool {
            let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, options) else {
              return Rendered(image: nil)
            }
            return Rendered(image: image)
          }
        }.value
        let image = rendered.image.map { NSImage(cgImage: $0, size: .zero) }
        let imageCost = rendered.image.map { $0.bytesPerRow * $0.height } ?? 0
        tick += 1
        if let old = cache.removeValue(forKey: key) { cost -= old.cost }
        cache[key] = Cached(image: image, cost: imageCost, accessed: tick)
        cost += imageCost
        while cost > 64 * 1024 * 1024 || cache.count > 256 {
          guard let oldest = cache.min(by: { $0.value.accessed < $1.value.accessed }) else { break }
          cost -= oldest.value.cost
          cache.removeValue(forKey: oldest.key)
        }
        let callbacks = jobs.removeValue(forKey: key)?.callbacks.values.map { $0 } ?? []
        workers -= 1
        for callback in callbacks { callback(image) }
        pump()
      }
    }
  }
}

@MainActor final class ThumbnailImageView: NSImageView {
  private var entry: FileEntry?
  private var key: ThumbnailKey?
  private var request: ThumbnailRequest?
  private var finished = false
  private var showingPhotoThumbnail = false
  private var requestsEnabled = true
  private var pixels = 96

  func configure(_ entry: FileEntry, pixels: Int = 96, automaticallyLoad: Bool = true) {
    let next = ThumbnailKey(entry, pixels: pixels)
    if key != next {
      suspend()
      self.entry = entry
      self.pixels = pixels
      key = next
      finished = false
      showingPhotoThumbnail = false
      image = MaterialIconTheme.shared.icon(for: entry, appearance: effectiveAppearance)
      toolTip = entry.name
    }
    requestsEnabled = automaticallyLoad
    startIfVisible()
  }

  func resume() { requestsEnabled = true; startIfVisible() }
  func suspend() {
    requestsEnabled = false
    ThumbnailPipeline.shared.cancel(request)
    request = nil
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    if !showingPhotoThumbnail, let entry {
      image = MaterialIconTheme.shared.icon(for: entry, appearance: effectiveAppearance)
    }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil {
      ThumbnailPipeline.shared.cancel(request)
      request = nil
    } else {
      if !showingPhotoThumbnail, let entry {
        image = MaterialIconTheme.shared.icon(for: entry, appearance: effectiveAppearance)
      }
      startIfVisible()
    }
  }

  private func startIfVisible() {
    guard requestsEnabled, window != nil, !finished, request == nil, let entry else { return }
    let expected = key
    request = ThumbnailPipeline.shared.request(entry, pixels: pixels) { [weak self] image in
      guard let self, self.key == expected else { return }
      self.finished = true
      self.request = nil
      if let image {
        self.showingPhotoThumbnail = true
        self.image = image
      }
    }
  }
}
