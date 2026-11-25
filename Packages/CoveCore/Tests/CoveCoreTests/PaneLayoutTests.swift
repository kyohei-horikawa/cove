import Foundation
import Testing
@testable import CoveCore

@Test func independentSplitAxesMakeFourPanesAndKeepPartnersInRange() {
  #expect(PaneLayout.single.togglingColumns() == .columns)
  #expect(PaneLayout.columns.togglingRows() == .grid)
  #expect(PaneLayout.grid.togglingColumns() == .rows)
  #expect(PaneLayout.rows.togglingRows() == .single)
  #expect(PaneLayout.rows.togglingColumns() == .grid)
  #expect(PaneLayout.grid.togglingRows() == .columns)
  #expect(PaneLayout.grid.visibleIndices == 0..<4)
  #expect((0..<4).map { PaneLayout.grid.partner(of: $0) } == [1, 0, 3, 2])
  #expect((0..<4).map { PaneLayout.grid.next(after: $0) } == [1, 2, 3, 0])
  #expect(PaneLayout.single.partner(of: 0) == nil)
  #expect(PaneLayout.columns.partner(of: 3) == nil)
  #expect(PaneLayout.rows.partner(of: -1) == nil)
  #expect(PaneLayout.single.next(after: 0) == 0)
}

@Test func fourPaneWorkspaceRoundTripsAndLegacyTwoPanesRemainValid() throws {
  let panes = (1...4).map { PaneSnapshot(paths: ["/tmp/pane\($0)"], selectedTab: 0, showHidden: false,
    viewMode: $0 == 4 ? "tiles" : "list", visibleColumns: ["name", "size"]) }
  let saved = WorkspaceSnapshot(name: "Four", panes: panes, dualPane: true, splitVertical: true,
    inspectorVisible: false, sidebarVisible: true, activePane: 3, layout: .grid)
  try saved.validate()
  let restored = try JSONDecoder().decode(WorkspaceSnapshot.self, from: JSONEncoder().encode(saved))
  #expect(restored == saved)
  #expect(restored.resolvedLayout == .grid)
  var invalid = saved; invalid.panes.removeLast()
  #expect(throws: WorkspaceError.self) { try invalid.validate() }
  invalid = saved; invalid.activePane = 4
  #expect(throws: WorkspaceError.self) { try invalid.validate() }
  invalid = saved; invalid.layout = .columns
  #expect(throws: WorkspaceError.self) { try invalid.validate() }
  var legacy = saved; legacy.layout = nil; legacy.panes = Array(panes.prefix(2)); legacy.activePane = 1
  let json = try JSONEncoder().encode(legacy)
  let old = try JSONDecoder().decode(WorkspaceSnapshot.self, from: json)
  try old.validate()
  #expect(old.resolvedLayout == .columns)
  legacy.splitVertical = false
  #expect(legacy.resolvedLayout == .rows)
  invalid = saved; invalid.panes = Array(panes.prefix(2))
  #expect(throws: WorkspaceError.self) { try invalid.validate() }
}
