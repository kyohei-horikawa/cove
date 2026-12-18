import Foundation

/// Read-only view of a paired iPhone. Media comes from AFC (`com.apple.afc`).
/// "このiPhone内" is each app Documents folder exposed by House Arrest.
/// Apps without UIFileSharingEnabled are omitted. Nothing is written to the device.
public struct IPhoneDevice: Sendable, Equatable, Codable, Hashable {
  public var udid: String
  public var name: String
  public var network: Bool
  public init(udid: String, name: String, network: Bool) {
    self.udid = udid
    self.name = name
    self.network = network
  }
}

public struct IPhoneApp: Sendable, Equatable, Codable, Hashable {
  public var bundleID: String
  public var displayName: String
  public init(bundleID: String, displayName: String) {
    self.bundleID = bundleID
    self.displayName = displayName
  }
}

public struct IPhoneNode: Sendable, Equatable, Codable, Hashable {
  public var name: String
  public var isDirectory: Bool
  public var isSymbolicLink: Bool
  public var size: Int64
  public var modified: Date?
  public init(
    name: String, isDirectory: Bool, isSymbolicLink: Bool = false, size: Int64 = 0,
    modified: Date? = nil
  ) {
    self.name = name
    self.isDirectory = isDirectory
    self.isSymbolicLink = isSymbolicLink
    self.size = size
    self.modified = modified
  }
}

public enum IPhoneScope: Sendable, Equatable, Hashable {
  case media
  case appDocuments(bundleID: String)
}

public struct IPhoneVolume: Sendable, Equatable {
  public var title: String
  public var url: URL
  public var udid: String
  public var network: Bool
}

public protocol IPhoneClient: Sendable {
  /// Empty when no device is paired or the tools are missing. Does not throw.
  func listDevices() -> [IPhoneDevice]
  func listMediaRoot(_ device: IPhoneDevice) throws -> [IPhoneNode]
  func listSharingApps(_ device: IPhoneDevice) throws -> [IPhoneApp]
  func list(_ device: IPhoneDevice, scope: IPhoneScope, directory: String) throws -> [IPhoneNode]
  func download(_ device: IPhoneDevice, scope: IPhoneScope, path: String, to localFile: URL) throws
}

public struct IPhonePathItem: Sendable, Equatable {
  public var url: URL
  public var title: String
}

/// Local projection of connected iPhones under a cache directory Cove can browse.
public final class IPhoneBrowser: @unchecked Sendable {
  public static let onMyIPhoneName = "このiPhone内"
  public static let readOnlyMessage = "iPhone上の項目は変更できません。Macへコピーしてください。"
  public static let moveMessage = "iPhone上の項目は移動できません。コピーしてください。"
  public static let shared = IPhoneBrowser()

  private let client: any IPhoneClient
  let storageRoot: URL
  private let lock = NSLock()
  private var catalogCache: [String: IPhoneCatalog] = [:]

  public init(client: (any IPhoneClient)? = nil, storageRoot: URL? = nil) {
    self.client = client ?? ProcessIPhoneClient()
    self.storageRoot = (storageRoot ?? Self.defaultStorageRoot()).standardizedFileURL
  }

  public static func defaultStorageRoot() -> URL {
    let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
      ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
    return base.appendingPathComponent("Cove/iPhone-v1", isDirectory: true)
  }

  public func isManaged(_ url: URL) -> Bool {
    resolved(url) != nil
  }

  public func isDeviceRoot(_ url: URL) -> Bool {
    if case .deviceRoot = resolved(url)?.kind { return true }
    return false
  }

  public func displayTitle(for url: URL) -> String? {
    guard let place = resolved(url) else { return nil }
    if case .deviceRoot = place.kind { return place.catalog.name }
    let name = url.lastPathComponent
    return name.isEmpty ? nil : name
  }

  public func pathItems(for url: URL) -> [IPhonePathItem]? {
    guard let place = resolved(url) else { return nil }
    let root = deviceRootURL(place.udid)
    let catalog = place.catalog
    var items = [IPhonePathItem(url: root, title: catalog.name)]
    let relative = relativeComponents(url, udid: place.udid)
    var cursor = root
    for component in relative {
      cursor = cursor.appendingPathComponent(component, isDirectory: true)
      items.append(IPhonePathItem(url: cursor, title: component))
    }
    return items
  }

