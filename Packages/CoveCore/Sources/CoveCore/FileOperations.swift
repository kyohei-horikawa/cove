import CryptoKit
import Darwin
import Foundation

public enum FileIntegrity {
  public static func sha256(at url: URL) throws -> String {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    guard attributes[.type] as? FileAttributeType == .typeRegular else {
      throw CoveError.unsupported("SHA-256の対象は通常ファイルのみです。")
    }
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var hash = SHA256()
    while try autoreleasepool(invoking: {
      try Task.checkCancellation()
      guard let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty else { return false }
      hash.update(data: chunk)
      return true
    }) {}
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
  }
  private struct Item: Codable {
    let path: String
    let kind: String
    let digest: String
  }
  public static func manifest(at root: URL) throws -> String {
    var items: [Item] = []
    var pending: [(URL, String)] = [(root, "")]
    while let (url, relative) = pending.popLast() {
      try Task.checkCancellation()
      let entry = try FileEntry(url: url)
      if entry.isSymbolicLink {
        items.append(
          Item(
            path: relative, kind: "link",
            digest: try FileManager.default.destinationOfSymbolicLink(atPath: url.path)))
      } else if entry.isDirectory {
        items.append(Item(path: relative, kind: "directory", digest: ""))
        for child in try FileManager.default.contentsOfDirectory(
          at: url, includingPropertiesForKeys: nil)
        {
          pending.append((child, relative + "/" + child.lastPathComponent))
        }
      } else {
        items.append(Item(path: relative, kind: "file", digest: try sha256(at: url)))
      }
    }
    items.sort { $0.path < $1.path }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return SHA256.hash(data: try encoder.encode(items)).map { String(format: "%02x", $0) }.joined()
  }
}

