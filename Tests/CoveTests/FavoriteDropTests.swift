import AppKit
import Testing
@testable import Cove

@Test @MainActor func favoriteDropReadsFileURLsAndRejectsOtherSidebarTargets() throws {
  let sidebar = SidebarController()
  let folder = URL(fileURLWithPath: "/tmp/cove-drop-test/日本語 space")
  sidebar.rows = [
    .init(title: "Home", symbol: "house", url: URL(fileURLWithPath: "/")),
    .init(title: "Favorites", symbol: "", url: nil, offersFavoriteAddition: true),
    .init(title: "Locations", symbol: "", url: nil),
  ]
  // An isolated pasteboard leaves the user's clipboard untouched.
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  #expect(board.writeObjects([folder as NSURL]))
  func drop(_ row: Int, _ operation: NSTableView.DropOperation, _ mask: NSDragOperation = .copy) -> [URL]? {
    sidebar.favoriteDropURLs(board, sourceOperations: mask, row: row, operation: operation)
  }
  #expect(drop(1, .on) == [folder])
  #expect(drop(2, .above) == [folder])
  #expect(drop(0, .on) == nil)
  #expect(drop(2, .on) == nil)
  #expect(drop(-1, .above) == nil)
  #expect(drop(1, .on, .move) == nil)
  sidebar.rows.insert(.init(title: "Saved", symbol: "star", url: folder), at: 2)
  #expect(drop(2, .on) == [folder])
  #expect(drop(3, .above) == [folder])
  #expect(drop(3, .on) == nil)
  board.clearContents()
  board.setString("/tmp/text-is-not-a-file-url", forType: .string)
  #expect(drop(1, .on) == nil)
}
