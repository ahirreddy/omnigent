#if os(iOS)
  import SwiftUI
  import UIKit

  /// Two-axis document geometry. A diff supplies row edges for its taller hunk headers.
  final class MobileSourceLayout: UICollectionViewLayout {
    var rowHeight: CGFloat = 17
    var documentWidth: CGFloat = 0
    var inset: CGFloat = 6
    var rowEdges: [CGFloat] = []

    override var collectionViewContentSize: CGSize {
      guard let collectionView else { return .zero }
      return CGSize(
        width: max(collectionView.bounds.width, documentWidth),
        height: 2 * inset
          + (rowEdges.last ?? CGFloat(collectionView.numberOfItems(inSection: 0)) * rowHeight))
    }

    override func layoutAttributesForElements(in rect: CGRect)
      -> [UICollectionViewLayoutAttributes]
    {
      guard let collectionView, !rect.isNull else { return [] }
      let count = collectionView.numberOfItems(inSection: 0)
      if !rowEdges.isEmpty {
        let first = min(count, row(at: rect.minY - inset))
        let last = min(count, row(at: rect.maxY - inset) + 1)
        return (first..<max(first, last)).compactMap {
          layoutAttributesForItem(at: IndexPath(item: $0, section: 0))
        }
      }
      let first = Int(min(CGFloat(count), max(0, floor((rect.minY - inset) / rowHeight))))
      let last = Int(
        min(CGFloat(count), max(CGFloat(first), ceil((rect.maxY - inset) / rowHeight))))
      return (first..<last).compactMap {
        layoutAttributesForItem(at: IndexPath(item: $0, section: 0))
      }
    }

    override func layoutAttributesForItem(at path: IndexPath) -> UICollectionViewLayoutAttributes? {
      guard rowEdges.isEmpty || rowEdges.indices.contains(path.item + 1) else { return nil }
      let item = UICollectionViewLayoutAttributes(forCellWith: path)
      let top = rowEdges.isEmpty ? CGFloat(path.item) * rowHeight : rowEdges[path.item]
      let height = rowEdges.isEmpty ? rowHeight : rowEdges[path.item + 1] - top
      item.frame = CGRect(
        x: 0, y: inset + top, width: collectionViewContentSize.width, height: height)
      return item
    }

    private func row(at ordinate: CGFloat) -> Int {
      var lower = 0
      var upper = rowEdges.count
      while lower < upper {
        let middle = lower + (upper - lower) / 2
        if rowEdges[middle] <= ordinate { lower = middle + 1 } else { upper = middle }
      }
      return max(0, lower - 1)
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
      collectionView?.bounds.size != newBounds.size
    }
  }
#endif
