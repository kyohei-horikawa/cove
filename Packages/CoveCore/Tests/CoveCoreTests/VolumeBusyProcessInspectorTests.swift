import CoveCore
import Foundation
import Testing

@Test func rejectsRootNonMountAndSymlinkTargets() async throws {
  let rootResult = await VolumeBusyProcessInspector.inspect(volumeURL: URL(fileURLWithPath: "/"))
  #expect(rootResult.isEmpty)

  let nonFile = try #require(URL(string: "https://example.com/volume"))
  #expect(await VolumeBusyProcessInspector.inspect(volumeURL: nonFile).isEmpty)

  let tmp = FileManager.default.temporaryDirectory
    .appendingPathComponent("cove-busy-guard-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: tmp) }

  // Regular directory (not a mount root) must be rejected.
  #expect(await VolumeBusyProcessInspector.inspect(volumeURL: tmp).isEmpty)

  // Symlink must not be followed.
  let link = tmp.appendingPathComponent("root-link")
  try FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: "/"))
  #expect(await VolumeBusyProcessInspector.inspect(volumeURL: link).isEmpty)
}

@Test func resolvesAppsHelpersAncestorsAndStandaloneProcesses() {
  let runningApps: [RunningAppSnapshot] = [
    RunningAppSnapshot(
      pid: 100,
      localizedName: "プレビュー",
      isRegularApp: true,
      bundlePath: "/System/Applications/Preview.app"
    ),
    RunningAppSnapshot(
      pid: 200,
      localizedName: "ターミナル",
      isRegularApp: true,
      bundlePath: "/System/Applications/Utilities/Terminal.app"
    ),
    RunningAppSnapshot(
      pid: 300,
      localizedName: "Visual Studio Code",
      isRegularApp: true,
      bundlePath: "/Applications/Visual Studio Code.app"
    ),
    RunningAppSnapshot(
      pid: 301,
      localizedName: "Code Helper (Plugin)",
      isRegularApp: false,
      bundlePath: "/Applications/Visual Studio Code.app/Contents/Frameworks/Code Helper (Plugin).app"
    ),
    RunningAppSnapshot(
      pid: 400,
      localizedName: "BackgroundAgent",
      isRegularApp: false,
      bundlePath: "/Library/Application Support/Agent/BackgroundAgent.app"
    ),
  ]

  let parents: [Int32: Int32] = [
    201: 200, // login -> Terminal
    202: 201, // zsh -> login -> Terminal
    203: 201, // second zsh tab -> login -> Terminal
    401: 400, // helper -> BackgroundAgent (not regular)
    500: 1,   // standalone rsync -> launchd
  ]

  let matched: [VolumeBusyProcessInspector.MatchedProcess] = [
    // 1. Direct GUI app
    .init(pid: 100, parentPID: 1, processName: "Preview", executablePath: "/System/Applications/Preview.app/Contents/MacOS/Preview"),
    // 2. Two zsh tabs under Terminal (should deduplicate)
    .init(pid: 202, parentPID: 201, processName: "zsh", executablePath: "/bin/zsh"),
    .init(pid: 203, parentPID: 201, processName: "zsh", executablePath: "/bin/zsh"),
    // 3. Nested helper inside outer .app bundle
    .init(
      pid: 301,
      parentPID: 300,
      processName: "Code Helper (Plugin)",
      executablePath: "/Applications/Visual Studio Code.app/Contents/Frameworks/Code Helper (Plugin).app/Contents/MacOS/Code Helper (Plugin)"
    ),
    // 4. Child of non-regular background app -> should remain process-only (high confidence only)
    .init(pid: 401, parentPID: 400, processName: "sync-worker", executablePath: "/usr/local/bin/sync-worker"),
    // 5. Standalone process under launchd
    .init(pid: 500, parentPID: 1, processName: "rsync", executablePath: "/usr/bin/rsync"),
  ]

  let entries = VolumeBusyProcessInspector.resolveEntries(
    matched: matched,
    runningApps: runningApps,
    parentLookup: { parents[$0] },
    bundleNameLookup: { _ in nil }
  )

  #expect(entries == [
    VolumeBusyEntry(appName: "Visual Studio Code", processName: "Code Helper (Plugin)"),
    VolumeBusyEntry(appName: "ターミナル", processName: "zsh"),
    VolumeBusyEntry(appName: "プレビュー", processName: nil),
    VolumeBusyEntry(appName: nil, processName: "rsync"),
    VolumeBusyEntry(appName: nil, processName: "sync-worker"),
  ])
}

