import Foundation
import Testing
@testable import CoveCore

@Test func guiPathStillFindsHomebrewLibimobiledevice() {
  let dock = IPhoneProcess.searchDirectories(path: "/usr/bin:/bin:/usr/sbin:/sbin")
  #expect(dock == ["/usr/bin", "/bin", "/usr/sbin", "/sbin", "/opt/homebrew/bin", "/usr/local/bin"])
  let thisMac = IPhoneProcess.searchDirectories(path: "/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin")
  #expect(thisMac.first == "/usr/local/bin")
  #expect(thisMac.contains("/opt/homebrew/bin"))
  #expect(IPhoneProcess.searchDirectories(path: nil) == [
    "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin",
  ])
  #expect(IPhoneProcess.searchDirectories(path: "/opt/homebrew/bin:/usr/bin").filter { $0 == "/opt/homebrew/bin" }.count == 1)

  let brew = "/opt/homebrew/bin/idevice_id"
  let local = "/usr/local/bin/idevice_id"
  if FileManager.default.isExecutableFile(atPath: brew),
     !FileManager.default.isExecutableFile(atPath: local),
     !FileManager.default.isExecutableFile(atPath: "/usr/bin/idevice_id")
  {
    #expect(IPhoneProcess.toolURL("idevice_id", path: "/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin")?.path == brew)
  }
}

@Test func ideviceIDPrefersUSBAndKeepsNetworkWhenUSBQueryFails() throws {
  let both = ScriptedCommands { command in
    if command.tool == "idevice_id" {
      if command.arguments == ["-l"] {
        return IPhoneCommandOutput(status: 0, stdout: "00008140-001048123093C01C\n", stderr: "")
      }
      return IPhoneCommandOutput(
        status: 0,
        stdout: "00008140-001048123093C01C (Network)\n00008120-001A18C0267B401C (Network)\n",
        stderr: "")
    }
    if command.tool == "ideviceinfo" {
      let name = command.arguments.contains("-n") ? "NetPhone" : "UsbPhone"
      return IPhoneCommandOutput(status: 0, stdout: name + "\n", stderr: "")
    }
    return IPhoneCommandOutput(status: 0, stdout: "", stderr: "")
  }
  let merged = ProcessIPhoneClient(runner: IPhoneCommandRunner { try both.execute($0) }).listDevices()
  let byUDID = Dictionary(uniqueKeysWithValues: merged.map { ($0.udid, $0) })
  #expect(byUDID["00008140-001048123093C01C"]?.network == false)
  #expect(byUDID["00008140-001048123093C01C"]?.name == "UsbPhone")
  #expect(byUDID["00008120-001A18C0267B401C"]?.network == true)
  #expect(byUDID["00008120-001A18C0267B401C"]?.name == "NetPhone")

  let usbDown = ScriptedCommands { command in
    if command.tool == "idevice_id", command.arguments == ["-l"] {
      throw IPhoneClientError.toolMissing("idevice_id")
    }
    if command.tool == "idevice_id" {
      return IPhoneCommandOutput(
        status: 0, stdout: "00008140-001048123093C01C (Network)\n", stderr: "")
    }
    if command.tool == "ideviceinfo" {
      #expect(command.arguments.first == "-n")
      return IPhoneCommandOutput(status: 0, stdout: "Kyohei16\n", stderr: "")
    }
    return IPhoneCommandOutput(status: 0, stdout: "", stderr: "")
  }
  let networkOnly = ProcessIPhoneClient(runner: IPhoneCommandRunner { try usbDown.execute($0) }).listDevices()
  #expect(networkOnly.count == 1)
  #expect(networkOnly.first?.network == true)
  #expect(networkOnly.first?.name == "Kyohei16")

  let empty = ScriptedCommands { _ in IPhoneCommandOutput(status: 0, stdout: "", stderr: "") }
  #expect(ProcessIPhoneClient(runner: IPhoneCommandRunner { try empty.execute($0) }).listDevices().isEmpty)
}

