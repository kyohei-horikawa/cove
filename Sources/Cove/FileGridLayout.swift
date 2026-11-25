import AppKit

/// Keep FlowLayout's rows and virtualization, but do not justify the gaps across a row.
@MainActor final class LeadingGridLayout: NSCollectionViewFlowLayout {
  static func tileSize(for density: Double) -> NSSize {
    density < 30 ? NSSize(width: 96, height: 132)
      : density > 30 ? NSSize(width: 160, height: 200) : NSSize(width: 120, height: 164)
  }

  override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
    // An item can move into a narrow hit-test rectangle after aligning the row.
    // Ask the superclass for the entire row before testing the adjusted frames.
    let rowRect = NSRect(x: 0, y: rect.minY,
      width: max(collectionView?.bounds.width ?? 0, rect.maxX), height: rect.height)
    return super.layoutAttributesForElements(in: rowRect).map(aligned).filter { $0.frame.intersects(rect) }
  }

  override func layoutAttributesForItem(at indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
    super.layoutAttributesForItem(at: indexPath).map(aligned)
  }

  override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool {
    abs(newBounds.width - (collectionView?.bounds.width ?? newBounds.width)) > 0.5
      || super.shouldInvalidateLayout(forBoundsChange: newBounds)
  }

  private func aligned(_ source: NSCollectionViewLayoutAttributes) -> NSCollectionViewLayoutAttributes {
    guard source.representedElementCategory == .item, let path = source.indexPath else { return source }
    let result = source.copy() as! NSCollectionViewLayoutAttributes
    var column = 0
    var previous = path.item - 1
    // Fixed-size file tiles: inspect only preceding items in this row, never the whole list.
    while previous >= 0 {
      guard let item = super.layoutAttributesForItem(at: IndexPath(item: previous, section: path.section)),
            abs(item.frame.minY - source.frame.minY) < 0.5 else { break }
      column += 1
      previous -= 1
    }
    result.frame.origin.x = sectionInset.left + CGFloat(column) * (source.frame.width + minimumInteritemSpacing)
    return result
  }
}