  /// Sidebar rows. Missing tools or a sleeping phone produce an empty list.
  public func connectedVolumes() -> [IPhoneVolume] {
    let devices = client.listDevices().filter { Self.isSafeUDID($0.udid) }
    var volumes: [IPhoneVolume] = []
    for device in devices {
      let catalog = refreshCatalog(device)
      let root = deviceRootURL(device.udid)
      volumes.append(IPhoneVolume(
        title: catalog.name, url: root, udid: device.udid, network: catalog.network))
    }
    return volumes.sorted {
      $0.title.localizedStandardCompare($1.title) == .orderedAscending
    }
  }

  /// Nil when `folder` is an ordinary local directory.
  public func entries(at folder: URL, includingHidden: Bool) throws -> [FileEntry]? {
    guard let place = resolved(folder) else { return nil }
    let nodes = try nodes(for: place, includingHidden: includingHidden)
    let folderURL = URL(fileURLWithPath: folder.standardizedFileURL.path, isDirectory: true)
    try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
    var listed: [FileEntry] = []
    listed.reserveCapacity(nodes.count)
    for node in nodes {
      if !includingHidden && node.name.hasPrefix(".") { continue }
      guard Self.isSafeName(node.name) else { continue }
      let child = folderURL.appendingPathComponent(node.name, isDirectory: node.isDirectory)
      if node.isDirectory {
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
      }
      listed.append(FileEntry(
        listedAt: child,
        isDirectory: node.isDirectory,
        isSymbolicLink: node.isSymbolicLink,
        size: node.size,
        modified: node.modified,
        created: nil))
    }
    listed.sort { a, b in
      if a.isDirectory != b.isDirectory { return a.isDirectory }
      let nameOrder = a.name.localizedStandardCompare(b.name)
      if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
      return a.url.path.localizedStandardCompare(b.url.path) == .orderedAscending
    }
    return listed
  }

  /// Downloads a file or directory tree into the local projection. Read-only on the phone.
  public func materialize(_ url: URL) throws {
    guard resolved(url) != nil else { return }
    try materializeNode(url)
  }

  public func denyWrite(_ url: URL) throws {
    if isManaged(url) { throw CoveError.unsupported(Self.readOnlyMessage) }
  }

  private func materializeNode(_ url: URL) throws {
    guard let place = resolved(url) else { return }
    switch place.kind {
    case .deviceRoot, .onMyIPhone:
      let children = try entries(at: url, includingHidden: true) ?? []
      for child in children {
        try materializeNode(child.url)
      }
    case .media, .app:
      let node = try remoteNode(place)
      if node.isSymbolicLink {
        throw CoveError.unsupported("iPhone上のリンクはコピーしません。")
      }
      let local = URL(fileURLWithPath: url.standardizedFileURL.path, isDirectory: node.isDirectory)
      if node.isDirectory {
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
        let children = try client.list(place.device, scope: place.scope, directory: place.remotePath)
          .filter { Self.isSafeName($0.name) && !$0.isSymbolicLink }
        let names = Set(children.map(\.name))
        if let existing = try? FileManager.default.contentsOfDirectory(
          at: local, includingPropertiesForKeys: nil)
        {
          for item in existing where !names.contains(item.lastPathComponent)
            && !item.lastPathComponent.hasPrefix(".cove-iphone-")
          {
            try? FileManager.default.removeItem(at: item)
          }
        }
        for child in children {
          try materializeNode(local.appendingPathComponent(child.name, isDirectory: child.isDirectory))
        }
      } else {
        try downloadFile(place, node: node, to: local)
      }
    }
  }