public actor FileOperations: FileOperating {
  private let fm = FileManager.default
  private let journalURL: URL
  private enum Undo: Sendable {
    case folder(URL, String)
    case rename(URL, URL, String)
    case trash(URL, URL, String)
  }
  private var undoStack: [Undo] = []
  public init(journalURL: URL) { self.journalURL = journalURL }
  public static func validateName(_ name: String) throws {
    guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      ![".", ".."].contains(name),
      name.rangeOfCharacter(from: CharacterSet(charactersIn: "/:\0\n\r")) == nil
    else { throw CoveError.invalidName }
  }
  private func exists(_ url: URL) -> Bool { (try? fm.attributesOfItem(atPath: url.path)) != nil }
  private func ensureFree(_ url: URL) throws {
    if exists(url) { throw CoveError.collision(url.path) }
  }
  private func identity(_ url: URL) throws -> String {
    let a = try fm.attributesOfItem(atPath: url.path)
    return "\(a[.systemNumber] ?? "?"):\(a[.systemFileNumber] ?? "?")"
  }
  private func same(_ url: URL, _ id: String) throws {
    guard try identity(url) == id else { throw CoveError.changed(url.path) }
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
    if !exists(journalURL) {
      guard
        fm.createFile(
          atPath: journalURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
      else { throw CoveError.io("操作ログを作成できません。") }
    }
    let handle = try FileHandle(forWritingTo: journalURL)
    defer { try? handle.close() }
    try handle.seekToEnd()
    try handle.write(contentsOf: data)
    try handle.synchronize()
  }
  /// Atomic non-overwriting publication, including dangling symlinks at destination.
  private func exclusiveRename(_ source: URL, _ destination: URL) throws {
    let code = source.withUnsafeFileSystemRepresentation { from in
      destination.withUnsafeFileSystemRepresentation { to in
        renamex_np(from!, to!, UInt32(RENAME_EXCL))
      }
    }
    if code != 0 {
      if errno == EEXIST { throw CoveError.collision(destination.path) }
      throw NSError(
        domain: NSPOSIXErrorDomain, code: Int(errno),
        userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(errno))])
    }
  }
  public func createFolder(at url: URL) throws {
    try Self.validateName(url.lastPathComponent)
    try ensureFree(url)
    try log("begin:create-folder", url)
    try fm.createDirectory(at: url, withIntermediateDirectories: false)
    undoStack.append(.folder(url, try identity(url)))
    try log("done:create-folder", url)
  }
  public func rename(_ source: URL, to name: String) throws -> URL {
    try Self.validateName(name)
    let target = source.deletingLastPathComponent().appendingPathComponent(name)
    guard source.standardizedFileURL != target.standardizedFileURL else { return source }
    try ensureFree(target)
    let id = try identity(source)
    try log("begin:rename", source, target)
    try exclusiveRename(source, target)
    undoStack.append(.rename(target, source, id))
    try log("done:rename", source, target)
    return target
  }
  public func copy(_ source: URL, to destination: URL) throws {
    try Task.checkCancellation()
    try Self.validateName(destination.lastPathComponent)
    try ensureFree(destination)
    let sourcePath = source.resolvingSymlinksInPath().standardizedFileURL.path
    let parent = destination.deletingLastPathComponent().resolvingSymlinksInPath()
      .standardizedFileURL.path
    guard parent != sourcePath && !parent.hasPrefix(sourcePath + "/") else {
      throw CoveError.unsupported("フォルダを自身の内側へコピーできません。")
    }
    try log("begin:copy", source, destination)
    let container = destination.deletingLastPathComponent().appendingPathComponent(
      ".cove-stage-" + UUID().uuidString)
    try fm.createDirectory(
      at: container, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let staging = container.appendingPathComponent("payload")
    // Only this operation's successfully created private staging tree is removed.
    defer { try? fm.removeItem(at: container) }
    let before = try FileIntegrity.manifest(at: source)
    try fm.copyItem(at: source, to: staging)
    let copied = try FileIntegrity.manifest(at: staging)
    guard before == copied, try FileIntegrity.manifest(at: source) == before else {
      throw CoveError.verificationFailed
    }
    try Task.checkCancellation()
    try exclusiveRename(staging, destination)
    try log("done:verified-copy", source, destination)
  }
  public func moveFile(_ source: URL, to destination: URL) throws {
    let e = try FileEntry(url: source)
    guard !e.isDirectory && !e.isSymbolicLink else {
      throw CoveError.unsupported("初期版の検証付き移動は通常ファイルのみ対応します。フォルダはコピーをご利用ください。")
    }
    let id = try identity(source)
    let before = try FileIntegrity.sha256(at: source)
    try copy(source, to: destination)
    try same(source, id)
    guard try FileIntegrity.sha256(at: source) == before,
      try FileIntegrity.sha256(at: destination) == before
    else { throw CoveError.verificationFailed }
    try trash(source)  // Reversible source removal only after verification.
    try log("done:verified-move", source, destination)
  }
  public func trash(_ url: URL) throws {
    let id = try identity(url)
    try log("begin:trash", url)
    var result: NSURL?
    try fm.trashItem(at: url, resultingItemURL: &result)
    if let trashed = result as URL? { undoStack.append(.trash(trashed, url, id)) }
    try log("done:trash", url, result as URL?)
  }
  public func undo() throws -> String {
    guard let last = undoStack.last else { throw CoveError.noUndo }
    switch last {
    case .folder(let url, let id):
      try same(url, id)
      guard try fm.contentsOfDirectory(atPath: url.path).isEmpty else {
        throw CoveError.changed(url.path)
      }
      try log("begin:undo-create", url)
      // Trash rather than permanently delete; never recursively remove user data.
      try fm.trashItem(at: url, resultingItemURL: nil)
      try log("done:undo-create", url)
    case .rename(let current, let original, let id), .trash(let current, let original, let id):
      try same(current, id)
      try ensureFree(original)
      try log("begin:undo-restore", current, original)
      // Restore atomically without overwriting. Cross-volume restore is conservatively refused.
      try exclusiveRename(current, original)
      try log("done:undo-restore", current, original)
    }
    undoStack.removeLast()
    return "操作を取り消しました"
  }
}
