#if os(iOS)
  import SwiftUI
  import UIKit

  /// A two-axis document with uniform, unwrapped line fragments.
  final class MobileSourceLayout: UICollectionViewLayout {
    var rowHeight: CGFloat = 17
    var documentWidth: CGFloat = 0
    private let inset: CGFloat = 6

    override var collectionViewContentSize: CGSize {
      guard let collectionView else { return .zero }
      return CGSize(
        width: max(collectionView.bounds.width, documentWidth),
        height: 2 * inset + CGFloat(collectionView.numberOfItems(inSection: 0)) * rowHeight)
    }

    override func layoutAttributesForElements(in rect: CGRect)
      -> [UICollectionViewLayoutAttributes]
    {
      guard let collectionView, !rect.isNull else { return [] }
      let count = collectionView.numberOfItems(inSection: 0)
      let first = Int(min(CGFloat(count), max(0, floor((rect.minY - inset) / rowHeight))))
      let last = Int(
        min(CGFloat(count), max(CGFloat(first), ceil((rect.maxY - inset) / rowHeight))))
      return (first..<last).compactMap {
        layoutAttributesForItem(at: IndexPath(item: $0, section: 0))
      }
    }

    override func layoutAttributesForItem(at path: IndexPath) -> UICollectionViewLayoutAttributes? {
      let item = UICollectionViewLayoutAttributes(forCellWith: path)
      item.frame = CGRect(
        x: 0, y: inset + CGFloat(path.item) * rowHeight,
        width: collectionViewContentSize.width, height: rowHeight)
      return item
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
      collectionView?.bounds.size != newBounds.size
    }
  }
#endif
