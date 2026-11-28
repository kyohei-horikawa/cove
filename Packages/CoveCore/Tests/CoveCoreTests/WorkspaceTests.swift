import Foundation
import Testing
@testable import CoveCore

@Test func workspaceRoundTripAndLegacyPane() throws {
  let legacy = Data(#"{"paths":["/tmp"],"selectedTab":0,"showHidden":false}"#.utf8)
  let pane = try JSONDecoder().decode(PaneSnapshot.self, from: legacy)
  #expect(pane.viewMode == nil && pane.kindFilter == nil && pane.rowHeight == nil && pane.visibleColumns == nil)
  var photo = pane
  photo.viewMode = "tiles"; photo.kindFilter = "raw"; photo.tagFilter = TagFilter.untagged.storageValue
  photo.rowHeight = 38
  photo.sortKey = "created"; photo.sortAscending = false
  photo.visibleColumns = ["name", "modified", "created"]
  let workspace = WorkspaceSnapshot(name: "写真整理", panes: [photo, pane], dualPane: true,
    splitVertical: false, inspectorVisible: true, sidebarVisible: false, activePane: 1)
  try workspace.validate()
  #expect(try JSONDecoder().decode(WorkspaceSnapshot.self, from: JSONEncoder().encode(workspace)) == workspace)
  var invalid = workspace
  invalid.panes[0].tagFilter = "bogus"
  #expect(throws: WorkspaceError.self) { try invalid.validate() }
  invalid = workspace
  invalid.panes[0].paths = ["relative/path"]
  #expect(throws: WorkspaceError.self) { try invalid.validate() }
  invalid = workspace; invalid.panes[0].selectedTab = 5
  #expect(throws: WorkspaceError.self) { try invalid.validate() }
  invalid = workspace; invalid.dualPane = false
  #expect(throws: WorkspaceError.self) { try invalid.validate() }
}