  private func downloadFile(_ place: Place, node: IPhoneNode, to local: URL) throws {
    try FileManager.default.createDirectory(
      at: local.deletingLastPathComponent(), withIntermediateDirectories: true)
    if let values = try? local.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
       values.isRegularFile == true, Int64(values.fileSize ?? -1) == node.size
    {
      return
    }
    if FileManager.default.fileExists(atPath: local.path) {
      try FileManager.default.removeItem(at: local)
    }
    let temporary = local.deletingLastPathComponent().appendingPathComponent(
      ".cove-iphone-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: temporary) }
    try client.download(place.device, scope: place.scope, path: place.remotePath, to: temporary)
    let size = (try? temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? -1
    guard size == node.size else {
      throw CoveError.verificationFailed
    }
    try FileManager.default.moveItem(at: temporary, to: local)
    if let modified = node.modified {
      try? FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: local.path)
    }
  }

  private func remoteNode(_ place: Place) throws -> IPhoneNode {
    let parentRemote: String
    let name = URL(fileURLWithPath: place.remotePath).lastPathComponent
    if place.remotePath == "/" || place.remotePath == "/Documents" {
      return IPhoneNode(name: name, isDirectory: true)
    }
    parentRemote = URL(fileURLWithPath: place.remotePath).deletingLastPathComponent().path
    let parent = parentRemote.isEmpty ? "/" : parentRemote
    let children = try client.list(place.device, scope: place.scope, directory: parent)
    guard let node = children.first(where: { $0.name == name }) else {
      throw CoveError.io("iPhone上に項目がありません: \(name)")
    }
    return node
  }

  private func nodes(for place: Place, includingHidden: Bool) throws -> [IPhoneNode] {
    switch place.kind {
    case .deviceRoot:
      var nodes = [IPhoneNode(name: Self.onMyIPhoneName, isDirectory: true)]
      nodes.append(contentsOf: place.catalog.media)
      return nodes
    case .onMyIPhone:
      return place.catalog.apps.map {
        IPhoneNode(name: $0.folder, isDirectory: true)
      }
    case .media, .app:
      return try client.list(place.device, scope: place.scope, directory: place.remotePath)
        .filter { includingHidden || !$0.name.hasPrefix(".") }
    }
  }

  private func refreshCatalog(_ device: IPhoneDevice) -> IPhoneCatalog {
    lock.lock()
    let cached = loadCatalog(device.udid)
    lock.unlock()
    if let cached, cached.network == device.network,
       Date().timeIntervalSince(cached.refreshedAt) < 60
    {
      var named = cached
      named.name = device.name.isEmpty ? cached.name : device.name
      if named.name != cached.name { store(named) }
      return named
    }
    var catalog = cached ?? IPhoneCatalog(
      udid: device.udid, name: device.name, network: device.network,
      media: [], apps: [], refreshedAt: .distantPast)
    catalog.name = device.name.isEmpty ? (cached?.name ?? device.udid) : device.name
    catalog.network = device.network
    if let media = try? client.listMediaRoot(device) {
      catalog.media = media.filter { Self.isSafeName($0.name) }
    }
    if let apps = try? client.listSharingApps(device) {
      catalog.apps = Self.appFolders(apps)
    }
    catalog.refreshedAt = Date()
    store(catalog)
    let root = deviceRootURL(device.udid)
    try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return catalog
  }

  private func store(_ catalog: IPhoneCatalog) {
    lock.lock()
    defer { lock.unlock() }
    catalogCache[catalog.udid] = catalog
    let directory = storageRoot.appendingPathComponent(catalog.udid, isDirectory: true)
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent("catalog.json")
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    if let data = try? encoder.encode(catalog) {
      try? data.write(to: url, options: .atomic)
    }
  }

  private func loadCatalog(_ udid: String) -> IPhoneCatalog? {
    if let cached = catalogCache[udid] { return cached }
    let url = storageRoot.appendingPathComponent(udid).appendingPathComponent("catalog.json")
    guard let data = try? Data(contentsOf: url) else { return nil }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    guard let catalog = try? decoder.decode(IPhoneCatalog.self, from: data) else { return nil }
    catalogCache[udid] = catalog
    return catalog
  }

  private func deviceRootURL(_ udid: String) -> URL {
    storageRoot.appendingPathComponent(udid, isDirectory: true)
      .appendingPathComponent("root", isDirectory: true)
  }

  private func resolved(_ url: URL) -> Place? {
    guard url.isFileURL else { return nil }
    let path = url.standardizedFileURL.path
    let root = storageRoot.path
    guard path == root || path.hasPrefix(root + "/") else { return nil }
    let parts = path.dropFirst(root.count).split(separator: "/").map(String.init)
    guard parts.count >= 2, parts[1] == "root", Self.isSafeUDID(parts[0]) else { return nil }
    let udid = parts[0]
    lock.lock()
    let catalog = loadCatalog(udid)
    lock.unlock()
    guard let catalog else { return nil }
    let inside = Array(parts.dropFirst(2))
    let device = IPhoneDevice(udid: udid, name: catalog.name, network: catalog.network)
    if inside.isEmpty {
      return Place(
        device: device, catalog: catalog, kind: .deviceRoot, scope: .media, remotePath: "/")
    }
    if inside[0] == Self.onMyIPhoneName {
      if inside.count == 1 {
        return Place(
          device: device, catalog: catalog, kind: .onMyIPhone, scope: .media, remotePath: "/")
      }
      guard let app = catalog.apps.first(where: { $0.folder == inside[1] }) else { return nil }
      let relative = inside.dropFirst(2).joined(separator: "/")
      return Place(
        device: device, catalog: catalog, kind: .app,
        scope: .appDocuments(bundleID: app.bundleID),
        remotePath: Self.documentsRemotePath(relative))
    }
    guard catalog.media.contains(where: { $0.name == inside[0] }) else { return nil }
    return Place(
      device: device, catalog: catalog, kind: .media, scope: .media,
      remotePath: "/" + inside.joined(separator: "/"))
  }

  private func relativeComponents(_ url: URL, udid: String) -> [String] {
    let path = url.standardizedFileURL.path
    let root = deviceRootURL(udid).path
    guard path.hasPrefix(root + "/") else { return [] }
    return path.dropFirst(root.count + 1).split(separator: "/").map(String.init)
  }

  static func documentsRemotePath(_ relative: String) -> String {
    let trimmed = relative.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    if trimmed.isEmpty { return "/Documents" }
    return "/Documents/" + trimmed
  }

  static func appFolders(_ apps: [IPhoneApp]) -> [StoredApp] {
    var used = Set<String>()
    return apps.map { app in
      var base = sanitize(app.displayName.isEmpty ? app.bundleID : app.displayName)
      if base.isEmpty { base = "App" }
      var folder = base
      if used.contains(folder) {
        folder = sanitize(base + " (" + app.bundleID + ")")
        if folder.isEmpty || used.contains(folder) { folder = sanitize(app.bundleID) }
      }
      var suffix = 2
      while folder.isEmpty || used.contains(folder) {
        folder = sanitize(base + " \(suffix)")
        suffix += 1
      }
      used.insert(folder)
      return StoredApp(folder: folder, bundleID: app.bundleID, displayName: app.displayName)
    }
  }

  static func sanitize(_ name: String) -> String {
    let cleaned = name.unicodeScalars.filter { scalar in
      scalar.value >= 32 && scalar != "/" && scalar != ":" && scalar != "\\"
    }
    let text = String(String.UnicodeScalarView(cleaned))
      .trimmingCharacters(in: .whitespacesAndNewlines)
    if text == "." || text == ".." || text == Self.onMyIPhoneName { return "" }
    return String(text.prefix(80))
  }

  static func isSafeName(_ name: String) -> Bool {
    !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
  }

  static func isSafeUDID(_ udid: String) -> Bool {
    let allowed = Set("0123456789abcdefABCDEF-")
    return (8...80).contains(udid.count) && udid.allSatisfy { allowed.contains($0) }
  }
}

private struct Place {
  enum Kind { case deviceRoot, onMyIPhone, media, app }
  var device: IPhoneDevice
  var catalog: IPhoneCatalog
  var kind: Kind
  var scope: IPhoneScope
  var remotePath: String
  var udid: String { device.udid }
}

struct IPhoneCatalog: Codable, Equatable {
  var udid: String
  var name: String
  var network: Bool
  var media: [IPhoneNode]
  var apps: [StoredApp]
  var refreshedAt: Date
}

struct StoredApp: Codable, Equatable {
  var folder: String
  var bundleID: String
  var displayName: String
}

// MARK: - afcclient / idevice* process client

struct IPhoneCommand: Sendable, Equatable {
  var tool: String
  var arguments: [String]
  var environment: [String: String] = [:]
  var timeout: TimeInterval
}

struct IPhoneCommandOutput: Sendable, Equatable {
  var status: Int32
  var stdout: String
  var stderr: String
}

struct IPhoneCommandRunner: Sendable {
  var execute: @Sendable (IPhoneCommand) throws -> IPhoneCommandOutput
  static let process = IPhoneCommandRunner(execute: IPhoneProcess.run)
}

enum IPhoneClientError: Error, Equatable {
  case toolMissing(String)
}

struct ProcessIPhoneClient: IPhoneClient {
  var runner: IPhoneCommandRunner
  init(runner: IPhoneCommandRunner = .process) { self.runner = runner }

