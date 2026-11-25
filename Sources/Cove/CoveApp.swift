import AppKit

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
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
  var browser: BrowserWindowController!
  func applicationDidFinishLaunching(_ notification: Notification) {
    if let name = StateStore.shared.state.appearance {
      NSApp.appearance = NSAppearance(named: NSAppearance.Name(name))
    }
    let args = CommandLine.arguments
    let initial: URL? = args.firstIndex(of: "--folder").flatMap {
      args.indices.contains($0 + 1) ? URL(fileURLWithPath: args[$0 + 1]) : nil
    }
    browser = BrowserWindowController(initial: initial)
    makeMenu()
    browser.showWindow(nil)
    NSApp.activate(ignoringOtherApps: true)
    browser.window?.makeFirstResponder(browser.activePane.fileView)
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    browser.showWindow(nil)
    return true
  }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    if browser?.busy == true {
      browser.status("ファイル操作完了後に終了してください")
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
    add(app, "Coveについて", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), target: NSApp)
    app.addItem(.separator())
    add(app, "Coveを隠す", #selector(NSApplication.hide(_:)), "h", target: NSApp)
    add(
      app, "ほかを隠す", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option],
      target: NSApp)
    app.addItem(.separator())
    add(app, "Coveを終了", #selector(NSApplication.terminate(_:)), "q", target: NSApp)
    let file = menu("ファイル")
    add(file, "フォルダを開く…", #selector(BrowserWindowController.openFolder(_:)), "o")
    add(
      file, "開く", #selector(BrowserWindowController.openSelected(_:)),
      String(UnicodeScalar(NSDownArrowFunctionKey)!), .command)
    add(file, "新規フォルダ…", #selector(BrowserWindowController.newFolder(_:)), "n", [.command, .shift])
    file.addItem(.separator())
    add(file, "新規タブ", #selector(BrowserWindowController.newTab(_:)), "t")
    add(file, "タブを閉じる", #selector(BrowserWindowController.closeTab(_:)), "w")
    add(
      file, "閉じたタブを復元", #selector(BrowserWindowController.restoreTab(_:)), "t", [.command, .shift])
    file.addItem(.separator())
    add(file, "複製", #selector(BrowserWindowController.duplicateSelected(_:)), "d")
    add(file, "名前を変更…", #selector(BrowserWindowController.renameSelected(_:)))
    add(
      file, "ゴミ箱に入れる…", #selector(BrowserWindowController.trashSelected(_:)),
      String(UnicodeScalar(NSDeleteCharacter)!), .command)
    let edit = menu("編集")
    add(edit, "ファイル操作を取り消す", #selector(BrowserWindowController.undoOperation(_:)), "z")
    edit.addItem(.separator())
    for (title, selector, key) in [
      ("カット", #selector(NSText.cut(_:)), "x"), ("コピー", #selector(NSText.copy(_:)), "c"),
      ("ペースト", #selector(NSText.paste(_:)), "v"), ("すべて選択", #selector(NSText.selectAll(_:)), "a"),
    ] {
      let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
      item.target = nil
      edit.addItem(item)
    }
    add(
      edit, "絶対パスをコピー", #selector(BrowserWindowController.copyPaths(_:)), "c", [.command, .option])
    add(
      edit, "コピーした項目を移動…", #selector(BrowserWindowController.pasteAndMove(_:)), "v",
      [.command, .option])
    edit.addItem(.separator())
    add(
      edit, "対向ペインへコピー", #selector(BrowserWindowController.copyToOther(_:)),
      String(UnicodeScalar(NSF5FunctionKey)!), [])
    add(
      edit, "対向ペインへ移動…", #selector(BrowserWindowController.moveToOther(_:)),
      String(UnicodeScalar(NSF6FunctionKey)!), [])
    let view = menu("表示")
    add(view, "リスト表示", #selector(BrowserWindowController.showList(_:)), "1", [.command, .option])
    add(view, "タイル表示", #selector(BrowserWindowController.showTiles(_:)), "2", [.command, .option])
    view.addItem(.separator())
    add(view, "Quick Look", #selector(BrowserWindowController.quickLook(_:)), " ", [])
    add(view, "再読み込み", #selector(BrowserWindowController.refresh(_:)), "r")
    add(view, "このフォルダを検索", #selector(BrowserWindowController.focusSearch(_:)), "f")
    add(
      view, "隠しファイルを表示", #selector(BrowserWindowController.toggleHidden(_:)), ".",
      [.command, .shift])
    view.addItem(.separator())
    add(view, "2ペイン", #selector(BrowserWindowController.togglePanes(_:)), "2")
    add(view, "分割方向を切り替え", #selector(BrowserWindowController.toggleOrientation(_:)))
    add(
      view, "サイドバー", #selector(BrowserWindowController.toggleSidebar(_:)), "s", [.command, .option])
    add(
      view, "情報パネル", #selector(BrowserWindowController.toggleInspector(_:)), "i",
      [.command, .option])
    add(
      view, "フォルダ統計…", #selector(BrowserWindowController.showStatistics(_:)), "i",
      [.command, .shift])
    add(view, "操作履歴…", #selector(BrowserWindowController.showHistory(_:)), "h", [.command, .shift])
    let appearanceItem = NSMenuItem(title: "外観", action: nil, keyEquivalent: "")
    let appearanceMenu = NSMenu(title: "外観")
    appearanceItem.submenu = appearanceMenu
    view.addItem(appearanceItem)
    for (i, title) in ["システムに合わせる", "ライト", "ダーク"].enumerated() {
      let item = NSMenuItem(title: title, action: #selector(BrowserWindowController.setAppearance(_:)), keyEquivalent: "")
      item.tag = i
      item.target = browser
      appearanceMenu.addItem(item)
    }
    add(view, "作成日時・更新日時の列を表示", #selector(BrowserWindowController.showDateColumns(_:)))
    let columnsItem = NSMenuItem(title: "カラム", action: nil, keyEquivalent: "")
    let columns = NSMenu(title: "カラム")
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
    add(view, "表示を拡大", #selector(BrowserWindowController.increaseDisplaySize(_:)), "+")
    // Also accept Command-= on keyboards where + requires Shift.
    let plusAlias = NSMenuItem(title: "表示を拡大", action: #selector(BrowserWindowController.increaseDisplaySize(_:)), keyEquivalent: "=")
    plusAlias.target = browser
    plusAlias.keyEquivalentModifierMask = .command
    plusAlias.isHidden = true
    plusAlias.allowsKeyEquivalentWhenHidden = true
    view.addItem(plusAlias)
    add(view, "表示を縮小", #selector(BrowserWindowController.decreaseDisplaySize(_:)), "-")
    add(view, "標準の表示サイズ", #selector(BrowserWindowController.resetDisplaySize(_:)), "0")
    let densityItem = NSMenuItem(title: "表示密度", action: nil, keyEquivalent: "")
    let density = NSMenu(title: "表示密度")
    densityItem.submenu = density
    view.addItem(densityItem)
    for (name, height) in [("コンパクト", 24), ("標準", 30), ("ゆったり", 38)] {
      let item = NSMenuItem(
        title: name, action: #selector(BrowserWindowController.setDensity(_:)), keyEquivalent: "")
      item.tag = height
      item.target = browser
      density.addItem(item)
    }
    let go = menu("移動")
    add(go, "コマンドと場所…", #selector(BrowserWindowController.showCommandPalette(_:)), "p", [.command, .shift])
    add(go, "フォルダへ移動…", #selector(BrowserWindowController.showLocationPalette(_:)), "p")
    go.addItem(.separator())
    add(go, "パスを入力", #selector(BrowserWindowController.focusPath(_:)), "l")
    add(go, "戻る", #selector(BrowserWindowController.back(_:)), "[")
    add(go, "進む", #selector(BrowserWindowController.forward(_:)), "]")
    add(
      go, "親フォルダ", #selector(BrowserWindowController.parentFolder(_:)),
      String(UnicodeScalar(NSUpArrowFunctionKey)!), .command)
    add(go, "ペインを切り替え", #selector(BrowserWindowController.switchPane(_:)), "\t", .control)
    add(
      go, "お気に入りを切り替え", #selector(BrowserWindowController.addFavorite(_:)), "d", [.command, .shift])
    add(go, "お気に入りにフォルダを追加…", #selector(BrowserWindowController.chooseFavoriteFolders(_:)))
    let workspaces = menu("ワークスペース")
    browser.workspaceMenu = workspaces
    workspaces.delegate = browser
    browser.menuNeedsUpdate(workspaces)
    let window = menu("ウィンドウ")
    NSApp.windowsMenu = window
    add(window, "最小化", #selector(NSWindow.performMiniaturize(_:)), "m", target: browser.window)
    let help = menu("ヘルプ")
    NSApp.helpMenu = help
    add(help, "Coveについて", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), target: NSApp)
  }
}
