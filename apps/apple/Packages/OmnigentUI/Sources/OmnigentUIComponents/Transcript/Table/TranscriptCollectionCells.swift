import CoreGraphics
import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform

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

  // MARK: - TranscriptCollectionHistoryView

  extension TranscriptTableHeader {
    var usesNativeCollectionHeader: Bool {
      usesNativeHistoryCell || (isCLI && plan != nil && superseded == nil && empty == nil)
    }
  }

  /// The history action, progress and inline CLI plan at the top of a collection transcript.
  final class TranscriptCollectionHistoryView: UIView, TranscriptCollectionRowView {
    private typealias History = TranscriptTableHeader.History
    private var hydration: TranscriptCollectionLoadingCaption?
    private let style: TranscriptCollectionTextStyle
    private let loadOlder: () -> Void
    private var history = History.none
    private var styleSerial = -1
    private var height: CGFloat = 0
    private var plan: MobilePlanCardView?
    var sizeChanged: ((TranscriptCollectionHistoryView) -> Void)?
    private(set) var shown: TranscriptTableShown?
    var kind: TranscriptTableCellKind? { .native(.header) }
    var rowView: UIView { self }

    private lazy var button: UIButton = {
      var configuration = UIButton.Configuration.plain()
      configuration.image = UIImage(systemName: History.loadSymbol)
      configuration.imagePadding = Theme.Spacing.small
      configuration.titleLineBreakMode = .byWordWrapping
      configuration.titleAlignment = .center
      let button = UIButton(configuration: configuration)
      button.accessibilityIdentifier = History.loadIdentifier
      button.accessibilityLabel = History.loadTitle
      button.addTarget(self, action: #selector(requestPage), for: .primaryActionTriggered)
      return button
    }()

    private lazy var progress: UIStackView = {
      let stack = UIStackView(arrangedSubviews: [spinner, caption])
      stack.axis = .vertical
      stack.alignment = .center
      stack.spacing = Theme.Spacing.small
      stack.isAccessibilityElement = true
      stack.accessibilityTraits = .staticText
      stack.accessibilityLabel = History.loadingTitle
      stack.accessibilityIdentifier = History.loadingIdentifier
      return stack
    }()

    private lazy var spinner: UIActivityIndicatorView = {
      let indicator = UIActivityIndicatorView(style: .medium)
      // Offscreen measurement reserves the same space as the animating indicator.
      indicator.hidesWhenStopped = false
      return indicator
    }()
    private lazy var caption: UILabel = {
      let label = UILabel()
      label.text = History.loadingTitle
      label.textColor = .secondaryLabel
      label.textAlignment = .center
      label.numberOfLines = 0
      return label
    }()

    init(style: TranscriptCollectionTextStyle, loadOlder: @escaping () -> Void) {
      self.style = style
      self.loadOlder = loadOlder
      super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      guard case .header(let header) = row.content, header.usesNativeCollectionHeader else {
        return
      }
      let next = TranscriptTableShown(id: row.id, version: version, width: width)
      let expanded = header.plan.map {
        style.disclosures.madeChoice(PlanCard.disclosureKey($0)) ?? false
      }
      guard next != shown || styleSerial != style.serial || expanded != plan?.expanded else {
        return
      }
      shown = next
      styleSerial = style.serial
      setHistory(header.history)
      height = TranscriptTableHeaderView.topPadding(isCLI: header.isCLI, hasHinge: style.hasHinge)
      if header.plan == nil {
        plan?.removeFromSuperview()
        plan = nil
      }
      if header.empty == nil {
        hydration?.removeFromSuperview()
        guard history != .none || header.plan != nil else { return }
      }
      let available = header.isCLI ? max(0, width) : style.metrics(width: width).columnWidth
      let category =
        style.environment.values.map { $0.dynamicTypeSize.category }
        ?? traitCollection.preferredContentSizeCategory
      let traits = UITraitCollection(preferredContentSizeCategory: category)
      if header.empty != nil {
        showHydration(width: width, available: available, traits: traits)
        return
      }
      if history != .none {
        showHistory(width: width, available: available, traits: traits, isCLI: header.isCLI)
      }
      if let section = header.plan, let expanded {
        showPlan(section, expanded: expanded, at: height, width: width, traits: traits)
      }
    }

    private func showPlan(
      _ section: EventSection, expanded: Bool, at top: CGFloat, width: CGFloat,
      traits: UITraitCollection
    ) {
      let card = plan ?? MobilePlanCardView(frame: .zero)
      if plan == nil {
        plan = card
        addSubview(card)
      }
      let values = style.environment.unobservedValues ?? NativeViewContext()
      let key = PlanCard.disclosureKey(section)
      card.update(section, expanded: expanded, environment: values) { [weak self, weak card] open in
        guard let self, let card, self.plan === card,
          self.style.environment.unobservedValues?.isEnabled != false
        else { return }
        self.style.disclosures.choice(key).isExpanded = open
        self.style.disclosures.changed()
        self.showPlan(section, expanded: open, at: top, width: width, traits: traits)
        self.sizeChanged?(self)
      }
      let points =
        style.cli?.text.points
        ?? UIFontMetrics(forTextStyle: .body).scaledValue(
          for: CGFloat(values.transcriptAppearance.fontSize), compatibleWith: traits)
      let column = TranscriptTableCLIColumn(
        rowWidth: width, points: points, layoutWidth: style.layoutWidth,
        maxWidth: style.maxWidth, scale: style.scale, hasHinge: style.hasHinge)
      let left =
        style.layoutDirection == .rightToLeft
        ? width - column.leading - column.width : column.leading
      card.frame = CGRect(origin: CGPoint(x: left, y: top), size: card.size(at: column.width))
      height = card.frame.maxY + TranscriptTableHeaderView.rowGap(isCLI: true)
    }

    private func showHistory(
      width: CGFloat, available: CGFloat, traits: UITraitCollection, isCLI: Bool
    ) {
      let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits)
      let view: UIView
      let size: CGSize
      if history == .offersOlder {
        var title = AttributedString(History.loadTitle)
        title.font = font
        button.configuration?.attributedTitle = title
        button.configuration?.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(
          font: font)
        view = button
        let fit = button.sizeThatFits(CGSize(width: available, height: .greatestFiniteMagnitude))
        size = CGSize(
          width: min(available, max(44, ceil(fit.width))), height: max(44, ceil(fit.height)))
      } else {
        caption.font = font
        view = progress
        size = progress.systemLayoutSizeFitting(
          CGSize(width: available, height: UIView.layoutFittingCompressedSize.height),
          withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
      }
      if view.superview == nil { addSubview(view) }
      view.frame = CGRect(
        x: floor((width - size.width) / 2), y: height, width: size.width, height: ceil(size.height))
      height = view.frame.maxY + TranscriptTableHeaderView.rowGap(isCLI: isCLI)
      updateAnimation()
    }

    private func showHydration(width: CGFloat, available: CGFloat, traits: UITraitCollection) {
      let category = traits.preferredContentSizeCategory
      let caption = hydration ?? TranscriptCollectionLoadingCaption(category: category)
      hydration = caption
      caption.category = category
      let size = caption.contentSizeThatFits(width: available).height
      if caption.superview == nil { addSubview(caption) }
      caption.frame = CGRect(
        x: floor((width - available) / 2), y: height + EmptyTranscriptView.loadingPadding,
        width: available, height: size)
      height =
        caption.frame.maxY + EmptyTranscriptView.loadingPadding
        + TranscriptTableHeaderView.rowGap(isCLI: false)
    }

    private func setHistory(_ control: History) {
      guard control != history else { return }
      switch history {
      case .offersOlder: button.removeFromSuperview()
      case .loading:
        spinner.stopAnimating()
        progress.removeFromSuperview()
      case .none: break
      }
      history = control
    }

    @objc private func requestPage() {
      if history == .offersOlder { loadOlder() }
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      updateAnimation()
    }

    private func updateAnimation() {
      guard history == .loading else { return }
      if window == nil { spinner.stopAnimating() } else { spinner.startAnimating() }
    }

    func idealHeight(at width: CGFloat) -> CGFloat { height }
    func didLeaveScreen() {}
  }

  // MARK: - TranscriptCollectionHostedContent

  /// A retained UIKit disclosure body. Late changes belong to the current row only.
  @MainActor
  final class TranscriptCollectionHostedContent {
    private var view: TranscriptPieceSlot?
    private(set) var height: CGFloat = 0

    func show(
      _ content: some TranscriptTablePieceContent, in parent: UIView, resized: @escaping () -> Void
    ) {
      let slot = view ?? TranscriptPieceSlot(frame: .zero)
      if view == nil {
        view = slot
        parent.addSubview(slot)
      }
      slot.show(content)
      height = slot.size().height
      slot.sizeChanged = { [weak self, weak slot] in
        guard let self, let slot, slot === self.view else { return }
        let next = slot.size().height
        guard next != self.height else { return }
        self.height = next
        resized()
      }
    }

    func place(at origin: CGPoint, width: CGFloat) {
      view?.place(in: CGRect(origin: origin, size: CGSize(width: width, height: height)))
    }

    func close() {
      view?.sizeChanged = nil
      view?.removeFromSuperview()
      view = nil
      height = 0
    }
  }

  // MARK: - TranscriptCollectionLoadingCaption

  /// Progress while the selected conversation reads its saved or remote history.
  final class TranscriptCollectionLoadingCaption: NativeLayoutView {
    private let indicator = UIActivityIndicatorView(style: .medium)
    private let label = UILabel()

    var category: UIContentSizeCategory {
      didSet {
        if category != oldValue { requestLayout() }
      }
    }

    init(category: UIContentSizeCategory) {
      self.category = category
      super.init(frame: .zero)
      indicator.hidesWhenStopped = false
      indicator.isAccessibilityElement = true
      indicator.accessibilityLabel = EmptyTranscriptView.loadingTitle
      indicator.accessibilityIdentifier = EmptyTranscriptView.loadingIdentifier
      label.isAccessibilityElement = false
      label.numberOfLines = 0
      label.textAlignment = .center
      label.textColor = .secondaryLabel
      label.text = EmptyTranscriptView.loadingTitle
      addSubview(indicator)
      addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      let width = limit.width ?? bounds.width
      return CGSize(width: width, height: measure(width: width, placing: false))
    }

    override func arrange(in rect: CGRect) {
      _ = measure(width: rect.width, placing: true)
    }

    private func measure(width: CGFloat, placing: Bool) -> CGFloat {
      let traits = UITraitCollection(preferredContentSizeCategory: category)
      let base = indicator.intrinsicContentSize.width
      let side = min(
        width, UIFontMetrics(forTextStyle: .body).scaledValue(for: base, compatibleWith: traits))
      let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits)
      if label.font != font { label.font = font }
      let size = label.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
      let top = side + font.capHeight / 2
      if placing {
        indicator.bounds = CGRect(x: 0, y: 0, width: base, height: base)
        indicator.center = CGPoint(x: width / 2, y: side / 2)
        indicator.transform = CGAffineTransform(scaleX: side / base, y: side / base)
        label.frame = CGRect(x: 0, y: top, width: width, height: size.height)
      }
      return ceil(top + size.height)
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      if window == nil { indicator.stopAnimating() } else { indicator.startAnimating() }
    }
  }
#endif
