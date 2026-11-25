import Foundation

public enum PaneLayout: String, Codable, CaseIterable, Sendable {
  case single, columns, rows, grid
  public var paneCount: Int { self == .single ? 1 : self == .grid ? 4 : 2 }
  public var hasColumns: Bool { self == .columns || self == .grid }
  public var hasRows: Bool { self == .rows || self == .grid }
  public var visibleIndices: Range<Int> { 0..<paneCount }
  public func togglingColumns() -> PaneLayout {
    switch self {
    case .single: .columns
    case .columns: .single
    case .rows: .grid
    case .grid: .rows
    }
  }
  public func togglingRows() -> PaneLayout {
    switch self {
    case .single: .rows
    case .rows: .single
    case .columns: .grid
    case .grid: .columns
    }
  }
  public func partner(of index: Int) -> Int? {
    guard paneCount > 1, visibleIndices.contains(index) else { return nil }
    return index ^ 1
  }
  public func next(after index: Int) -> Int { (max(0, index) + 1) % paneCount }
}
