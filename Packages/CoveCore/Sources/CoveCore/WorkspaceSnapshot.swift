import Foundation

/// UI configuration only. Restoring a workspace never changes directory contents.
public struct PaneSnapshot: Codable, Equatable, Sendable {
  public var paths: [String]
  public var selectedTab: Int
  public var showHidden: Bool
  public var viewMode: String?
  public var kindFilter: String?
  public var rowHeight: Double?
  public var sortKey: String?
  public var sortAscending: Bool?
  public var visibleColumns: [String]?
  public var tagFilter: String?
  public init(paths: [String], selectedTab: Int, showHidden: Bool, viewMode: String? = nil,
              kindFilter: String? = nil, rowHeight: Double? = nil, sortKey: String? = nil,
              sortAscending: Bool? = nil, visibleColumns: [String]? = nil, tagFilter: String? = nil) {
    self.paths = paths; self.selectedTab = selectedTab; self.showHidden = showHidden
    self.viewMode = viewMode; self.kindFilter = kindFilter; self.rowHeight = rowHeight
    self.sortKey = sortKey; self.sortAscending = sortAscending; self.visibleColumns = visibleColumns
    self.tagFilter = tagFilter
  }
}

public struct WorkspaceSnapshot: Codable, Equatable, Identifiable, Sendable {
  public var id: UUID
  public var name: String
  public var panes: [PaneSnapshot]
  public var dualPane: Bool
  public var splitVertical: Bool
  public var inspectorVisible: Bool
  public var sidebarVisible: Bool
  public var activePane: Int
  public var layout: PaneLayout?
  public var resolvedLayout: PaneLayout { layout ?? (dualPane ? (splitVertical ? .columns : .rows) : .single) }
  public init(id: UUID = UUID(), name: String, panes: [PaneSnapshot], dualPane: Bool,
              splitVertical: Bool, inspectorVisible: Bool, sidebarVisible: Bool, activePane: Int,
              layout: PaneLayout? = nil) {
    self.id = id; self.name = name; self.panes = panes; self.dualPane = dualPane
    self.splitVertical = splitVertical; self.inspectorVisible = inspectorVisible
    self.sidebarVisible = sidebarVisible; self.activePane = activePane
    self.layout = layout
  }
  public func validate() throws {
    guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.count <= 80,
          [2, 4].contains(panes.count), resolvedLayout.paneCount <= panes.count,
          resolvedLayout.visibleIndices.contains(activePane),
          layout == nil || dualPane == (resolvedLayout != .single) else {
      throw WorkspaceError.invalidConfiguration
    }
    for pane in panes {
      guard !pane.paths.isEmpty, pane.paths.indices.contains(pane.selectedTab),
            pane.paths.allSatisfy({ $0.hasPrefix("/") && !$0.contains("\0") }),
            pane.viewMode.map({ ["list", "tiles"].contains($0) }) ?? true,
            pane.kindFilter.map({ FileKindFilter(rawValue: $0) != nil }) ?? true,
            pane.tagFilter.map({ TagFilter(storageValue: $0) != nil }) ?? true,
            pane.rowHeight.map({ [24.0, 30.0, 38.0].contains($0) }) ?? true,
            pane.sortKey.map({ ["name", "size", "kind", "modified", "created"].contains($0) }) ?? true,
            pane.visibleColumns.map({ columns in
              columns.contains("name") && Set(columns).count == columns.count
                && columns.allSatisfy { ["name", "size", "kind", "modified", "created"].contains($0) }
            }) ?? true else {
        throw WorkspaceError.invalidConfiguration
      }
    }
  }
}
public enum WorkspaceError: LocalizedError {
  case invalidConfiguration, duplicateName
  public var errorDescription: String? {
    switch self {
    case .invalidConfiguration: "ワークスペースの名前または保存設定が正しくありません（名前は1〜80文字）。"
    case .duplicateName: "同じ名前のワークスペースがあります。別の名前を指定してください。"
    }
  }
}
