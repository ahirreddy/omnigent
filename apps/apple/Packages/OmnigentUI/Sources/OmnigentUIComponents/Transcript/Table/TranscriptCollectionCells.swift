#if os(macOS) || os(iOS)
  import OmnigentPlatform
  import Observation

  /// Measured rows read a snapshot. On display they subscribe without rebuilding the row.
  @MainActor
  @Observable
  final class TranscriptCollectionRowEnvironment {
    private let source: TranscriptTableEnvironment
    @ObservationIgnored private var isMounted = false
    @ObservationIgnored private var observingVersion: UInt64?
    @ObservationIgnored private var version: UInt64?

    init(_ source: TranscriptTableEnvironment) { self.source = source }

    var values: NativeViewContext? {
      access(keyPath: \.values)
      version = source.version
      return isMounted ? source.values : source.unobservedValues
    }

    func setMounted(_ mounted: Bool) {
      guard isMounted != mounted else { return }
      isMounted = mounted
      guard mounted, let version else { return }
      guard version == source.version else {
        withMutation(keyPath: \.values) {}
        return
      }
      // Bridge the first change after measurement. Subsequent renders read source.values directly.
      guard observingVersion != version else { return }
      observingVersion = version
      withObservationTracking {
        _ = source.values
      } onChange: { [weak self] in
        MainActor.assumeIsolated {
          guard let self, self.isMounted else { return }
          self.withMutation(keyPath: \.values) {}
        }
      }
    }

    func prepare() {
      guard !isMounted, version != source.version else { return }
      version = source.version
      withMutation(keyPath: \.values) {}
    }
  }

#endif

