import AppKit
import Carbon

@main @MainActor enum CoveApp {
  static func main() {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    app.run()
    withExtendedLifetime(delegate) {}
  }
}
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
  var browser: BrowserWindowController!
  private var pendingOpens: [ExternalOpenRequest] = []
  var changingDefaultBrowser = false
  func applicationWillFinishLaunching(_ notification: Notification) {
    for eventID in [kAEMakeObjectsVisible, kAERevealSelection] {
      NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(revealEvent(_:reply:)),
        forEventClass: AEEventClass(kAEMiscStandards), andEventID: AEEventID(eventID))
    }
  }
  func application(_ application: NSApplication, open urls: [URL]) {
    receiveOpen(ExternalOpenRequest(urls: urls))
  }
  private func receiveOpen(_ request: ExternalOpenRequest) {
    if let browser { browser.enqueueExternalOpen(request) }
    else { pendingOpens.append(request) }
  }
  @objc private func revealEvent(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
    guard let descriptor = event.paramDescriptor(forKeyword: keyDirectObject) else { return }
    receiveOpen(ExternalOpenRequest(urls: FileViewerEvents.urls(from: descriptor), revealing: true))
  }
  func applicationDidFinishLaunching(_ notification: Notification) {
    if let name = StateStore.shared.state.appearance {
      NSApp.appearance = NSAppearance(named: NSAppearance.Name(name))
    }
    let args = CommandLine.arguments
    let initial: URL? = args.firstIndex(of: "--folder").flatMap {
      guard args.indices.contains($0 + 1) else { return nil }
      let expanded = NSString(string: args[$0 + 1]).expandingTildeInPath
      return URL(fileURLWithPath: expanded).standardizedFileURL
    }
    browser = BrowserWindowController(initial: nil)
    makeMenu()
    browser.showWindow(nil)
    NSApp.activate(ignoringOtherApps: true)
    browser.window?.makeFirstResponder(browser.activePane.fileView)
    if let initial { pendingOpens.append(ExternalOpenRequest(urls: [initial])) }
    for request in pendingOpens { browser.enqueueExternalOpen(request) }
    pendingOpens = []
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    if !flag || browser.window?.isVisible != true {
      browser.showWindow(nil)
      browser.window?.makeFirstResponder(browser.activePane.fileView)
    }
    return true
  }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    if changingDefaultBrowser {
      browser?.status(L("標準ファイルブラウザの設定完了後に終了してください"))
      return .terminateCancel
    }
    if browser?.busy == true {
      browser.status(L("ファイル操作完了後に終了してください"))
      NSSound.beep()
      return .terminateCancel
    }
    browser?.saveState()
    return .terminateNow
  }
  func makeMenu() {
    let main = NSMenu()
    NSApp.mainMenu = main
    func menu(_ name: String) -> NSMenu {
      let item = NSMenuItem()
      item.title = name
      let sub = NSMenu(title: name)
      item.submenu = sub
      main.addItem(item)
      return sub
    }
    func add(
      _ menu: NSMenu, _ title: String, _ selector: Selector, _ key: String = "",
      _ mods: NSEvent.ModifierFlags = .command, target: AnyObject? = nil
    ) {
      let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
      item.keyEquivalentModifierMask = mods
      item.target = target ?? browser
      menu.addItem(item)
    }
    let app = menu("Cove")
    add(app, L("Coveについて"), #selector(showAbout(_:)), target: self)
    add(app, L("Coveを標準ファイルブラウザにする"), #selector(toggleDefaultFileBrowser(_:)), target: self)
    app.addItem(.separator())
    add(app, L("Coveを隠す"), #selector(NSApplication.hide(_:)), "h", target: NSApp)
    add(
      app, L("ほかを隠す"), #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option],
      target: NSApp)
    app.addItem(.separator())
    add(app, L("Coveを終了"), #selector(NSApplication.terminate(_:)), "q", target: NSApp)
    let file = menu(L("ファイル"))
    add(file, L("カード取り込み…"), #selector(BrowserWindowController.showCardIngest(_:)))
    add(file, L("フォルダを開く…"), #selector(BrowserWindowController.openFolder(_:)), "o")
    add(
      file, L("開く"), #selector(BrowserWindowController.openSelected(_:)),
      String(UnicodeScalar(NSDownArrowFunctionKey)!), .command)
    add(file, L("情報を見る"), #selector(BrowserWindowController.showGetInfo(_:)), "i")
    add(file, L("ボリュームを取り出す"), #selector(BrowserWindowController.ejectSelectedVolume(_:)), "e")
    add(file, L("新規フォルダ…"), #selector(BrowserWindowController.newFolder(_:)), "n", [.command, .shift])
    add(
      file, L("タグを付ける…"), #selector(BrowserWindowController.showTagPicker(_:)),
      TagShortcut.pickerKeyEquivalent, TagShortcut.pickerModifierMask)
    add(file, L("新しいタグを作成…"), #selector(BrowserWindowController.newTag(_:)), "t", [.command, .control])
    let fileTagItem = NSMenuItem(title: L("タグ"), action: nil, keyEquivalent: "")
    let fileTagMenu = NSMenu(title: L("タグ"))
    browser.fileTagMenu = fileTagMenu
    fileTagMenu.delegate = browser.fileTagMenuDelegate
    browser.fileTagMenuDelegate.menuNeedsUpdate(fileTagMenu)
    fileTagItem.submenu = fileTagMenu
    file.addItem(fileTagItem)
    let fileShareItem = NSMenuItem(title: L("共有"), action: nil, keyEquivalent: "")
    let fileShareMenu = NSMenu(title: L("共有"))
    fileShareMenu.delegate = browser.fileShareMenuDelegate
    fileShareItem.submenu = fileShareMenu
    file.addItem(fileShareItem)
    add(file, L("AirDropで共有…"), #selector(BrowserWindowController.shareSelectedViaAirDrop(_:)))
    file.addItem(.separator())
    add(file, L("新規タブ"), #selector(BrowserWindowController.newTab(_:)), "t")
    add(file, L("タブを閉じる"), #selector(BrowserWindowController.closeTab(_:)), "w")
    add(
      file, L("閉じたタブを復元"), #selector(BrowserWindowController.restoreTab(_:)), "t", [.command, .shift])
    add(
      file, L("前のタブ"), #selector(BrowserWindowController.selectPreviousTab(_:)), "[", [.command, .shift])
    add(
      file, L("次のタブ"), #selector(BrowserWindowController.selectNextTab(_:)), "]", [.command, .shift])
    file.addItem(.separator())
    add(file, L("複製"), #selector(BrowserWindowController.duplicateSelected(_:)), "d")
    add(file, L("名前を変更…"), #selector(BrowserWindowController.renameSelected(_:)))
    add(file, L("ゴミ箱に入れる…"), #selector(BrowserWindowController.trashSelected(_:)))
    add(file, L("元の場所に戻す"), #selector(BrowserWindowController.putBackSelected(_:)))
    add(file, L("指定フォルダへ復元…"), #selector(BrowserWindowController.restoreSelectedToFolder(_:)))
    add(
      file, L("ゴミ箱を空にする…"), #selector(BrowserWindowController.emptyTrash(_:)),
      String(UnicodeScalar(NSDeleteCharacter)!), [.command, .shift])
    let trashShortcut = NSMenuItem(title: L("ゴミ箱に入れる"),
      action: #selector(BrowserWindowController.trashSelectedImmediately(_:)),
      keyEquivalent: String(UnicodeScalar(NSDeleteCharacter)!))
    trashShortcut.target = browser
    trashShortcut.keyEquivalentModifierMask = .command
    trashShortcut.isHidden = true
    trashShortcut.allowsKeyEquivalentWhenHidden = true
    file.addItem(trashShortcut)
    let edit = menu(L("編集"))
    let undoItem = NSMenuItem(
      title: L("ファイル操作を取り消す"), action: #selector(BrowserWindowController.undo(_:)),
      keyEquivalent: "z")
    undoItem.keyEquivalentModifierMask = .command
    undoItem.target = nil
    edit.addItem(undoItem)
    edit.addItem(.separator())
    for (title, selector, key) in [
      (L("カット"), #selector(NSText.cut(_:)), "x"), (L("コピー"), #selector(NSText.copy(_:)), "c"),
      (L("ペースト"), #selector(NSText.paste(_:)), "v"), (L("すべて選択"), #selector(NSText.selectAll(_:)), "a"),
    ] {
      let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
      item.target = nil
      edit.addItem(item)
    }
    add(
      edit, L("絶対パスをコピー"), #selector(BrowserWindowController.copyPaths(_:)), "c", [.command, .option])
    add(
      edit, L("コピーした項目を移動…"), #selector(BrowserWindowController.pasteAndMove(_:)), "v",
      [.command, .option])
    edit.addItem(.separator())
    add(
      edit, L("対向ペインへコピー"), #selector(BrowserWindowController.copyToOther(_:)),
      String(UnicodeScalar(NSF5FunctionKey)!), [])
    add(
      edit, L("対向ペインへ移動…"), #selector(BrowserWindowController.moveToOther(_:)),
      String(UnicodeScalar(NSF6FunctionKey)!), [])
    edit.addItem(.separator())
    add(edit, L("コピーを照合"), #selector(BrowserWindowController.toggleCopyVerification(_:)), "", [])
    let view = menu(L("表示"))
    let languageItem = NSMenuItem(title: L("言語"), action: nil, keyEquivalent: "")
    let languages = NSMenu(title: L("言語"))
    for (language, title) in [(AppLanguage.system, L("システムに合わせる")), (.japanese, "日本語"), (.english, "English")] {
      let item = NSMenuItem(title: title, action: #selector(setLanguage(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = language.rawValue
      item.state = (StateStore.shared.state.language ?? "system") == language.rawValue ? .on : .off
      languages.addItem(item)
    }
    languageItem.submenu = languages
    view.addItem(languageItem)
    view.addItem(.separator())
    add(view, L("リスト表示"), #selector(BrowserWindowController.showList(_:)), "1", [.command, .option])
    add(view, L("タイル表示"), #selector(BrowserWindowController.showTiles(_:)), "2", [.command, .option])
    view.addItem(.separator())
    add(view, "Quick Look", #selector(BrowserWindowController.quickLook(_:)), " ", [])
    add(view, L("再読み込み"), #selector(BrowserWindowController.refresh(_:)), "r")
    add(view, L("このフォルダを検索"), #selector(BrowserWindowController.focusSearch(_:)), "f")
    let tagFilterItem = NSMenuItem(title: L("タグで絞り込み"), action: nil, keyEquivalent: "")
    let tagFilterMenu = NSMenu(title: L("タグで絞り込み"))
    browser.viewTagFilterMenu = tagFilterMenu
    tagFilterMenu.delegate = browser.viewTagFilterMenuDelegate
    tagFilterItem.submenu = tagFilterMenu
    view.addItem(tagFilterItem)
    add(
      view, L("隠しファイルを表示"), #selector(BrowserWindowController.toggleHidden(_:)), ".",
      [.command, .shift])
    view.addItem(.separator())
    add(view, L("2ペイン"), #selector(BrowserWindowController.togglePanes(_:)), "2")
    add(view, L("左右に分割"), #selector(BrowserWindowController.toggleColumns(_:)))
    add(view, L("上下に分割"), #selector(BrowserWindowController.toggleRows(_:)))
    add(view, L("4ペイン"), #selector(BrowserWindowController.showFourPanes(_:)))
    add(view, L("分割方向を切り替え"), #selector(BrowserWindowController.toggleOrientation(_:)))
    add(
      view, L("サイドバー"), #selector(BrowserWindowController.toggleSidebar(_:)), "s", [.command, .option])
    add(
      view, L("情報パネル"), #selector(BrowserWindowController.toggleInspector(_:)), "i",
      [.command, .option])
    add(
      view, L("フォルダ統計…"), #selector(BrowserWindowController.showStatistics(_:)), "i",
      [.command, .shift])
    add(view, L("操作履歴…"), #selector(BrowserWindowController.showHistory(_:)), "h", [.command, .shift])
    let appearanceItem = NSMenuItem(title: L("外観"), action: nil, keyEquivalent: "")
    let appearanceMenu = NSMenu(title: L("外観"))
    appearanceItem.submenu = appearanceMenu
    view.addItem(appearanceItem)
    for (i, title) in [L("システムに合わせる"), L("ライト"), L("ダーク")].enumerated() {
      let item = NSMenuItem(title: title, action: #selector(BrowserWindowController.setAppearance(_:)), keyEquivalent: "")
      item.tag = i
      item.target = browser
      appearanceMenu.addItem(item)
    }
    add(view, L("作成日時・更新日時の列を表示"), #selector(BrowserWindowController.showDateColumns(_:)))
    add(view, L("フォルダサイズを計算"), #selector(BrowserWindowController.toggleFolderSizes(_:)))
    let sortItem = NSMenuItem(title: L("並べ替え"), action: nil, keyEquivalent: "")
    let sortMenu = NSMenu(title: L("並べ替え"))
    sortItem.submenu = sortMenu
    view.addItem(sortItem)
    for column in BrowserColumn.allCases {
      let item = NSMenuItem(
        title: column.title, action: #selector(BrowserWindowController.sortByColumn(_:)), keyEquivalent: "")
      item.representedObject = column.rawValue
      item.target = browser
      sortMenu.addItem(item)
    }
    sortMenu.addItem(.separator())
    for (title, tag) in [(L("昇順"), 1), (L("降順"), 0)] {
      let item = NSMenuItem(
        title: title, action: #selector(BrowserWindowController.setSortOrder(_:)), keyEquivalent: "")
      item.tag = tag
      item.target = browser
      sortMenu.addItem(item)
    }
    let columnsItem = NSMenuItem(title: L("カラム"), action: nil, keyEquivalent: "")
    let columns = NSMenu(title: L("カラム"))
    columnsItem.submenu = columns
    view.addItem(columnsItem)
    for column in BrowserColumn.allCases {
      let item = NSMenuItem(
        title: column.title, action: #selector(BrowserWindowController.toggleColumn(_:)), keyEquivalent: "")
      item.representedObject = column.rawValue
      item.target = browser
      columns.addItem(item)
    }
    view.addItem(.separator())
    add(view, L("表示を拡大"), #selector(BrowserWindowController.increaseDisplaySize(_:)), "+")
    // Also accept Command-= on keyboards where + requires Shift.
    let plusAlias = NSMenuItem(title: L("表示を拡大"), action: #selector(BrowserWindowController.increaseDisplaySize(_:)), keyEquivalent: "=")
    plusAlias.target = browser
    plusAlias.keyEquivalentModifierMask = .command
    plusAlias.isHidden = true
    plusAlias.allowsKeyEquivalentWhenHidden = true
    view.addItem(plusAlias)
    add(view, L("表示を縮小"), #selector(BrowserWindowController.decreaseDisplaySize(_:)), "-")
    add(view, L("標準の表示サイズ"), #selector(BrowserWindowController.resetDisplaySize(_:)), "0")
    let densityItem = NSMenuItem(title: L("表示密度"), action: nil, keyEquivalent: "")
    let density = NSMenu(title: L("表示密度"))
    densityItem.submenu = density
    view.addItem(densityItem)
    for (name, height) in [(L("コンパクト"), 24), (L("標準"), 30), (L("ゆったり"), 38)] {
      let item = NSMenuItem(
        title: name, action: #selector(BrowserWindowController.setDensity(_:)), keyEquivalent: "")
      item.tag = height
      item.target = browser
      density.addItem(item)
    }
    let go = menu(L("移動"))
    add(go, L("コマンドと場所…"), #selector(BrowserWindowController.showCommandPalette(_:)), "p", [.command, .shift])
    add(go, L("フォルダへ移動…"), #selector(BrowserWindowController.showLocationPalette(_:)), "p")
    go.addItem(.separator())
    add(go, L("パスを入力"), #selector(BrowserWindowController.focusPath(_:)), "l")
    add(go, L("戻る"), #selector(BrowserWindowController.back(_:)), "[")
    add(go, L("進む"), #selector(BrowserWindowController.forward(_:)), "]")
    add(
      go, L("親フォルダ"), #selector(BrowserWindowController.parentFolder(_:)),
      String(UnicodeScalar(NSUpArrowFunctionKey)!), .command)
    add(
      go, L("パンくずを左へ移動"), #selector(BrowserWindowController.breadcrumbLeft(_:)),
      String(UnicodeScalar(NSLeftArrowFunctionKey)!), .option)
    add(
      go, L("パンくずを右へ移動"), #selector(BrowserWindowController.breadcrumbRight(_:)),
      String(UnicodeScalar(NSRightArrowFunctionKey)!), .option)
    add(go, L("ペインを切り替え"), #selector(BrowserWindowController.switchPane(_:)), "\t", .control)
    for index in 0..<4 {
      let item = NSMenuItem(title: L("ペイン%@へ移動", String(index + 1)),
        action: #selector(BrowserWindowController.selectPane(_:)), keyEquivalent: String(index + 1))
      item.keyEquivalentModifierMask = .control
      item.target = browser
      item.tag = index
      go.addItem(item)
    }
    add(
      go, L("お気に入りを切り替え"), #selector(BrowserWindowController.addFavorite(_:)), "d", [.command, .shift])
    add(go, L("お気に入りにフォルダを追加…"), #selector(BrowserWindowController.chooseFavoriteFolders(_:)))
    go.addItem(.separator())
    add(go, L("ゴミ箱"), #selector(BrowserWindowController.openTrash(_:)))
    let presets = menu(L("プリセット"))
    browser.presetMenu = presets
    presets.delegate = browser.presetMenuDelegate
    browser.presetMenuDelegate.menuNeedsUpdate(presets)
    let workspaces = menu(L("ワークスペース"))
    browser.workspaceMenu = workspaces
    workspaces.delegate = browser
    browser.menuNeedsUpdate(workspaces)
    let window = menu(L("ウィンドウ"))
    NSApp.windowsMenu = window
    let minimize = NSMenuItem(title: L("最小化"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
    minimize.target = nil
    window.addItem(minimize)
    let zoom = NSMenuItem(title: L("拡大／縮小"), action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
    zoom.target = nil
    window.addItem(zoom)
    let help = menu(L("ヘルプ"))
    NSApp.helpMenu = help
    add(help, L("Coveについて"), #selector(showAbout(_:)), target: self)
  }
  @objc func showAbout(_ sender: Any?) {
    let style = NSMutableParagraphStyle()
    style.alignment = .center
    let text = """
    Icons: Material Icon Theme v5.40.0 (MIT License)
    Copyright (c) 2025 Material Extensions
    """
    let credits = NSAttributedString(string: text, attributes: [
      .font: NSFont.systemFont(ofSize: 11),
      .foregroundColor: NSColor.secondaryLabelColor,
      .paragraphStyle: style,
    ])
    NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
  }
}
