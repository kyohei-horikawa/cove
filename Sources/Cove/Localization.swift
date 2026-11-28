import AppKit
import CoveCore

enum AppLanguage: String, CaseIterable {
  case system, japanese = "ja", english = "en"
  func resolved(preferred: [String] = Locale.preferredLanguages) -> String {
    switch self {
    case .japanese: "ja"
    case .english: "en"
    case .system: preferred.first?.hasPrefix("ja") == true ? "ja" : "en"
    }
  }
}

enum LocalizedText {
  // The explicit app resource path also works after moving the distributable app.
  static let resources: Bundle = {
    if let url = Bundle.main.resourceURL?.appendingPathComponent("Cove_Cove.bundle"),
       let bundle = Bundle(url: url) { return bundle }
    return .module
  }()
  static func text(_ key: String, language: String, arguments: [String] = []) -> String {
    let bundle = resources.url(forResource: language, withExtension: "lproj").flatMap(Bundle.init(url:))
    let format = bundle?.localizedString(forKey: key, value: key, table: nil) ?? key
    guard !arguments.isEmpty else { return format }
    return String(format: format, locale: Locale(identifier: language), arguments: arguments)
  }
}

@MainActor func L(_ key: String, _ arguments: String...) -> String {
  let language = AppLanguage(rawValue: StateStore.shared.state.language ?? "system") ?? .system
  return LocalizedText.text(key, language: language.resolved(), arguments: arguments)
}

@MainActor func errorText(_ error: any Error) -> String {
  if let error = error as? CoveError {
    switch error {
    case .invalidName: return L("名前には空文字・/・:・改行・.・..を使用できません。")
    case .collision(let path): return L("同名の項目が存在します。上書きしません: %@", path)
    case .changed(let path): return L("操作後に項目が変更されたため、安全に続行できません: %@", path)
    case .noUndo: return L("取り消せる操作がありません。")
    case .verificationFailed: return L("コピーの整合性検証に失敗しました。移動元は保持されています。")
    case .unsupported(let message), .io(let message): return L(message)
    }
  }
  if let error = error as? WorkspaceError { return L(error.localizedDescription) }
  if let error = error as? TagError {
    switch error {
    case .invalidName: return L("タグ名は1〜60文字で、/ や改行は使用できません。")
    case .duplicateName(let name): return L("同じ階層に同名のタグが存在します: %@", name)
    case .tagNotFound: return L("指定されたタグが見つかりません。")
    case .invalidParent: return L("自分自身または子孫タグの下へ移動できません。")
    }
  }
  if let error = error as? PanePresetError {
    switch error {
    case .invalidName: return L("プリセット名は1〜60文字で、改行は使用できません。")
    case .duplicateName(let name): return L("同じ名前のプリセットが存在します: %@", name)
    case .invalidFolderCount: return L("ペイン数とフォルダ数の設定が一致しません。")
    case .invalidPath(let path): return L("有効な絶対フォルダパスを指定してください: %@", path)
    case .presetNotFound: return L("指定されたプリセットが見つかりません。")
    }
  }
  return error.localizedDescription
}

extension AppDelegate {
  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    if item.action == #selector(toggleDefaultFileBrowser(_:)) {
      item.state = DefaultFileBrowser.isEnabled ? .on : .off
      return !changingDefaultBrowser && browser?.busy != true
    }
    guard item.action == #selector(setLanguage(_:)) else { return true }
    return !browser.busy && browser.favoriteValidationCount == 0 && browser.window?.attachedSheet == nil
  }
  @objc func setLanguage(_ sender: NSMenuItem) {
    guard let raw = sender.representedObject as? String,
          AppLanguage(rawValue: raw) != nil, !browser.busy,
          browser.favoriteValidationCount == 0, browser.window?.attachedSheet == nil else { return }
    browser.saveState()
    StateStore.shared.state.language = raw
    StateStore.shared.save()
    let previous = browser!
    previous.statisticsTask?.cancel()
    previous.historyTask?.cancel()
    previous.statusDismissTask?.cancel()
    previous.presetStatusTask?.cancel()
    previous.inspectorModel.clear()
    let queuedOpens = previous.externalOpenQueue
    previous.externalOpenQueue = []
    previous.panes.forEach { $0.teardown() }
    previous.palette?.close()
    previous.tagPicker?.close()
    previous.getInfoController?.close()
    previous.historyWindow?.close()
    previous.hideQuickLookIfVisible()
    previous.window?.close()
    browser = BrowserWindowController(initial: nil, operations: previous.operations)
    browser.canUndo = previous.canUndo
    browser.previousWorkspace = previous.previousWorkspace
    let visible = Set(browser.layout.visibleIndices)
    for (index, (old, pane)) in zip(previous.panes, browser.panes).enumerated() {
      pane.restoreSession(from: old, isVisible: visible.contains(index))
    }
    browser.activate(browser.activePane)
    makeMenu()
    browser.showWindow(nil)
    browser.window?.makeFirstResponder(browser.activePane.fileView)
    for request in queuedOpens { browser.enqueueExternalOpen(request) }
  }
}
