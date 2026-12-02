#if os(iOS)
  import SwiftUI
  import UIKit

  struct MobileFileDiffBody: UIViewRepresentable {
    let diff: FileDiff
    let split: Bool
    let width: CGFloat
    let current: Int?
    let navigation: Int
    @Environment(\.colorScheme) private var scheme
    @Environment(\.layoutDirection) private var direction
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeUIView(context: Context) -> MobileFileDiffCollection { MobileFileDiffCollection() }
    func updateUIView(_ view: MobileFileDiffCollection, context: Context) {
      view.show(
        self, scheme: scheme, rtl: direction == .rightToLeft,
        animated: WorkspaceTheme.animates && !reduceMotion)
    }
  }

  final class MobileFileDiffCollection: UICollectionView, UICollectionViewDataSource {
    private let geometry = MobileSourceLayout()
    private let selection = MobilePatchSelection()
    private var projection = FileDiffRows()
    private var diff: FileDiff?
    private var split = false
    private var compact = false
    private var current: Int?
    private var navigation = 0
    private var rightToLeft = false
    private var scheme = ColorScheme.light
    private var font: UIFont?
    private var sourceWidth: CGFloat = 0
    private var pendingOrigin: (width: CGFloat, top: CGFloat)?

    init() {
      super.init(frame: .zero, collectionViewLayout: geometry)
      geometry.inset = 0
      backgroundColor = .clear
      contentInsetAdjustmentBehavior = .never
      allowsSelection = false
      allowsFocus = false
      dataSource = self
      register(MobileDiffCodeCell.self, forCellWithReuseIdentifier: "line")
      register(MobileDiffCodeCell.self, forCellWithReuseIdentifier: "pair")
      register(MobileDiffHunkCell.self, forCellWithReuseIdentifier: "hunk")
      accessibilityLabel = String(localized: "File changes")
      accessibilityIdentifier = "workspace.diff.body"
    }
    required init?(coder: NSCoder) { nil }

    func show(_ body: MobileFileDiffBody, scheme: ColorScheme, rtl: Bool, animated: Bool) {
      guard body.width > 0 else { return }
      let directionChanged = rightToLeft != rtl
      let nextFont = CodeTypography.shared.nativeFont(size: 12)
      let differs = diff != body.diff
      let reshaped = differs || split != body.split
      let anchor = !differs && split != body.split ? topAnchor() : nil
      let nextCompact = DiffGutter.isCompact(body.width)
      let styled =
        font != nextFont || compact != nextCompact || self.scheme != scheme || directionChanged
      let previous = current
      current = body.current
      self.scheme = scheme
      rightToLeft = rtl
      compact = nextCompact
      if reshaped {
        diff = body.diff
        split = body.split
        projection = FileDiffRows(body.diff, split: split)
      }
      if reshaped || font != nextFont {
        if !split { sourceWidth = projection.widestLine(font: nextFont) }
        font = nextFont
        updateHeights()
      }
      let idealWidth =
        split
        ? body.width
        : max(body.width, PatchLineFace.unifiedCodeOffset(compact: compact) + sourceWidth + 20)
      if geometry.documentWidth != idealWidth || reshaped {
        geometry.documentWidth = idealWidth
        geometry.invalidateLayout()
      }
      updateVisibleRows(reshaped: reshaped, styled: styled, previous: previous)
      if navigation != body.navigation, let current, let index = projection.headers[current] {
        pendingOrigin = nil
        layoutIfNeeded()
        let top = min(geometry.rowEdges[index], max(0, contentSize.height - bounds.height))
        setContentOffset(CGPoint(x: contentOffset.x, y: top), animated: animated)
      } else if reshaped || directionChanged {
        let top =
          anchor.flatMap { anchor in
            projection.rows.firstIndex { $0.contains(anchor.line) }.map {
              geometry.rowEdges[$0] + anchor.offset
            }
          } ?? (differs ? 0 : bounds.minY)
        pendingOrigin = (body.width, top)
        setNeedsLayout()
      }
      navigation = body.navigation
    }

    private func updateVisibleRows(reshaped: Bool, styled: Bool, previous: Int?) {
      if reshaped {
        reloadData()
      } else if styled {
        for index in indexPathsForVisibleItems {
          if let cell = cellForItem(at: index) { configure(cell, at: index) }
        }
      } else if previous != current {
        for hunk in [previous, current].compactMap({ $0 }) {
          guard let row = projection.headers[hunk] else { continue }
          let index = IndexPath(item: row, section: 0)
          if let cell = cellForItem(at: index) { configure(cell, at: index) }
        }
      }
    }

    private func updateHeights() {
      let line = WorkspaceTheme.lineHeight
      var edges: [CGFloat] = [0]
      edges.reserveCapacity(projection.rows.count + 1)
      var bottom: CGFloat = 0
      for row in projection.rows {
        if case .header = row { bottom += max(22, line) } else { bottom += line }
        edges.append(bottom)
      }
      geometry.rowEdges = edges
      geometry.invalidateLayout()
    }

    private func topAnchor() -> (line: PatchRow.Anchor, offset: CGFloat)? {
      let point = CGPoint(x: max(0, bounds.midX), y: max(0, bounds.minY + 0.1))
      guard let item = indexPathForItem(at: point)?.item, projection.rows.indices.contains(item),
        let line = projection.rows[item].anchor
      else { return nil }
      return (line, bounds.minY - geometry.rowEdges[item])
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      // The header can change height as the columns change. Apply the line anchor in the final viewport.
      guard let pendingOrigin, abs(pendingOrigin.width - bounds.width) < 1 else { return }
      self.pendingOrigin = nil
      let top = min(max(0, pendingOrigin.top), max(0, contentSize.height - bounds.height))
      let leading = rightToLeft && !split ? max(0, contentSize.width - bounds.width) : 0
      setContentOffset(CGPoint(x: leading, y: top), animated: false)
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int)
      -> Int
    {
      projection.rows.count
    }
    func collectionView(_ collectionView: UICollectionView, cellForItemAt index: IndexPath)
      -> UICollectionViewCell
    {
      let identifier: String
      switch projection.rows[index.item] {
      case .header: identifier = "hunk"
      case .pair: identifier = "pair"
      case .line: identifier = "line"
      }
      let cell = dequeueReusableCell(withReuseIdentifier: identifier, for: index)
      configure(cell, at: index)
      return cell
    }
    private func configure(_ cell: UICollectionViewCell, at index: IndexPath) {
      switch projection.rows[index.item] {
      case .header(let index, let text):
        (cell as? MobileDiffHunkCell)?.show(
          text, current: current == index, scheme: scheme, rtl: rightToLeft)
      case .line(let line):
        (cell as? MobileDiffCodeCell)?.show(
          .unified(line, compact: compact), selection: selection, scheme: scheme, rtl: rightToLeft)
      case .pair(let left, let right):
        (cell as? MobileDiffCodeCell)?.showPair(
          left, right, selection: selection, scheme: scheme, rtl: rightToLeft)
      }
    }
  }
#endif