  func listDevices() -> [IPhoneDevice] {
    let usb = (try? output(tool: "idevice_id", arguments: ["-l"], timeout: 8)) ?? ""
    let network = (try? output(tool: "idevice_id", arguments: ["-l", "-n"], timeout: 8)) ?? ""
    var devices: [String: IPhoneDevice] = [:]
    for udid in Self.udids(in: usb) {
      devices[udid] = IPhoneDevice(udid: udid, name: udid, network: false)
    }
    for udid in Self.udids(in: network) where devices[udid] == nil {
      devices[udid] = IPhoneDevice(udid: udid, name: udid, network: true)
    }
    return devices.values.map { device in
      var named = device
      var args = ["-u", device.udid, "-k", "DeviceName"]
      if device.network { args.insert("-n", at: 0) }
      if let name = try? output(tool: "ideviceinfo", arguments: args, timeout: 15)
        .trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty
      {
        named.name = name
      }
      return named
    }.sorted { $0.udid < $1.udid }
  }

  func listMediaRoot(_ device: IPhoneDevice) throws -> [IPhoneNode] {
    try list(device, scope: .media, directory: "/")
  }

  func listSharingApps(_ device: IPhoneDevice) throws -> [IPhoneApp] {
    var args = ["-u", device.udid]
    if device.network { args.append("-n") }
    args += [
      "list", "--user", "--xml",
      "-a", "CFBundleIdentifier",
      "-a", "CFBundleDisplayName",
      "-a", "CFBundleName",
      "-a", "UIFileSharingEnabled",
    ]
    let text = try output(tool: "ideviceinstaller", arguments: args, timeout: 90)
    return Self.sharingApps(in: text)
  }

