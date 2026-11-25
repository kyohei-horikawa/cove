import Foundation
import Testing
@testable import Cove

@Test @MainActor func unloadedPaneCanRefreshAndSaveWithoutCreatingItsControls() {
  let saved = SavedPane(paths: ["/tmp/hidden-pane"], selectedTab: 0, showHidden: true,
    viewMode: "tiles", kindFilter: "jpeg", rowHeight: 38,
    sortKey: "created", sortAscending: false, visibleColumns: ["name", "size", "created"])
  let pane = PaneController(number: 3, saved: saved, initial: URL(fileURLWithPath: "/tmp"))
  #expect(!pane.isViewLoaded)
  pane.reload()
  #expect(!pane.isViewLoaded)
  #expect(pane.saved == saved)
}
