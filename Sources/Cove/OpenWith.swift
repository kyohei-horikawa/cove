import AppKit
import CoveCore
import UniformTypeIdentifiers

struct OpenWithPreferences: Equatable, Sendable {
  var pinnedApps: [String]
  var defaultAppsByExtension: [String: String]

  init(pinnedApps: [String] = [], defaultAppsByExtension: [String: String] = [:]) {
    var seen = Set<String>()
    self.pinnedApps = pinnedApps.compactMap { raw in
      let normalized = Self.normalizedAppPath(raw)
      guard let normalized, seen.insert(normalized).inserted else { return nil }
      return normalized
    }
    var defaults: [String: String] = [:]
    for (ext, raw) in defaultAppsByExtension {
      guard let key = Self.normalizedExtension(ext),
            let path = Self.normalizedAppPath(raw) else { continue }
      defaults[key] = path
    }
    self.defaultAppsByExtension = defaults
  }

  static func normalizedExtension(_ raw: String) -> String? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      .drop(while: { $0 == "." })
      .lowercased()
    guard !trimmed.isEmpty, !trimmed.contains("/"), !trimmed.contains(":") else { return nil }
    return String(trimmed)
  }

  static func normalizedAppPath(_ raw: String) -> String? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.hasPrefix("/") else { return nil }
    let url = URL(fileURLWithPath: trimmed).standardizedFileURL
    guard url.pathExtension.lowercased() == "app" else { return nil }
    return url.path
  }

  static func commonExtension(for entries: [FileEntry]) -> String? {
    guard !entries.isEmpty else { return nil }
    var shared: String?
    for entry in entries {
      guard !entry.isDirectory, let ext = normalizedExtension(entry.fileExtension) else { return nil }
      if let current = shared {
        if current != ext { return nil }
      } else {
        shared = ext
      }
    }
    return shared
  }

  @discardableResult
  mutating func pin(appPath: String) -> Bool {
    guard let normalized = Self.normalizedAppPath(appPath),
          !pinnedApps.contains(normalized) else { return false }
    pinnedApps.append(normalized)
    return true
  }

  @discardableResult
  mutating func unpin(appPath: String) -> Bool {
    guard let normalized = Self.normalizedAppPath(appPath) else { return false }
    let before = pinnedApps.count
    pinnedApps.removeAll { $0 == normalized }
    return pinnedApps.count != before
  }

  @discardableResult
  mutating func setDefaultApp(_ appPath: String, forExtension ext: String) -> Bool {
    guard let key = Self.normalizedExtension(ext),
          let normalized = Self.normalizedAppPath(appPath) else { return false }
    defaultAppsByExtension[key] = normalized
    return true
  }

  @discardableResult
  mutating func clearDefaultApp(forExtension ext: String) -> Bool {
    guard let key = Self.normalizedExtension(ext) else { return false }
    return defaultAppsByExtension.removeValue(forKey: key) != nil
  }

  func defaultApp(forExtension ext: String) -> String? {
    guard let key = Self.normalizedExtension(ext) else { return nil }
    return defaultAppsByExtension[key]
  }

  struct OpenBatch: Equatable, Sendable {
    let appPath: String?
    let urls: [URL]
  }

  /// Group files by their Cove-fixed app (preserving first-seen order) while falling back
  /// to macOS default when no fixed app is registered or the configured app is missing.
  func planOpen(for entries: [FileEntry], appExists: (String) -> Bool) -> (batches: [OpenBatch], missingApps: [String]) {
    var order: [String?] = []
    var grouped: [String?: [URL]] = [:]
    var missing: [String] = []
    for entry in entries {
      let target: String?
      if !entry.isDirectory, let configured = defaultApp(forExtension: entry.fileExtension) {
        if appExists(configured) {
          target = configured
        } else {
          if !missing.contains(configured) { missing.append(configured) }
          target = nil
        }
      } else {
        target = nil
      }
      if grouped[target] == nil { order.append(target) }
      grouped[target, default: []].append(entry.url)
    }
    return (order.map { OpenBatch(appPath: $0, urls: grouped[$0] ?? []) }, missing)
  }
}

@MainActor extension StateStore {
  var openWithPreferences: OpenWithPreferences {
    get {
      OpenWithPreferences(
        pinnedApps: state.pinnedOpenWithApps ?? [],
        defaultAppsByExtension: state.defaultAppsByExtension ?? [:])
    }
    set {
      state.pinnedOpenWithApps = newValue.pinnedApps
      state.defaultAppsByExtension = newValue.defaultAppsByExtension
    }
  }
}