@Test func afcListParserAndSharingAppsKeepFileSharingDocuments() throws {
  let listing = """
  drwxr-xr-x    3 mobile mobile        192 01 Apr 2026 18:21:43 Downloads
  drwxr-xr-x  2 mobile mobile  2048  5 Dec 2024 12:03:04 DCIM
  -rw-r--r--  1 mobile mobile  1234 15 Jan 2025 09:08:07 my clip.mp4
  \u{1B}[0;31m-rw-r--r--  1 mobile mobile  99  1 Feb 2025 00:00:01 colored.jpg\u{1B}[0m
  lrwxr-xr-x  1 mobile mobile  10  2 Mar 2025 03:04:05 link
  not a listing
  """
  let nodes = ProcessIPhoneClient.parseList(listing)
  #expect(nodes.map(\.name) == ["Downloads", "DCIM", "my clip.mp4", "colored.jpg", "link"])
  #expect(nodes[0].isDirectory)
  #expect(nodes[0].size == 0)
  #expect(nodes[0].modified != nil)
  #expect(nodes[1].isDirectory)
  #expect(nodes[2].isDirectory == false)
  #expect(nodes[2].size == 1234)
  #expect(nodes[3].size == 99)
  #expect(nodes[4].isSymbolicLink)
  #expect(nodes[4].size == 0)

  let xml = """
  <?xml version="1.0" encoding="UTF-8"?>
  <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
  <plist version="1.0">
  <array>
    <dict>
      <key>CFBundleIdentifier</key><string>com.knowmerce.fromm.fan</string>
      <key>CFBundleDisplayName</key><string>fromm</string>
      <key>UIFileSharingEnabled</key><true/>
    </dict>
    <dict>
      <key>CFBundleIdentifier</key><string>com.example.noshare</string>
      <key>CFBundleDisplayName</key><string>NoShare</string>
    </dict>
    <dict>
      <key>CFBundleIdentifier</key><string>com.example.named</string>
      <key>CFBundleName</key><string>Named</string>
      <key>UIFileSharingEnabled</key><string>yes</string>
    </dict>
  </array>
  </plist>
  """
  let apps = ProcessIPhoneClient.sharingApps(in: xml)
  #expect(apps.map(\.bundleID) == ["com.example.named", "com.knowmerce.fromm.fan"])
  #expect(apps.map(\.displayName) == ["Named", "fromm"])
  #expect(IPhoneBrowser.documentsRemotePath("") == "/Documents")
  #expect(IPhoneBrowser.documentsRemotePath("FrommFolder") == "/Documents/FrommFolder")
}

@Test func afcCommandsUseNetworkFlagAndDocumentsPath() throws {
  let recorded = ScriptedCommands { command in
    if command.arguments.contains("get"), let path = command.arguments.last {
      FileManager.default.createFile(atPath: path, contents: Data("x".utf8))
    }
    if command.arguments.contains("where") {
      return IPhoneCommandOutput(status: 0, stdout: "Error: Permission denied\n", stderr: "")
    }
    return IPhoneCommandOutput(status: 0, stdout: "", stderr: "")
  }
  let client = ProcessIPhoneClient(runner: IPhoneCommandRunner { try recorded.execute($0) })
  let phone = IPhoneDevice(udid: "00008140-001048123093C01C", name: "Kyohei16", network: true)
  let usb = IPhoneDevice(udid: "00008120-001A18C0267B401C", name: "Usb", network: false)
  _ = try client.list(
    phone, scope: .appDocuments(bundleID: "com.knowmerce.fromm.fan"), directory: "/Documents")
  _ = try client.list(usb, scope: .media, directory: "/")
  let destination = FileManager.default.temporaryDirectory
    .appendingPathComponent("cove-iphone-get-\(UUID().uuidString)")
  _ = try client.download(
    phone, scope: .appDocuments(bundleID: "com.knowmerce.fromm.fan"),
    path: "/Documents/clip.mp4", to: destination)
  #expect(throws: CoveError.self) {
    try client.list(phone, scope: .media, directory: "where")
  }

  #expect(recorded.commands[0].arguments == [
    "-u", phone.udid, "-n", "--documents", "com.knowmerce.fromm.fan", "ls", "-l", "/Documents",
  ])
  #expect(recorded.commands[0].environment["POSIXLY_CORRECT"] == "1")
  #expect(recorded.commands[1].arguments == ["-u", usb.udid, "ls", "-l", "/"])
  #expect(recorded.commands[1].arguments.contains("-n") == false)
  #expect(recorded.commands[2].arguments == [
    "-u", phone.udid, "-n", "--documents", "com.knowmerce.fromm.fan", "get",
    "/Documents/clip.mp4", destination.path,
  ])
  try? FileManager.default.removeItem(at: destination)
}

