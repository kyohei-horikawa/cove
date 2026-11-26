import AppKit
import CoreServices
import UniformTypeIdentifiers

struct FileBrowserBackup: Codable {
  var fileViewer: String?
  var folderApplication: String?
  var folderHandler: String?
}

@MainActor enum DefaultFileBrowser {
  static var identifier: String { Bundle.main.bundleIdentifier ?? "dev.kyohei.cove" }
  static var viewer: String? {
    CFPreferencesCopyValue("NSFileViewer" as CFString, kCFPreferencesAnyApplication,
      kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? String
  }
  static var isEnabled: Bool { viewer == identifier }
  static var folderHandler: String? {
    LSCopyDefaultRoleHandlerForContentType(UTType.folder.identifier as CFString, .all)?.takeRetainedValue() as String?
  }
  static func setFolderHandler(_ identifier: String) throws {
    let result = LSSetDefaultRoleHandlerForContentType(UTType.folder.identifier as CFString, .all, identifier as CFString)
    guard result == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(result)) }
  }
  static func setViewer(_ value: String?) throws {
    CFPreferencesSetValue("NSFileViewer" as CFString, value as CFString?, kCFPreferencesAnyApplication,
      kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    guard CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) else {
      throw NSError(domain: "Cove.FileBrowser", code: 1,
        userInfo: [NSLocalizedDescriptionKey: L("標準ファイルブラウザの設定を保存できませんでした")])
    }
  }
  static func setEnabled(_ enabled: Bool) async throws -> Bool {
    let store = StateStore.shared
    let workspace = NSWorkspace.shared
    if enabled {
      guard !isEnabled else { return folderHandler == identifier }
      let app = Bundle.main.bundleURL
      guard app.pathExtension == "app" else {
        throw NSError(domain: "Cove.FileBrowser", code: 2,
          userInfo: [NSLocalizedDescriptionKey: L("Cove.appから設定してください")])
      }
      let backup = FileBrowserBackup(fileViewer: viewer,
        folderApplication: workspace.urlForApplication(toOpen: .folder)?.path, folderHandler: folderHandler)
      // Save recovery information before changing a system preference.
      if store.state.fileBrowserBackup == nil || workspace.urlForApplication(toOpen: .folder) != app {
        store.state.fileBrowserBackup = backup
      }
      store.save()
      let registration = LSRegisterURL(app as CFURL, true)
      guard registration == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(registration)) }
      // Modern macOS rejects public.folder handler changes with paramErr (-50) even via
      // LSSetDefaultRoleHandlerForContentType. Attempt best-effort and always configure NSFileViewer.
      let folderUpdated: Bool
      do {
        try setFolderHandler(identifier)
        folderUpdated = folderHandler == identifier
      } catch {
        folderUpdated = false
      }
      do { try setViewer(identifier) }
      catch {
        if folderUpdated {
          try? setFolderHandler(store.state.fileBrowserBackup?.folderHandler ?? "com.apple.finder")
        }
        throw error
      }
      return folderUpdated
    } else {
      let backup = store.state.fileBrowserBackup
      if folderHandler == identifier {
        let previous = backup?.folderApplication.flatMap { Bundle(url: URL(fileURLWithPath: $0))?.bundleIdentifier }
        try? setFolderHandler(backup?.folderHandler ?? previous ?? "com.apple.finder")
      }
      if isEnabled {
        let restoredViewer = backup?.fileViewer == identifier ? nil : backup?.fileViewer
        try setViewer(restoredViewer)
      }
      store.state.fileBrowserBackup = nil
      store.save()
      return true
    }
  }
}

extension AppDelegate {
  @objc func toggleDefaultFileBrowser(_ sender: Any?) {
    guard !changingDefaultBrowser else { return }
    let enabled = !DefaultFileBrowser.isEnabled
    changingDefaultBrowser = true
    Task {
      defer { changingDefaultBrowser = false }
      do {
        let folderUpdated = try await DefaultFileBrowser.setEnabled(enabled)
        if enabled {
          browser.status(folderUpdated
            ? L("Coveを標準ファイルブラウザに設定しました")
            : L("「Finderで表示」の標準ビューアをCoveに設定しました（フォルダの標準アプリはmacOSにより維持されました）"))
        } else {
          browser.status(L("標準ファイルブラウザの設定を元に戻しました"))
        }
      } catch { browser.showError(error) }
    }
  }
}