@MainActor enum OpenWithHelper {
  static func appDisplayName(at path: String) -> String {
    let url = URL(fileURLWithPath: path)
    if let bundle = Bundle(url: url) {
      if let display = bundle.localizedInfoDictionary?["CFBundleDisplayName"] as? String, !display.isEmpty {
        return display
      }
      if let name = bundle.localizedInfoDictionary?["CFBundleName"] as? String, !name.isEmpty {
        return name
      }
      if let display = bundle.infoDictionary?["CFBundleDisplayName"] as? String, !display.isEmpty {
        return display
      }
    }
    let name = url.deletingPathExtension().lastPathComponent
    return name.isEmpty ? url.lastPathComponent : name
  }

  static func appExists(at path: String) -> Bool {
    var isDir: ObjCBool = false
    return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
  }

  static func appMenuIcon(at path: String) -> NSImage {
    let icon = NSWorkspace.shared.icon(forFile: path)
    icon.size = NSSize(width: 16, height: 16)
    return icon
  }

  /// Query LaunchServices by UTType from extension only so symlinks are never followed and
  /// no target file I/O occurs on the UI thread.
  static func recommendedApps(for entries: [FileEntry], excluding excludedPaths: Set<String>) -> [String] {
    guard let ext = OpenWithPreferences.commonExtension(for: entries),
          let type = UTType(filenameExtension: ext) else { return [] }
    let workspace = NSWorkspace.shared
    var seen = excludedPaths
    var results: [String] = []
    if let preferred = workspace.urlForApplication(toOpen: type)?.standardizedFileURL.path,
       OpenWithPreferences.normalizedAppPath(preferred) != nil,
       appExists(at: preferred), seen.insert(preferred).inserted {
      results.append(preferred)
    }
    let candidates = workspace.urlsForApplications(toOpen: type)
      .map { $0.standardizedFileURL.path }
      .sorted { appDisplayName(at: $0).localizedStandardCompare(appDisplayName(at: $1)) == .orderedAscending }
    for path in candidates {
      guard OpenWithPreferences.normalizedAppPath(path) != nil,
            appExists(at: path), seen.insert(path).inserted else { continue }
      results.append(path)
      if results.count >= 10 { break }
    }
    return results
  }
}

@MainActor final class OpenWithMenuDelegate: NSObject, NSMenuDelegate {
  weak var pane: PaneController?
  init(pane: PaneController) { self.pane = pane }

  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()
    guard let pane, let owner = pane.owner else { return }
    let selected = pane.selection
    guard !selected.isEmpty else { return }

    let prefs = StateStore.shared.openWithPreferences
    let commonExt = OpenWithPreferences.commonExtension(for: selected)
    let fixedApp = commonExt.flatMap { prefs.defaultApp(forExtension: $0) }
    var shownPaths = Set<String>()