@Test func iPhoneBrowserListsFrommDocumentsAndCopiesWithoutWritingBack() async throws {
  let phone = IPhoneDevice(udid: "00008140-001048123093C01C", name: "Kyohei16", network: true)
  let other = IPhoneDevice(udid: "00008120-001A18C0267B401C", name: "Aaa Phone", network: false)
  let clip = Data("clip-bytes".utf8)
  let song = Data("song-bytes".utf8)
  let note = Data("note".utf8)
  let client = FakePhone()
  client.devices = [phone, other]
  client.media[phone.udid] = [
    IPhoneNode(name: "DCIM", isDirectory: true),
    IPhoneNode(name: "Downloads", isDirectory: true),
    IPhoneNode(name: ".hidden", isDirectory: true),
  ]
  client.media[other.udid] = [IPhoneNode(name: "DCIM", isDirectory: true)]
  client.apps[phone.udid] = [IPhoneApp(bundleID: "com.knowmerce.fromm.fan", displayName: "fromm")]
  client.lists[client.key(phone, .media, "/DCIM")] = [
    IPhoneNode(name: "APPLE", isDirectory: true),
    IPhoneNode(name: "note.txt", isDirectory: false, size: Int64(note.count)),
  ]
  client.lists[client.key(phone, .appDocuments(bundleID: "com.knowmerce.fromm.fan"), "/Documents")] = [
    IPhoneNode(name: "clip.mp4", isDirectory: false, size: Int64(clip.count)),
    IPhoneNode(name: "FrommFolder", isDirectory: true),
    IPhoneNode(name: ".secret", isDirectory: false, size: 4),
  ]
  client.lists[client.key(phone, .appDocuments(bundleID: "com.knowmerce.fromm.fan"), "/Documents/FrommFolder")] = [
    IPhoneNode(name: "song.m4a", isDirectory: false, size: Int64(song.count)),
  ]
  client.files[client.key(phone, .media, "/DCIM/note.txt")] = note
  client.files[client.key(phone, .appDocuments(bundleID: "com.knowmerce.fromm.fan"), "/Documents/clip.mp4")] = clip
  client.files[client.key(phone, .appDocuments(bundleID: "com.knowmerce.fromm.fan"), "/Documents/FrommFolder/song.m4a")] = song

  let root = FileManager.default.temporaryDirectory.appendingPathComponent("cove-iphone-\(UUID().uuidString)", isDirectory: true)
  let storage = root.appendingPathComponent("cache", isDirectory: true)
  let local = root.appendingPathComponent("local", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: root) }
  try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
  try Data("hello".utf8).write(to: local.appendingPathComponent("hello.txt"))

  let browser = IPhoneBrowser(client: client, storageRoot: storage)
  let none = IPhoneBrowser(client: FakePhone(), storageRoot: storage.appendingPathComponent("empty"))
  #expect(none.connectedVolumes().isEmpty)
  #expect(try none.entries(at: local, includingHidden: false) == nil)

  let volumes = browser.connectedVolumes()
  #expect(volumes.map(\.title) == ["Aaa Phone", "Kyohei16"])
  #expect(volumes.first { $0.udid == phone.udid }?.network == true)
  let deviceRoot = try #require(volumes.first { $0.udid == phone.udid }?.url)
  #expect(browser.isDeviceRoot(deviceRoot))
  #expect(browser.displayTitle(for: deviceRoot) == "Kyohei16")
  #expect(browser.pathItems(for: deviceRoot)?.map(\.title) == ["Kyohei16"])

  let service = DirectoryService(iPhone: browser)
  let top = try await service.entries(at: deviceRoot)
  #expect(Set(top.map(\.name)) == ["このiPhone内", "DCIM", "Downloads"])
  let topHidden = try await service.entries(at: deviceRoot, includingHidden: true)
  #expect(topHidden.contains { $0.name == ".hidden" })

  let onPhone = try #require(top.first { $0.name == "このiPhone内" }?.url)
  let apps = try await service.entries(at: onPhone)
  #expect(apps.map(\.name) == ["fromm"])
  let fromm = apps[0].url
  let frommEntries = try await service.entries(at: fromm)
  #expect(frommEntries.map(\.name) == ["FrommFolder", "clip.mp4"])
  #expect(try await service.entries(at: fromm, includingHidden: true).contains { $0.name == ".secret" })
  let folder = try #require(frommEntries.first { $0.name == "FrommFolder" })
  let songs = try await service.entries(at: folder.url)
  #expect(songs.map(\.name) == ["song.m4a"])
  #expect(songs[0].size == Int64(song.count))
  let dcim = try #require(top.first { $0.name == "DCIM" }?.url)
  let dcimEntries = try await service.entries(at: dcim)
  #expect(dcimEntries.map(\.name) == ["APPLE", "note.txt"])
  #expect(FileManager.default.fileExists(atPath: dcim.appendingPathComponent("note.txt").path) == false)

  try browser.materialize(dcim.appendingPathComponent("note.txt"))
  #expect(client.downloadCount == 1)
  try browser.materialize(dcim.appendingPathComponent("note.txt"))
  #expect(client.downloadCount == 1)
  #expect(try Data(contentsOf: dcim.appendingPathComponent("note.txt")) == note)

  let ops = FileOperations(journalURL: root.appendingPathComponent("audit/ops.jsonl"), iPhone: browser)
  let copied = local.appendingPathComponent("FrommFolder")
  try await ops.copy(folder.url, to: copied)
  #expect(try Data(contentsOf: copied.appendingPathComponent("song.m4a")) == song)
  let copiedClip = local.appendingPathComponent("clip.mp4")
  try await ops.copy(fromm.appendingPathComponent("clip.mp4"), to: copiedClip)
  #expect(try Data(contentsOf: copiedClip) == clip)

  let clipURL = fromm.appendingPathComponent("clip.mp4")
  await #expect(throws: CoveError.self) { try await ops.trash(clipURL) }
  await #expect(throws: CoveError.self) { try await ops.rename(clipURL, to: "renamed.mp4") }
  await #expect(throws: CoveError.self) { try await ops.duplicate(clipURL) }
  await #expect(throws: CoveError.self) { try await ops.createFolder(at: fromm.appendingPathComponent("New")) }
  await #expect(throws: CoveError.self) { try await ops.moveFile(clipURL, to: local.appendingPathComponent("moved.mp4")) }
  await #expect(throws: CoveError.self) { try await ops.copy(local.appendingPathComponent("hello.txt"), to: fromm.appendingPathComponent("hello.txt")) }
  await #expect(throws: CoveError.self) { try await service.statistics(at: fromm) }

  let localEntries = try await service.entries(at: local)
  #expect(localEntries.contains { $0.name == "hello.txt" && $0.size == 5 })
  let localStats = try await service.statistics(at: local)
  #expect(localStats.files >= 1)
}