  func list(_ device: IPhoneDevice, scope: IPhoneScope, directory: String) throws -> [IPhoneNode] {
    let text = try afc(device, scope: scope, command: ["ls", "-l", directory], timeout: 45)
    return Self.parseList(text)
  }

  func download(_ device: IPhoneDevice, scope: IPhoneScope, path: String, to localFile: URL) throws {
    _ = try afc(device, scope: scope, command: ["get", path, localFile.path], timeout: 60 * 20)
    if !FileManager.default.fileExists(atPath: localFile.path) {
      throw CoveError.io("iPhoneからファイルを取得できませんでした。")
    }
  }

  private func afc(
    _ device: IPhoneDevice, scope: IPhoneScope, command: [String], timeout: TimeInterval
  ) throws -> String {
    var args = ["-u", device.udid]
    if device.network { args.append("-n") }
    if case .appDocuments(let bundleID) = scope {
      args += ["--documents", bundleID]
    }
    args += command
    // GNU getopt permutes argv, so command flags such as ls -l must stay after the tool options.
    return try output(
      tool: "afcclient", arguments: args,
      environment: ["POSIXLY_CORRECT": "1"], timeout: timeout)
  }

  private func output(
    tool: String, arguments: [String], environment: [String: String] = [:], timeout: TimeInterval
  ) throws -> String {
    let result: IPhoneCommandOutput
    do {
      result = try runner.execute(IPhoneCommand(
        tool: tool, arguments: arguments, environment: environment, timeout: timeout))
    } catch IPhoneClientError.toolMissing(let name) {
      throw CoveError.io("\(name) が見つかりません。libimobiledevice を入れてください。")
    }
    let stdout = result.stdout
    let stderr = result.stderr
    let failed = result.status != 0
      || stderr.contains("Error")
      || stdout.hasPrefix("Error:")
      || stdout.contains("\nError:")
    if failed {
      let line = (stderr + "\n" + stdout)
        .split(separator: "\n")
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .first { $0.contains("Error") || $0.contains("ERROR") || $0.contains("error") }
        ?? "\(tool) が失敗しました。"
      throw CoveError.io(line)
    }
    return stdout
  }