    func makeOpenItem(title: String, appPath: String) -> NSMenuItem {
      let item = NSMenuItem(title: title, action: #selector(BrowserWindowController.openSelectedWithApp(_:)), keyEquivalent: "")
      item.target = owner
      item.representedObject = appPath
      if OpenWithHelper.appExists(at: appPath) {
        item.image = OpenWithHelper.appMenuIcon(at: appPath)
      } else {
        item.isEnabled = false
      }
      return item
    }

    // 1. Extension-specific fixed default app (B)
    if let ext = commonExt, let fixedApp {
      let name = OpenWithHelper.appDisplayName(at: fixedApp)
        + (OpenWithHelper.appExists(at: fixedApp) ? "" : L("（見つかりません）"))
      let item = makeOpenItem(
        title: L("%@（.%@ の固定）", name, ext),
        appPath: fixedApp)
      item.state = .on
      menu.addItem(item)
      shownPaths.insert(fixedApp)
      menu.addItem(.separator())
    }

    // 2. Pinned favorite apps (A)
    let pinnedToShow = prefs.pinnedApps.filter { !shownPaths.contains($0) && OpenWithHelper.appExists(at: $0) }
    if !pinnedToShow.isEmpty {
      let header = NSMenuItem(title: L("固定アプリ"), action: nil, keyEquivalent: "")
      header.isEnabled = false
      menu.addItem(header)
      for path in pinnedToShow {
        menu.addItem(makeOpenItem(title: OpenWithHelper.appDisplayName(at: path), appPath: path))
        shownPaths.insert(path)
      }
      menu.addItem(.separator())
    }

    // 3. macOS recommended apps for the extension
    let recommended = OpenWithHelper.recommendedApps(for: selected, excluding: shownPaths)
    if !recommended.isEmpty {
      let header = NSMenuItem(title: L("おすすめ"), action: nil, keyEquivalent: "")
      header.isEnabled = false
      menu.addItem(header)
      for path in recommended {
        menu.addItem(makeOpenItem(title: OpenWithHelper.appDisplayName(at: path), appPath: path))
        shownPaths.insert(path)
      }
      menu.addItem(.separator())
    }

    // 4. Other & management actions
    let other = NSMenuItem(title: L("その他…"), action: #selector(BrowserWindowController.openWith(_:)), keyEquivalent: "")
    other.target = owner
    menu.addItem(other)

    menu.addItem(.separator())

    if let ext = commonExt {
      let setDefault = NSMenuItem(
        title: L(".%@ の固定アプリを設定…", ext),
        action: #selector(BrowserWindowController.chooseDefaultAppForExtension(_:)),
        keyEquivalent: "")
      setDefault.target = owner
      setDefault.representedObject = ext
      menu.addItem(setDefault)

      if let fixedApp {
        let clearDefault = NSMenuItem(
          title: L(".%@ の固定を解除（%@）", ext, OpenWithHelper.appDisplayName(at: fixedApp)),
          action: #selector(BrowserWindowController.clearDefaultAppForExtension(_:)),
          keyEquivalent: "")
        clearDefault.target = owner
        clearDefault.representedObject = ext
        menu.addItem(clearDefault)
      }
    }

    let addPin = NSMenuItem(
      title: L("固定アプリを追加…"),
      action: #selector(BrowserWindowController.addPinnedOpenWithApp(_:)),
      keyEquivalent: "")
    addPin.target = owner
    menu.addItem(addPin)

    if !prefs.pinnedApps.isEmpty {
      let unpinRoot = NSMenuItem(title: L("固定アプリを解除"), action: nil, keyEquivalent: "")
      let unpinMenu = NSMenu(title: L("固定アプリを解除"))
      for path in prefs.pinnedApps {
        let exists = OpenWithHelper.appExists(at: path)
        let title = OpenWithHelper.appDisplayName(at: path) + (exists ? "" : L("（見つかりません）"))
        let item = NSMenuItem(
          title: title,
          action: #selector(BrowserWindowController.removePinnedOpenWithApp(_:)),
          keyEquivalent: "")
        item.target = owner
        item.representedObject = path
        if exists {
          item.image = OpenWithHelper.appMenuIcon(at: path)
        }
        unpinMenu.addItem(item)
      }
      unpinRoot.submenu = unpinMenu
      menu.addItem(unpinRoot)
    }
  }
}

extension BrowserWindowController {
  func openEntries(_ entries: [FileEntry]) {
    guard !entries.isEmpty else { return }
    let prefs = StateStore.shared.openWithPreferences
    let plan = prefs.planOpen(for: entries) { OpenWithHelper.appExists(at: $0) }
    let urls = plan.batches.flatMap(\.urls)
    if urls.contains(where: { IPhoneBrowser.shared.isManaged($0) }) {
      Task { @MainActor [weak self] in
        guard let self else { return }
        do {
          try await self.materializeIPhoneFiles(urls)
          self.presentOpenPlan(plan)
        } catch {
          self.showError(error)
        }
      }
      return
    }
    presentOpenPlan(plan)
  }

  private func presentOpenPlan(_ plan: (batches: [OpenWithPreferences.OpenBatch], missingApps: [String])) {
    if let firstMissing = plan.missingApps.first {
      status(L("固定アプリ「%@」が見つからないため、macOSの既定アプリで開きました",
        OpenWithHelper.appDisplayName(at: firstMissing)))
    }
    for batch in plan.batches {
      if let appPath = batch.appPath {
        openURLs(batch.urls, withApplicationAt: URL(fileURLWithPath: appPath))
      } else {
        for url in batch.urls { NSWorkspace.shared.open(url) }
      }
    }
  }

  func openURLs(_ urls: [URL], withApplicationAt app: URL) {
    guard !urls.isEmpty else { return }
    NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: .init()) {
      [weak self] _, error in
      if let error { Task { @MainActor [weak self] in self?.showError(error) } }
    }
  }

  @objc func openSelectedWithApp(_ sender: NSMenuItem) {
    guard let appPath = sender.representedObject as? String else { return }
    let urls = activePane.selection.map(\.url)
    guard !urls.isEmpty else { return }
    let app = URL(fileURLWithPath: appPath)
    if urls.contains(where: { IPhoneBrowser.shared.isManaged($0) }) {
      Task { @MainActor [weak self] in
        guard let self else { return }
        do {
          try await self.materializeIPhoneFiles(urls)
          self.openURLs(urls, withApplicationAt: app)
        } catch {
          self.showError(error)
        }
      }
      return
    }
    openURLs(urls, withApplicationAt: app)
  }

