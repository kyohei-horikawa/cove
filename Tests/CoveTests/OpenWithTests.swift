import CoveCore
import Foundation
import Testing
@testable import Cove

@Test func openWithPreferencesNormalizePinAndManageExtensionDefaults() {
  var prefs = OpenWithPreferences(
    pinnedApps: ["/Applications/Visual Studio Code.app", "/Applications/Visual Studio Code.app", "/tmp/not-an-app.txt", "relative/Foo.app"],
    defaultAppsByExtension: [".ARW": "/Applications/Capture One.app", "bad/ext": "/Applications/Test.app"])
  #expect(prefs.pinnedApps == ["/Applications/Visual Studio Code.app"])
  #expect(prefs.defaultAppsByExtension == ["arw": "/Applications/Capture One.app"])
  #expect(prefs.defaultApp(forExtension: "ARW") == "/Applications/Capture One.app")
  #expect(prefs.defaultApp(forExtension: ".arw") == "/Applications/Capture One.app")

  let pinned1 = prefs.pin(appPath: "/Applications/DxO PhotoLab.app")
  let pinnedDup = prefs.pin(appPath: "/Applications/DxO PhotoLab.app")
  let pinnedInvalid = prefs.pin(appPath: "/Applications/PlainFile")
  #expect(pinned1)
  #expect(!pinnedDup)
  #expect(!pinnedInvalid)
  #expect(prefs.pinnedApps == ["/Applications/Visual Studio Code.app", "/Applications/DxO PhotoLab.app"])

  let unpinned1 = prefs.unpin(appPath: "/Applications/Visual Studio Code.app")
  let unpinnedAgain = prefs.unpin(appPath: "/Applications/Visual Studio Code.app")
  #expect(unpinned1)
  #expect(!unpinnedAgain)
  #expect(prefs.pinnedApps == ["/Applications/DxO PhotoLab.app"])

  let setPy = prefs.setDefaultApp("/Applications/Zed.app", forExtension: " .PY ")
  let setInvalid = prefs.setDefaultApp("/Applications/NotApp", forExtension: "py")
  #expect(setPy)
  #expect(prefs.defaultApp(forExtension: "py") == "/Applications/Zed.app")
  #expect(!setInvalid)
  let clearedPy = prefs.clearDefaultApp(forExtension: ".PY")
  #expect(clearedPy)
  #expect(prefs.defaultApp(forExtension: "py") == nil)
}

@Test func openWithPlansBatchesByExtensionAndFallsBackWhenAppMissing() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("cove-openwith-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }

  let raw1 = root.appendingPathComponent("DSC001.ARW")
  let raw2 = root.appendingPathComponent("DSC002.arw")
  let py = root.appendingPathComponent("script.py")
  let txt = root.appendingPathComponent("notes.txt")
  let folder = root.appendingPathComponent("Subfolder", isDirectory: true)
  try Data().write(to: raw1)
  try Data().write(to: raw2)
  try Data().write(to: py)
  try Data().write(to: txt)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

  let rawEntry1 = try FileEntry(url: raw1)
  let rawEntry2 = try FileEntry(url: raw2)
  let pyEntry = try FileEntry(url: py)
  let txtEntry = try FileEntry(url: txt)
  let folderEntry = try FileEntry(url: folder)

  #expect(OpenWithPreferences.commonExtension(for: [rawEntry1, rawEntry2]) == "arw")
  #expect(OpenWithPreferences.commonExtension(for: [rawEntry1, pyEntry]) == nil)
  #expect(OpenWithPreferences.commonExtension(for: [folderEntry]) == nil)

  let prefs = OpenWithPreferences(defaultAppsByExtension: [
    "arw": "/Applications/Capture One.app",
    "py": "/Applications/MissingEditor.app",
  ])
  let plan = prefs.planOpen(for: [rawEntry1, pyEntry, rawEntry2, txtEntry]) { path in
    path == "/Applications/Capture One.app"
  }
  #expect(plan.missingApps == ["/Applications/MissingEditor.app"])
  #expect(plan.batches == [
    .init(appPath: "/Applications/Capture One.app", urls: [rawEntry1.url, rawEntry2.url]),
    .init(appPath: nil, urls: [pyEntry.url, txtEntry.url]),
  ])
}

@Test @MainActor func savedStateRoundTripsOpenWithAndRecommendedAppsIgnoreSymlinkTarget() throws {
  // Legacy state JSON without new Open With keys remains decodable.
  let legacy = Data(#"{"panes":[],"dualPane":true,"favorites":[],"recent":[],"inspectorVisible":true}"#.utf8)
  let decodedLegacy = try JSONDecoder().decode(SavedState.self, from: legacy)
  #expect(decodedLegacy.pinnedOpenWithApps == nil)
  #expect(decodedLegacy.defaultAppsByExtension == nil)

  var state = decodedLegacy
  state.pinnedOpenWithApps = ["/Applications/Visual Studio Code.app"]
  state.defaultAppsByExtension = ["json": "/Applications/Visual Studio Code.app"]
  let encoded = try JSONEncoder().encode(state)
  let roundTripped = try JSONDecoder().decode(SavedState.self, from: encoded)
  #expect(roundTripped.pinnedOpenWithApps == ["/Applications/Visual Studio Code.app"])
  #expect(roundTripped.defaultAppsByExtension == ["json": "/Applications/Visual Studio Code.app"])

  // Dangling symlink must be safe to query by extension without following target.
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("cove-openwith-link-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  let link = root.appendingPathComponent("broken.txt")
  try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "/nonexistent/cove-missing-target")
  let linkEntry = try FileEntry(url: link)
  let recommended = OpenWithHelper.recommendedApps(for: [linkEntry], excluding: [])
  #expect(!recommended.isEmpty)
}