  static func udids(in text: String) -> [String] {
    text.split(whereSeparator: \.isNewline).compactMap { line in
      let token = line.split(separator: " ").first.map(String.init) ?? ""
      return IPhoneBrowser.isSafeUDID(token) ? token : nil
    }
  }

  static func sharingApps(in xml: String) -> [IPhoneApp] {
    guard let data = xml.data(using: .utf8),
          let plist = try? PropertyListSerialization.propertyList(from: data, format: nil)
    else { return [] }
    let dicts: [NSDictionary]
    if let array = plist as? [Any] {
      dicts = array.compactMap { $0 as? NSDictionary }
    } else if let dictionary = plist as? NSDictionary {
      dicts = dictionary.allValues.compactMap { $0 as? NSDictionary }
    } else {
      return []
    }
    var apps: [IPhoneApp] = []
    for item in dicts {
      guard Self.sharingEnabled(item["UIFileSharingEnabled"]) else { continue }
      guard let bundle = item["CFBundleIdentifier"] as? String, !bundle.isEmpty else { continue }
      let display = (item["CFBundleDisplayName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        ?? (item["CFBundleName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        ?? bundle
      apps.append(IPhoneApp(bundleID: bundle, displayName: display))
    }
    return apps.sorted { $0.bundleID < $1.bundleID }
  }

  static func sharingEnabled(_ value: Any?) -> Bool {
    if let value = value as? Bool { return value }
    if let value = value as? NSNumber { return value.boolValue }
    if let value = value as? String {
      return ["true", "yes", "1"].contains(value.lowercased())
    }
    return false
  }

  static func parseList(_ text: String) -> [IPhoneNode] {
    let pattern = #"^([a-z-])[rwx-]{9}\s+(\d+)\s+\S+\s+\S+\s+(\d+)\s+(\d{1,2} [A-Za-z]{3} \d{4} \d{2}:\d{2}:\d{2}) (.+)$"#
    let expression = try? NSRegularExpression(pattern: pattern)
    var nodes: [IPhoneNode] = []
    for rawLine in text.split(whereSeparator: \.isNewline) {
      let line = stripANSI(String(rawLine)).trimmingCharacters(in: .whitespaces)
      guard !line.isEmpty, let expression else { continue }
      let range = NSRange(line.startIndex..., in: line)
      guard let match = expression.firstMatch(in: line, range: range), match.numberOfRanges == 6,
            let modeRange = Range(match.range(at: 1), in: line),
            let sizeRange = Range(match.range(at: 3), in: line),
            let dateRange = Range(match.range(at: 4), in: line),
            let nameRange = Range(match.range(at: 5), in: line)
      else { continue }
      let name = String(line[nameRange]).trimmingCharacters(in: .whitespaces)
      guard IPhoneBrowser.isSafeName(name), name != ".", name != ".." else { continue }
      let mode = line[modeRange]
      let size = Int64(line[sizeRange]) ?? 0
      nodes.append(IPhoneNode(
        name: name,
        isDirectory: mode == "d",
        isSymbolicLink: mode == "l",
        size: mode == "d" || mode == "l" ? 0 : size,
        modified: parseAFCDate(String(line[dateRange]))))
    }
    return nodes
  }

  static func stripANSI(_ text: String) -> String {
    // A raw string would keep the backslash, so the escape is a real ESC character.
    guard let expression = try? NSRegularExpression(pattern: "\u{1B}\\[[0-9;]*m") else { return text }
    let range = NSRange(text.startIndex..., in: text)
    return expression.stringByReplacingMatches(in: text, range: range, withTemplate: "")
  }

  static func parseAFCDate(_ text: String) -> Date? {
    let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    let parts = text.split(separator: " ")
    guard parts.count == 4, let day = Int(parts[0]), let year = Int(parts[2]),
          let month = months.firstIndex(of: String(parts[1])).map({ $0 + 1 })
    else { return nil }
    let clock = parts[3].split(separator: ":")
    guard clock.count == 3, let hour = Int(clock[0]), let minute = Int(clock[1]), let second = Int(clock[2])
    else { return nil }
    var components = DateComponents()
    components.calendar = Calendar(identifier: .gregorian)
    components.timeZone = TimeZone.current
    components.year = year
    components.month = month
    components.day = day
    components.hour = hour
    components.minute = minute
    components.second = second
    return components.date
  }
}

enum IPhoneProcess {
  static func run(_ command: IPhoneCommand) throws -> IPhoneCommandOutput {
    guard let executable = toolURL(command.tool) else {
      throw IPhoneClientError.toolMissing(command.tool)
    }
    let process = Process()
    process.executableURL = executable
    process.arguments = command.arguments
    var environment = ProcessInfo.processInfo.environment
    for (key, value) in command.environment { environment[key] = value }
    process.environment = environment
    let stdout = Pipe()
    let stderr = Pipe()
    process.standardOutput = stdout
    process.standardError = stderr
    process.standardInput = FileHandle.nullDevice
    try process.run()
    let collected = DispatchGroup()
    let storage = OutputStorage()
    collected.enter()
    DispatchQueue.global(qos: .utility).async {
      storage.setStdout(stdout.fileHandleForReading.readDataToEndOfFile())
      collected.leave()
    }
    collected.enter()
    DispatchQueue.global(qos: .utility).async {
      storage.setStderr(stderr.fileHandleForReading.readDataToEndOfFile())
      collected.leave()
    }
    let timeout = max(1, command.timeout)
    if collected.wait(timeout: .now() + timeout) == .timedOut {
      process.terminate()
      _ = collected.wait(timeout: .now() + 2)
      throw CoveError.io("\(command.tool) が時間内に終わりませんでした。")
    }
    process.waitUntilExit()
    let output = storage.snapshot()
    return IPhoneCommandOutput(
      status: process.terminationStatus,
      stdout: String(data: output.stdout, encoding: .utf8) ?? "",
      stderr: String(data: output.stderr, encoding: .utf8) ?? "")
  }

  static func toolURL(_ name: String, path: String? = nil) -> URL? {
    let searchPath = path ?? ProcessInfo.processInfo.environment["PATH"]
    for directory in searchDirectories(path: searchPath) {
      let candidate = URL(fileURLWithPath: directory).appendingPathComponent(name)
      if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
    }
    return nil
  }

  /// Directories searched for `idevice_id` and the other libimobiledevice tools.
  /// A missing PATH keeps the old Homebrew-first fallback. A set PATH is used as-is,
  /// then Homebrew's standard prefixes are appended. Dock and Finder launch Cove with
  /// `PATH=/usr/bin:/bin:/usr/sbin:/sbin` (this Mac prepends `/usr/local/bin` only),
  /// which does not include `/opt/homebrew/bin`.
  static func searchDirectories(path: String?) -> [String] {
    let fallback = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
    var directories = path?
      .split(separator: ":")
      .map(String.init)
      .filter { !$0.isEmpty } ?? fallback
    if directories.isEmpty { directories = fallback }
    for extra in ["/opt/homebrew/bin", "/usr/local/bin"] where !directories.contains(extra) {
      directories.append(extra)
    }
    return directories
  }
}

private final class OutputStorage: @unchecked Sendable {
  private let lock = NSLock()
  private var stdout = Data()
  private var stderr = Data()
  func setStdout(_ data: Data) { lock.lock(); stdout = data; lock.unlock() }
  func setStderr(_ data: Data) { lock.lock(); stderr = data; lock.unlock() }
  func snapshot() -> (stdout: Data, stderr: Data) {
    lock.lock(); defer { lock.unlock() }
    return (stdout, stderr)
  }
}
