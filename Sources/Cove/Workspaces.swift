import AppKit
import CoveCore

extension BrowserWindowController: NSMenuDelegate {
  func captureWorkspace(name: String) -> WorkspaceSnapshot {
    WorkspaceSnapshot(name: name, panes: panes.map(\.saved), dualPane: dualPane,
      splitVertical: paneSplit.splitView.isVertical, inspectorVisible: !inspectorItem.isCollapsed,
      sidebarVisible: !rootSplit.splitViewItems[0].isCollapsed, activePane: activeIndex)
  }
  func restoreWorkspace(_ snapshot: WorkspaceSnapshot) {
    guard !busy else { NSSound.beep(); return }
    do { try snapshot.validate() } catch { showError(error); return }
    previousWorkspace = captureWorkspace(name: "直前の配置")
    restoringWorkspace = true
    for (pane, saved) in zip(panes, snapshot.panes) { pane.applySaved(saved) }
    dualPane = snapshot.dualPane
    setSplitOrientation(vertical: snapshot.splitVertical)
    paneSplit.splitViewItems[1].isCollapsed = !dualPane
    rootSplit.splitViewItems[1].minimumThickness = dualPane && snapshot.splitVertical ? 650 : 330
    rootSplit.splitViewItems[0].isCollapsed = !snapshot.sidebarVisible
    inspectorItem.isCollapsed = !snapshot.inspectorVisible
    activate(panes[snapshot.activePane])
    window?.makeFirstResponder(activePane.fileView)
    restoringWorkspace = false
    saveState()
    status("ワークスペース「\(snapshot.name)」を開きました")
  }
  @objc func saveWorkspace(_ sender: Any?) {
    guard !busy, let input = prompt("現在の状態をワークスペースに保存", value: "写真整理") else { return }
    let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
    do {
      let snapshot = captureWorkspace(name: name)
      try snapshot.validate()
      guard !(StateStore.shared.state.workspaces ?? []).contains(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else {
        throw WorkspaceError.duplicateName
      }
      StateStore.shared.state.workspaces = (StateStore.shared.state.workspaces ?? []) + [snapshot]
      saveState()
      status("ワークスペース「\(name)」を保存しました")
    } catch { showError(error) }
  }
  private func workspace(for sender: NSMenuItem) -> WorkspaceSnapshot? {
    guard let id = sender.representedObject as? String else { return nil }
    return StateStore.shared.state.workspaces?.first { $0.id.uuidString == id }
  }
  @objc func openWorkspace(_ sender: NSMenuItem) {
    if let saved = workspace(for: sender) { restoreWorkspace(saved) }
  }
  @objc func restorePreviousWorkspace(_ sender: Any?) {
    if let previousWorkspace { restoreWorkspace(previousWorkspace) }
  }
  @objc func renameWorkspace(_ sender: NSMenuItem) {
    guard !busy, var saved = workspace(for: sender),
          let input = prompt("ワークスペース名を変更", value: saved.name) else { return }
    saved.name = input.trimmingCharacters(in: .whitespacesAndNewlines)
    do {
      try saved.validate()
      guard !(StateStore.shared.state.workspaces ?? []).contains(where: {
        $0.id != saved.id && $0.name.localizedCaseInsensitiveCompare(saved.name) == .orderedSame
      }) else { throw WorkspaceError.duplicateName }
      if let i = StateStore.shared.state.workspaces?.firstIndex(where: { $0.id == saved.id }) {
        StateStore.shared.state.workspaces?[i] = saved
        saveState()
        status("ワークスペース名を「\(saved.name)」に変更しました")
      }
    } catch { showError(error) }
  }
  @objc func deleteWorkspace(_ sender: NSMenuItem) {
    guard !busy, let saved = workspace(for: sender),
          confirm("「\(saved.name)」の保存設定を削除しますか？", "フォルダとファイルは変更されません。", button: "保存設定を削除") else { return }
    StateStore.shared.state.workspaces?.removeAll { $0.id == saved.id }
    saveState()
    status("ワークスペースの保存設定を削除しました")
  }
  func menuNeedsUpdate(_ menu: NSMenu) {
    guard menu === workspaceMenu else { return }
    menu.removeAllItems()
    func add(_ title: String, _ action: Selector, key: String = "", id: UUID? = nil, to targetMenu: NSMenu? = nil) {
      let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
      item.target = self
      item.keyEquivalentModifierMask = [.command, .shift]
      item.representedObject = id?.uuidString
      (targetMenu ?? menu).addItem(item)
    }
    add("現在の状態を保存…", #selector(saveWorkspace(_:)), key: "s")
    add("直前の配置に戻す", #selector(restorePreviousWorkspace(_:)))
    menu.addItem(.separator())
    let saved = StateStore.shared.state.workspaces ?? []
    if saved.isEmpty {
      let empty = NSMenuItem(title: "保存したワークスペースはありません", action: nil, keyEquivalent: "")
      menu.addItem(empty)
    }
    for snapshot in saved { add(snapshot.name, #selector(openWorkspace(_:)), id: snapshot.id) }
    if !saved.isEmpty {
      menu.addItem(.separator())
      for (title, action) in [("名前を変更", #selector(renameWorkspace(_:))), ("保存設定を削除", #selector(deleteWorkspace(_:)))] {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let sub = NSMenu(title: title)
        item.submenu = sub
        menu.addItem(item)
        for snapshot in saved { add(snapshot.name, action, id: snapshot.id, to: sub) }
      }
    }
  }
}
