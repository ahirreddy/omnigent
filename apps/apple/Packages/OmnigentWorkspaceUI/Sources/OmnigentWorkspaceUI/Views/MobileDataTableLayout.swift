#if os(iOS)
  import UIKit

  /// Calculates just the visible cells, in both axes. A compact table has one card per record.
  final class MobileDataTableLayout: UICollectionViewLayout {
    var compact = false
    var columnCount = 1
    var recordHeight: CGFloat = 44
    var headerHeight: CGFloat = 44
    var rightToLeft = false

    private var columns: Int { compact ? 1 : max(1, columnCount) }
    private var heading: CGFloat { compact ? 0 : headerHeight }
    private var rowHeight: CGFloat { max(1, recordHeight) }
    var recordCount = 0
    private var rows: Int { recordCount + 1 }

    func address(_ path: IndexPath) -> (record: Int, column: Int) {
      (path.section == 0 ? -1 : path.item / columns, path.item % columns)
    }

    func index(record: Int, column: Int) -> IndexPath {
      IndexPath(item: record * columns + (compact ? 0 : column), section: 1)
    }

    private var fieldWidth: CGFloat {
      let width = collectionView?.bounds.width ?? 0
      return compact ? width : max(160, floor(width / CGFloat(columns)))
    }

    override var collectionViewContentSize: CGSize {
      CGSize(
        width: max(collectionView?.bounds.width ?? 0, fieldWidth * CGFloat(columns)),
        height: heading + CGFloat(max(0, rows - 1)) * rowHeight)
    }

    override func layoutAttributesForElements(in rect: CGRect)
      -> [UICollectionViewLayoutAttributes]
    {
      guard !rect.isNull, !rect.isEmpty, fieldWidth > 0, rows > 0 else { return [] }
      let start = max(0, Int(floor((rect.minY - heading) / rowHeight))) + 1
      let end = min(rows, max(start, Int(ceil((rect.maxY - heading) / rowHeight)) + 1))
      let first = max(0, Int(floor(rect.minX / fieldWidth)))
      let limit = min(columns, Int(ceil(rect.maxX / fieldWidth)))
      guard first < limit else { return [] }
      var items: [UICollectionViewLayoutAttributes] = []
      for position in first..<limit {
        let column = rightToLeft ? columns - 1 - position : position
        if !compact, let header = layoutAttributesForItem(at: IndexPath(item: column, section: 0)) {
          items.append(header)
        }
        for row in min(start, end)..<end {
          if let item = layoutAttributesForItem(at: index(record: row - 1, column: column)) {
            items.append(item)
          }
        }
      }
      return items
    }

    override func layoutAttributesForItem(at path: IndexPath) -> UICollectionViewLayoutAttributes? {
      let position = address(path)
      let index = rightToLeft ? columns - 1 - position.column : position.column
      let header = path.section == 0
      if header && compact { return nil }
      let origin =
        header
        ? max(0, collectionView?.bounds.minY ?? 0)
        : heading + CGFloat(position.record) * rowHeight
      let attributes = UICollectionViewLayoutAttributes(forCellWith: path)
      attributes.frame = CGRect(
        x: CGFloat(index) * fieldWidth, y: origin, width: fieldWidth,
        height: header ? heading : rowHeight)
      attributes.zIndex = header ? 1 : 0
      return attributes
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
      guard let collectionView else { return true }
      return newBounds.size != collectionView.bounds.size
        || (!compact && newBounds.minY != collectionView.bounds.minY)
    }
  }
#endif