@Test func liveNetworkPhoneDocumentsWhenRequested() throws {
  guard ProcessInfo.processInfo.environment["COVE_IPHONE_LIVE"] == "1" else { return }
  let storage = FileManager.default.temporaryDirectory
    .appendingPathComponent("cove-iphone-live-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: storage) }
  let browser = IPhoneBrowser(client: ProcessIPhoneClient(), storageRoot: storage)
  let volumes = browser.connectedVolumes()
  let phone = try #require(volumes.first { $0.udid == "00008140-001048123093C01C" })
  #expect(phone.network)
  let top = try #require(try browser.entries(at: phone.url, includingHidden: false))
  #expect(top.contains { $0.name == "DCIM" && $0.isDirectory })
  let onPhone = try #require(top.first { $0.name == "このiPhone内" }?.url)
  let apps = try #require(try browser.entries(at: onPhone, includingHidden: false))
  let fromm = try #require(apps.first { $0.name == "fromm" }?.url)
  let documents = try #require(try browser.entries(at: fromm, includingHidden: false))
  #expect(documents.contains { $0.name == "FrommFolder" && $0.isDirectory })
  #expect(documents.contains { $0.fileExtension == "mp4" && !$0.isDirectory })
  let folder = try #require(documents.first { $0.name == "FrommFolder" }?.url)
  let songs = try #require(try browser.entries(at: folder, includingHidden: false))
  #expect(songs.contains { $0.fileExtension == "m4a" })
}

private final class ScriptedCommands: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: [IPhoneCommand] = []
  private let respond: @Sendable (IPhoneCommand) throws -> IPhoneCommandOutput

  init(_ respond: @escaping @Sendable (IPhoneCommand) throws -> IPhoneCommandOutput) {
    self.respond = respond
  }

  var commands: [IPhoneCommand] {
    lock.lock()
    defer { lock.unlock() }
    return stored
  }

  func execute(_ command: IPhoneCommand) throws -> IPhoneCommandOutput {
    lock.lock()
    stored.append(command)
    lock.unlock()
    return try respond(command)
  }
}

private final class FakePhone: IPhoneClient, @unchecked Sendable {
  var devices: [IPhoneDevice] = []
  var media: [String: [IPhoneNode]] = [:]
  var apps: [String: [IPhoneApp]] = [:]
  var lists: [String: [IPhoneNode]] = [:]
  var files: [String: Data] = [:]
  private let lock = NSLock()
  private var downloads = 0

  var downloadCount: Int {
    lock.lock()
    defer { lock.unlock() }
    return downloads
  }

  func listDevices() -> [IPhoneDevice] { devices }
  func listMediaRoot(_ device: IPhoneDevice) throws -> [IPhoneNode] { media[device.udid] ?? [] }
  func listSharingApps(_ device: IPhoneDevice) throws -> [IPhoneApp] { apps[device.udid] ?? [] }
  func list(_ device: IPhoneDevice, scope: IPhoneScope, directory: String) throws -> [IPhoneNode] {
    lists[key(device, scope, directory)] ?? []
  }
  func download(_ device: IPhoneDevice, scope: IPhoneScope, path: String, to localFile: URL) throws {
    lock.lock()
    downloads += 1
    lock.unlock()
    let data = files[key(device, scope, path)] ?? Data()
    try data.write(to: localFile)
  }

  func key(_ device: IPhoneDevice, _ scope: IPhoneScope, _ path: String) -> String {
    let scopeKey: String
    switch scope {
    case .media: scopeKey = "media"
    case .appDocuments(let bundleID): scopeKey = "app:" + bundleID
    }
    return device.udid + "|" + scopeKey + "|" + path
  }
}