  @objc func openWith(_ sender: Any?) {
    let selected = activePane.selection
    let urls = selected.map(\.url)
    guard !urls.isEmpty else { return }
    let commonExt = OpenWithPreferences.commonExtension(for: selected)

    let panel = NSOpenPanel()
    panel.canChooseFiles = true
    panel.canChooseDirectories = false
    panel.allowedContentTypes = [.applicationBundle]
    panel.directoryURL = URL(fileURLWithPath: "/Applications")
    panel.prompt = L("このアプリで開く")

    var alwaysCheckbox: NSButton?
    let pinCheckbox = NSButton(checkboxWithTitle: L("固定アプリに追加"), target: nil, action: nil)
    var checkboxes: [NSView] = []
    if let ext = commonExt {
      let always = NSButton(checkboxWithTitle: L("今後 .%@ を常にこのアプリで開く", ext), target: nil, action: nil)
      alwaysCheckbox = always
      checkboxes.append(always)
    }
    checkboxes.append(pinCheckbox)
    let accessory = NSStackView(views: checkboxes)
    accessory.orientation = .vertical
    accessory.alignment = .leading
    accessory.spacing = 6
    accessory.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
    accessory.frame = NSRect(origin: .zero, size: accessory.fittingSize)
    panel.accessoryView = accessory

    guard panel.runModal() == .OK, let app = panel.url else { return }
    let path = app.standardizedFileURL.path
    var prefs = StateStore.shared.openWithPreferences
    var changed = false
    if let ext = commonExt, alwaysCheckbox?.state == .on, prefs.setDefaultApp(path, forExtension: ext) {
      changed = true
      status(L("固定アプリを .%@ に設定しました: %@", ext, OpenWithHelper.appDisplayName(at: path)))
    }
    if pinCheckbox.state == .on, prefs.pin(appPath: path) {
      changed = true
    }
    if changed {
      StateStore.shared.openWithPreferences = prefs
      StateStore.shared.save()
      inspectorModel.refresh()
    }
    openURLs(urls, withApplicationAt: app)
  }

  @objc func chooseDefaultAppForExtension(_ sender: NSMenuItem) {
    guard let ext = sender.representedObject as? String else { return }
    let panel = NSOpenPanel()
    panel.canChooseFiles = true
    panel.canChooseDirectories = false
    panel.allowedContentTypes = [.applicationBundle]
    panel.directoryURL = URL(fileURLWithPath: "/Applications")
    panel.prompt = L("固定アプリを設定")
    guard panel.runModal() == .OK, let app = panel.url else { return }
    let path = app.standardizedFileURL.path
    var prefs = StateStore.shared.openWithPreferences
    guard prefs.setDefaultApp(path, forExtension: ext) else {
      status(L("アプリケーション（.app）を選択してください"))
      return
    }
    // Also pin the app so it stays immediately reachable in the Open With submenu.
    prefs.pin(appPath: path)
    StateStore.shared.openWithPreferences = prefs
    StateStore.shared.save()
    inspectorModel.refresh()
    status(L("固定アプリを .%@ に設定しました: %@", ext, OpenWithHelper.appDisplayName(at: path)))
  }

  @objc func clearDefaultAppForExtension(_ sender: NSMenuItem) {
    guard let ext = sender.representedObject as? String else { return }
    var prefs = StateStore.shared.openWithPreferences
    guard prefs.clearDefaultApp(forExtension: ext) else { return }
    StateStore.shared.openWithPreferences = prefs
    StateStore.shared.save()
    inspectorModel.refresh()
    status(L(".%@ の固定アプリを解除しました", ext))
  }

  @objc func addPinnedOpenWithApp(_ sender: Any?) {
    let panel = NSOpenPanel()
    panel.canChooseFiles = true
    panel.canChooseDirectories = false
    panel.allowedContentTypes = [.applicationBundle]
    panel.directoryURL = URL(fileURLWithPath: "/Applications")
    panel.prompt = L("固定する")
    guard panel.runModal() == .OK, let app = panel.url else { return }
    let path = app.standardizedFileURL.path
    guard OpenWithPreferences.normalizedAppPath(path) != nil else {
      status(L("アプリケーション（.app）を選択してください"))
      return
    }
    var prefs = StateStore.shared.openWithPreferences
    let name = OpenWithHelper.appDisplayName(at: path)
    if prefs.pin(appPath: path) {
      StateStore.shared.openWithPreferences = prefs
      StateStore.shared.save()
      status(L("固定アプリに追加しました: %@", name))
    } else {
      status(L("すでに固定アプリに登録されています: %@", name))
    }
  }

  @objc func removePinnedOpenWithApp(_ sender: NSMenuItem) {
    guard let path = sender.representedObject as? String else { return }
    var prefs = StateStore.shared.openWithPreferences
    guard prefs.unpin(appPath: path) else { return }
    StateStore.shared.openWithPreferences = prefs
    StateStore.shared.save()
    status(L("固定アプリから解除しました: %@", OpenWithHelper.appDisplayName(at: path)))
  }
}
