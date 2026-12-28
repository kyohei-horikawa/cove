import AppKit
import CoveCore

enum BrowserViewMode: String { case list, tiles }
enum BrowserColumn: String, CaseIterable {
  case name, size, kind, modified, created
  @MainActor var title: String {
    switch self {
    case .name: L("名前")
    case .size: L("容量")
    case .kind: L("種類")
    case .modified: L("更新日時")
    case .created: L("作成日時")
    }
  }
  var width: CGFloat {
    switch self {
    case .name: 190
    case .size: 85
    case .kind: 75
    case .modified, .created: 140
    }
  }
}

typealias SavedPane = PaneSnapshot
struct SavedState: Codable {
  var panes: [SavedPane] = []
  var dualPane = true
  var favorites: [String] = []
  var recent: [String] = []
  var inspectorVisible = true
  var appearance: String?
  var workspaces: [WorkspaceSnapshot]?
  var splitVertical: Bool?
  var sidebarVisible: Bool?
  var activePane: Int?
  var language: String?
  var paneLayout: PaneLayout?
  var fileBrowserBackup: FileBrowserBackup?
  var pinnedOpenWithApps: [String]?
  var defaultAppsByExtension: [String: String]?
  var cardIngest: CardIngestPreferences?
  var calculateFolderSizes: Bool?
  var showsFolderSizes: Bool { calculateFolderSizes ?? true }
  /// Nil keeps the original default: hash-check a copy before publishing it.
  var verifyCopies: Bool?
  var verifiesCopies: Bool { verifyCopies ?? true }
}
@MainActor final class StateStore {
  static let shared = StateStore()
  let directory: URL
  let stateURL: URL
  var state: SavedState
  init() {
    // Keep development UI checks separate from the user's live tabs and workspaces.
    let args = CommandLine.arguments
    let isolated = args.firstIndex(of: "--state-directory").flatMap { index -> URL? in
      guard args.indices.contains(index + 1), args[index + 1].hasPrefix("/") else { return nil }
      return URL(fileURLWithPath: args[index + 1], isDirectory: true)
    }
    directory = isolated ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Cove")
    stateURL = directory.appendingPathComponent("state.json")
    if let data = try? Data(contentsOf: stateURL),
      let saved = try? JSONDecoder().decode(SavedState.self, from: data)
    {
      state = saved
    } else {
      state = SavedState()
    }
  }
  func save() {
    do {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try JSONEncoder().encode(state).write(to: stateURL, options: .atomic)
    } catch { NSLog("Cove state: %@", errorText(error)) }
  }
  func visit(_ url: URL) {
    let path = url.standardizedFileURL.path
    state.recent.removeAll { $0 == path }
    state.recent.insert(path, at: 0)
    state.recent = Array(state.recent.prefix(10))
  }
}
@MainActor func symbolButton(_ symbol: String, _ help: String, target: AnyObject, action: Selector)
  -> NSButton
{
  let button = NSButton(
    image: NSImage(systemSymbolName: symbol, accessibilityDescription: help) ?? NSImage(),
    target: target, action: action)
  button.bezelStyle = .texturedRounded
  button.toolTip = help
  button.setAccessibilityLabel(help)
  return button
}
@MainActor func horizontal(_ views: [NSView], spacing: CGFloat = 6) -> NSStackView {
  let stack = NSStackView(views: views)
  stack.orientation = .horizontal
  stack.distribution = .fill
  stack.alignment = .centerY
  stack.spacing = spacing
  return stack
}