@Test func sanitizesPathsOutOfVolumeBusyEntry() {
  let entry = VolumeBusyEntry(appName: " /Applications/Foo.app ", processName: "/Volumes/Drive/secret-doc.txt")
  #expect(entry.appName == "Foo.app")
  #expect(entry.processName == "secret-doc.txt")
  #expect(!((entry.appName ?? "").contains("/")))
  #expect(!((entry.processName ?? "").contains("/")))
}

@Test func detectsProcessHoldingDisposableDiskImageAndClearsAfterRelease() async throws {
  let tmp = FileManager.default.temporaryDirectory
    .appendingPathComponent("cove-busy-dmg-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
  let dmgURL = tmp.appendingPathComponent("test.dmg")
  let mountURL = tmp.appendingPathComponent("mnt", isDirectory: true)
  try FileManager.default.createDirectory(at: mountURL, withIntermediateDirectories: true)

  func runTool(_ path: String, _ args: [String]) throws -> Int32 {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    p.standardOutput = Pipe()
    p.standardError = Pipe()
    try p.run()
    p.waitUntilExit()
    return p.terminationStatus
  }

  var holder: Process?
  defer {
    if let holder, holder.isRunning {
      holder.terminate()
      holder.waitUntilExit()
    }
    _ = try? runTool("/usr/bin/hdiutil", ["detach", mountURL.path])
    try? FileManager.default.removeItem(at: tmp)
  }

  #expect(try runTool("/usr/bin/hdiutil", [
    "create", "-size", "2m", "-fs", "HFS+", "-volname", "CoveBusyUnit", dmgURL.path,
  ]) == 0)
  #expect(try runTool("/usr/bin/hdiutil", [
    "attach", "-nobrowse", "-mountpoint", mountURL.path, dmgURL.path,
  ]) == 0)

  let secretFile = mountURL.appendingPathComponent("private-document-name.txt")
  try Data("hold".utf8).write(to: secretFile)

  let p = Process()
  p.executableURL = URL(fileURLWithPath: "/bin/sleep")
  p.arguments = ["30"]
  p.currentDirectoryURL = mountURL
  try p.run()
  holder = p

  // Allow child process to enter sleep with cwd on the mounted volume.
  try await Task.sleep(for: .milliseconds(150))

  let detected = await VolumeBusyProcessInspector.inspect(
    volumeURL: mountURL,
    timeout: .seconds(2),
    runningApps: []
  )
  #expect(detected.contains(where: { $0.processName == "sleep" }))
  // Must never expose mount paths or document filenames.
  for entry in detected {
    #expect(!(entry.appName ?? "").contains("private-document-name"))
    #expect(!(entry.processName ?? "").contains("private-document-name"))
    #expect(!(entry.appName ?? "").contains("/"))
    #expect(!(entry.processName ?? "").contains("/"))
  }

  // Release the holder process and verify the volume is now clear and detachable.
  p.terminate()
  p.waitUntilExit()
  holder = nil

  let afterRelease = await VolumeBusyProcessInspector.inspect(
    volumeURL: mountURL,
    timeout: .seconds(2),
    runningApps: []
  )
  #expect(!afterRelease.contains(where: { $0.processName == "sleep" }))
  #expect(try runTool("/usr/bin/hdiutil", ["detach", mountURL.path]) == 0)
}