#if os(iOS)
  import UIKit

  @MainActor
  protocol TranscriptCollectionRowView: AnyObject {
    var rowView: UIView { get }
    var shown: TranscriptTableShown? { get }
    var kind: TranscriptTableCellKind? { get }
    /// Shows `row`, unless it shows that version of it at `width` already.
    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat)
    /// The row's height at `width`, laid out now if it has to be.
    func idealHeight(at width: CGFloat) -> CGFloat
    /// The row left the screen: what it can make again when it comes back goes.
    func didLeaveScreen()
  }

  extension TranscriptCollectionRowView {
    var shownID: String? { shown?.id }
  }

  @MainActor
  final class TranscriptCollectionRowHost: TranscriptCollectionRowView {
    let view = TranscriptPieceSlot(frame: .zero)
    private(set) var shown: TranscriptTableShown?
    private(set) var kind: TranscriptTableCellKind?
    var heightChanged: ((TranscriptCollectionRowHost, CGFloat) -> Void)?
    var remeasures = 0
    fileprivate let environment: TranscriptCollectionRowEnvironment
    var rowView: UIView { view }

    init(environment: TranscriptTableEnvironment) {
      self.environment = TranscriptCollectionRowEnvironment(environment)
      view.sizeChanged = { [weak self] in
        guard let self else { return }
        self.heightChanged?(self, self.view.size().height)
      }
    }

    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      environment.prepare()
      let next = TranscriptTableShown(id: row.id, version: version, width: width)
      guard next != shown else { return }
      let reuse = shown?.id == row.id
      shown = next
      kind = .hosted(row.kind)
      remeasures = 0
      view.show(row, width: width, reuse: reuse) { [environment] in environment.values }
    }

    func idealHeight(at width: CGFloat) -> CGFloat {
      environment.prepare()
      #if DEBUG
        FrameMonitor.count("row laid out here")
      #endif
      return view.size(at: width).height
    }

    func didLeaveScreen() {}
  }

  /// A collection cell: it holds the view of the row it shows, which the controller hands it and
  /// takes back when the row leaves the screen. The model sizes it, not Auto Layout.
  final class TranscriptCollectionCell: UICollectionViewCell {
    private(set) var host: (any TranscriptCollectionRowView)?

    override init(frame: CGRect) {
      super.init(frame: frame)
      backgroundColor = .clear
      contentView.backgroundColor = .clear
    }

    required init?(coder: NSCoder) { nil }

    /// Shows `host`'s view, filling the cell.
    func attach(_ host: any TranscriptCollectionRowView) {
      guard host !== self.host else { return }
      _ = detach()
      self.host = host
      (host as? TranscriptCollectionRowHost)?.environment.setMounted(true)
      host.rowView.frame = contentView.bounds
      host.rowView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      contentView.addSubview(host.rowView)
    }

    /// Takes the host out of the cell.
    /// - Returns: The host it held.
    func detach() -> (any TranscriptCollectionRowView)? {
      guard let host else { return nil }
      (host as? TranscriptCollectionRowHost)?.environment.setMounted(false)
      if host.rowView.superview === contentView { host.rowView.removeFromSuperview() }
      self.host = nil
      return host
    }

    override func preferredLayoutAttributesFitting(
      _ layoutAttributes: UICollectionViewLayoutAttributes
    ) -> UICollectionViewLayoutAttributes {
      layoutAttributes
    }
  }

  /// One column of rows at the controller's heights (``TranscriptRowOffsets``). Nothing here sizes
  /// a cell or moves the content: the controller does both, keeping the reader's place.
  final class TranscriptCollectionLayout: UICollectionViewLayout {
    weak var owner: TranscriptCollectionController?

    override var collectionViewContentSize: CGSize {
      guard let owner, let collectionView else { return .zero }
      return CGSize(width: collectionView.bounds.width, height: owner.offsets.contentHeight)
    }

    // During a batch update UIKit can query the new heights before committing the new row count.
    private var currentItems: Range<Int> {
      guard let collectionView, collectionView.numberOfSections > 0 else { return 0..<0 }
      return 0..<collectionView.numberOfItems(inSection: 0)
    }

    override func layoutAttributesForElements(in rect: CGRect)
      -> [UICollectionViewLayoutAttributes]
    {
      guard let owner else { return [] }
      let rows = owner.offsets.rows(from: rect.minY, to: rect.maxY)
      return rows.clamped(to: currentItems).map { attributes(at: $0, owner) }
    }

    override func layoutAttributesForItem(at indexPath: IndexPath)
      -> UICollectionViewLayoutAttributes?
    {
      guard let owner, indexPath.section == 0, indexPath.item < owner.offsets.count,
        currentItems.contains(indexPath.item)
      else {
        return nil
      }
      return attributes(at: indexPath.item, owner)
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
      newBounds.size != collectionView?.bounds.size
    }

    /// The content stays where it is: on a new size UIKit proposes an offset that keeps the
    /// viewport's middle, and the controller keeps the reader's row instead.
    override func targetContentOffset(forProposedContentOffset proposedContentOffset: CGPoint)
      -> CGPoint
    {
      collectionView?.contentOffset ?? proposedContentOffset
    }

    private func attributes(at index: Int, _ owner: TranscriptCollectionController)
      -> UICollectionViewLayoutAttributes
    {
      let attributes = UICollectionViewLayoutAttributes(
        forCellWith: IndexPath(item: index, section: 0))
      attributes.frame = owner.frame(ofRow: index)
      return attributes
    }
  }

  /// The transcript's collection view: before each layout pass, the controller measures the rows
  /// the pass is about to show, and those just beyond in the direction of the scroll, and moves
  /// the content with the reader's row when rows above it change height.
  final class TranscriptCollectionView: UICollectionView {
    weak var owner: TranscriptCollectionController?

    override func layoutSubviews() {
      let previous = owner?.laidOutOffset ?? bounds.minY
      let offset = bounds.minY
      let deadline = CACurrentMediaTime() + 0.001
      let resized = owner?.willLayout() ?? false
      super.layoutSubviews()
      // UIKit can clamp the initial offset using the old height when the decision dock appears.
      if resized, let owner, !owner.isJumpingToEnd { owner.landAtEnd() }
      if !resized, previous != offset, owner?.follow.isUserScrolling == true {
        owner?.prepareNextTable(above: offset < previous, until: deadline)
      }
    }
  }
#endif
