import CoreGraphics
import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import QuartzCore

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif


@MainActor protocol TranscriptTablePieceContent {
  var width: CGFloat { get }
  func makeView(reusing previous: NativeView?) -> NativeView
}
protocol TranscriptFigureContent: TranscriptTablePieceContent {
  var isFigure: Bool { get }
  var figureContext: TabCtx? { get }
  func makeView(in context: TabCtx, reusing previous: NativeView?) -> NativeView
}
extension TranscriptFigureContent {
  func makeView(reusing previous: NativeView?) -> NativeView {
    makeView(in: figureContext ?? TabCtx(), reusing: previous)
  }
}
struct TranscriptClosureContent: TranscriptFigureContent {
  let width: CGFloat
  let isFigure: Bool
  let context: @MainActor () -> TabCtx?
  let build: @MainActor (TabCtx, NativeView?) -> NativeView
  var figureContext: TabCtx? { context() }
  init(width: CGFloat, env: TranscriptTableEnvironment, build: @escaping @MainActor (TabCtx, NativeView?) -> NativeView) {
    (self.width, isFigure, context, self.build) = (width, false, { env.values }, build)
  }
  init(
    width: CGFloat, figure: Bool = false, rowEnv: TranscriptCollectionRowEnvironment,
    build: @escaping @MainActor (TabCtx, NativeView?) -> NativeView
  ) { (self.width, isFigure, context, self.build) = (width, figure, { rowEnv.values }, build) }
  func makeView(in ctx: TabCtx, reusing prev: NativeView?) -> NativeView { build(ctx, prev) }
}
extension MarkdownView {
  func reusing(_ prev: NativeView?, in ctx: TabCtx) -> NativeView {
    guard let view = prev as? NativeMarkdownContent else { return makeView(in: ctx) }
    update(view, in: ctx)
    return view
  }
}
private struct RequestPresentation: Equatable {
  let values: TabCtx
  let code = MessageCodeFont()
  static func == (lhs: Self, rhs: Self) -> Bool {
    let (aVal, bVal) = (lhs.values, rhs.values)
    return lhs.code == rhs.code && aVal.omnigentTheme == bVal.omnigentTheme
      && aVal.transcriptAppearance == bVal.transcriptAppearance && aVal.typeRamp == bVal.typeRamp
      && aVal.dynamicTypeSize == bVal.dynamicTypeSize && aVal.isDark == bVal.isDark
      && aVal.isRightToLeft == bVal.isRightToLeft && aVal.locale == bVal.locale
      && aVal.colorSchemeContrast == bVal.colorSchemeContrast
      && aVal.layoutWidth == bVal.layoutWidth
      && aVal.hasDeviceHinge == bVal.hasDeviceHinge && aVal.isEnabled == bVal.isEnabled
      && aVal.decisionIDPrefix == bVal.decisionIDPrefix
      && aVal.decisionDrafts === bVal.decisionDrafts
      && aVal.decisionSurfaces === bVal.decisionSurfaces
      && aVal.transcriptTableViewport === bVal.transcriptTableViewport
      && aVal.decisionShortcutCardID == bVal.decisionShortcutCardID
      && aVal.decisionShortcutIsLive == bVal.decisionShortcutIsLive
      && aVal.decisionCodeLayout == bVal.decisionCodeLayout
      && (aVal.answerSessionDirectory != nil) == (bVal.answerSessionDirectory != nil)
      && (aVal.openDecisionBrowser != nil) == (bVal.openDecisionBrowser != nil)
      && aVal.conversationActions.menuSignature == bVal.conversationActions.menuSignature
  }
}
private struct AnswerPresentation: Equatable {
  let actions: TranscriptActionSource
  let values: TabCtx
  let code = MessageCodeFont()
  init?(_ ctx: TabCtx?) {
    guard let ctx, let src = ctx[TranscriptActionSource.self], ctx.pullRequestImageReader == nil
    else { return nil }
    (actions, values) = (src, ctx)
  }
  static func == (lhs: Self, rhs: Self) -> Bool {
    let (aVal, bVal) = (lhs.values, rhs.values)
    #if os(iOS)
      guard aVal.selectAcrossMessages == bVal.selectAcrossMessages else { return false }
    #endif
    return lhs.actions == rhs.actions && lhs.code == rhs.code
      && TranscriptTableMetrics(aVal) == TranscriptTableMetrics(bVal)
      && aVal.omnigentTheme == bVal.omnigentTheme && aVal.typeRamp == bVal.typeRamp
      && aVal.displayScale == bVal.displayScale && aVal.isDark == bVal.isDark
      && aVal.isRightToLeft == bVal.isRightToLeft && aVal.locale == bVal.locale
      && aVal.colorSchemeContrast == bVal.colorSchemeContrast && aVal.isEnabled == bVal.isEnabled
      && aVal.accessibilityVoiceOverEnabled == bVal.accessibilityVoiceOverEnabled
      && aVal.markdownBlockIsOpen == bVal.markdownBlockIsOpen
      && aVal.accessibilityReduceMotion == bVal.accessibilityReduceMotion
      && aVal.accessibilityReduceTransparency == bVal.accessibilityReduceTransparency
      && aVal.settingsDefaults === bVal.settingsDefaults
      && aVal.transcriptFocus === bVal.transcriptFocus
      && aVal.workspaceFileLinks === bVal.workspaceFileLinks
      && aVal.copyWithConfirmation == bVal.copyWithConfirmation
      && aVal.chatPullRequestScope == bVal.chatPullRequestScope
  }
}
final class TranscriptPieceSlot: NativeSlot {
  private let observation = NativeObservation()
  private var (measured, offeredWidth, revision, pending) = (nil as CGSize?, CGFloat(0), 0, false)
  var sizeChanged: (() -> Void)?
  override init(frame: CGRect) {
    super.init(frame: frame)
    sizeDidChange = { [weak self] in self?.scheduleMeasurement() }
  }
  private func prepare(width: CGFloat, reuse: Bool) {
    revision &+= 1
    (pending, measured, offeredWidth) = (false, nil, max(0, width))
    if !reuse { content = nil }
  }
  func show(
    _ row: TranscriptTableRow, width: CGFloat, reuse: Bool,
    environment: @escaping @MainActor () -> TabCtx?
  ) {
    prepare(width: width, reuse: reuse)
    let render: @MainActor (TabCtx?) -> Void = { [weak self] values in
      guard let self else { return }
      let ctx = values ?? TabCtx()
      let col = content as? TranscriptRowColumn ?? TranscriptRowColumn(frame: .zero)
      (col.context, (col.content, col.bottom)) = (ctx, Self.rowContent(row, in: ctx))
      col.setFlash(ctx.transcriptFocus?.flashedRowID == row.id)
      content = col
    }
    if row.showsPendingRequest {
      observation.bind(
        { environment().map(RequestPresentation.init) }, update: { render($0?.values) })
    } else if case .segment(let entry) = row.content, case .item(.message(let msg)) = entry.segment,
      msg.role == .assistant, msg.attachments.isEmpty, msg.activity == nil
    {
      observeAnswer(environment, render: render)
    } else {
      observation.observe { render(environment()) }
    }
  }
  private static func rowContent(_ row: TranscriptTableRow, in ctx: TabCtx) -> (NativeView, CGFloat)
  {
    switch row.content {
    case .segment(let entry):
      #if os(macOS)
        if case .item(.message(let msg)) = entry.segment, !msg.isStreaming,
          msg.awaitingAgentSince == nil, msg.originSessionId == nil,
          entry.decorations[msg.id]?.workedFor == nil
        {
          let dec = entry.decorations[msg.id] ?? MessageDecoration()
          return (
            MessageRowView(row: msg, decoration: dec, rowSpacing: Gap.row).makeView(in: ctx), 0
          )
        }
      #endif
      let view: NativeView =
        switch entry.segment {
        case .item(let item):
          TranscriptItemView(item: item, decorations: entry.decorations).makeView(in: ctx)
        case .worked(_, _, let items, let live):
          WorkedFold(
            items: items, isLive: live, duration: entry.duration, decorations: entry.decorations
          ).makeView(in: ctx)
        }
      return (view, Gap.row)
    case .block(let entry):
      return (
        CLIBlockView(block: entry.block, decorations: entry.decorations).makeView(in: ctx),
        CLIMetrics.blockGap
      )
    case .header(let hdr): return (TranscriptTableHeaderView(header: hdr).makeView(in: ctx), 0)
    case .footer(let ftr): return (TranscriptTableFooterView(footer: ftr).makeView(in: ctx), 0)
    }
  }
  private func observeAnswer(
    _ env: @escaping @MainActor () -> TabCtx?, render: @escaping @MainActor (TabCtx?) -> Void
  ) {
    let watch = NativeObservation()
    var prev: AnswerPresentation?
    observation.start(
      {
        let ctx = env()
        return (ctx, AnswerPresentation(ctx))
      },
      deliver: { ctx, pres in
        if let pres, pres == prev { return }
        prev = pres
        watch.observe { render(ctx) }
      })
  }
  func show(_ root: some TranscriptTablePieceContent, reuse: Bool = true) {
    prepare(width: root.width, reuse: reuse)
    if let fig = root as? any TranscriptFigureContent, fig.isFigure {
      observeAnswer(
        { fig.figureContext },
        render: { [weak self] ctx in
          if let self { content = fig.makeView(in: ctx ?? TabCtx(), reusing: content) }
        })
      return
    }
    observation.observe { [weak self] in if let self { content = root.makeView(reusing: content) } }
  }
  func size(at width: CGFloat? = nil) -> CGSize {
    if let width { offeredWidth = max(0, width) }
    let res = contentSizeThatFits(width: offeredWidth)
    measured = res
    return res
  }
  private func scheduleMeasurement() {
    guard measured != nil, !pending else { return }
    pending = true
    let rev = revision
    Task { @MainActor [weak self] in
      guard let self, rev == self.revision else { return }
      pending = false
      if let prev = measured, size() != prev { sizeChanged?() }
    }
  }
}
@MainActor final class TranscriptHostedContent {
  private(set) var view: TranscriptPieceSlot?
  private(set) var height: CGFloat = 0
  func show(
    _ content: some TranscriptTablePieceContent, in parent: NativeView,
    resized: @escaping () -> Void
  ) {
    let slot = parent.mount(&view) { TranscriptPieceSlot(frame: .zero) }
    slot.show(content)
    height = slot.size().height
    slot.sizeChanged = { [weak self, weak slot] in
      guard let self, let slot, slot === view else { return }
      let next = slot.size().height
      guard next != height else { return }
      height = next
      resized()
    }
  }
  func place(at origin: CGPoint, width: CGFloat) {
    view?.place(in: CGRect(origin: origin, size: cgSize(width, height)))
  }
  func close() {
    view?.sizeChanged = nil
    detachView(&view)
    height = 0
  }
}
#if os(macOS)
  struct TranscriptTableBlockRoot: TranscriptFigureContent {
    var block: MarkdownBlock?
    var width: CGFloat
    let environment: TranscriptTableEnvironment
    var gridMeasurement: MacMarkdownTable.Measurement?
    var mermaid: MermaidBlockView?
    var isFigure: Bool {
      switch block {
      case .math: true
      case .code(let lang, _): CodeHighlighting.fenceName(lang) == "mermaid"
      default: false
      }
    }
    var figureContext: TabCtx? { environment.values }
    func makeView(in values: TabCtx, reusing prev: NativeView?) -> NativeView {
      var ctx = values
      if let links = ctx.workspaceFileLinks {
        ctx.openURL = links.openURLAction(fallback: ctx.openURL)
      }
      if let mermaid { return mermaid.makeView(in: ctx) }
      if case .table(let tbl) = block {
        return MarkdownTableBlock(table: tbl, measurement: gridMeasurement).makeView(
          in: ctx, reusing: prev)
      }
      return block.map { MarkdownBlockView(block: $0).makeView(in: ctx, reusing: prev) }
        ?? NativeSlot(frame: .zero)
    }
  }
  class TranscriptTablePieceView<Root: TranscriptTablePieceContent>: NativeLayoutView {
    var sizeChanged: (() -> Void)?
    private(set) var rootView: Root
    private let contents = TranscriptPieceSlot(frame: .zero)
    init(rootView: Root) {
      self.rootView = rootView
      super.init(frame: .zero)
      addSubview(contents)
      contents.sizeChanged = { [weak self] in self?.sizeChanged?() }
      contents.show(rootView)
    }
    func present(_ root: Root) {
      rootView = root
      contents.show(root)
    }
    override var intrinsicContentSize: CGSize {
      cgSize(NSView.noIntrinsicMetric, NSView.noIntrinsicMetric)
    }
    var idealSize: CGSize { contents.size() }
    var idealHeight: CGFloat { idealSize.height }
  }
  protocol TranscriptTableBlockSurface: NSView {
    var piece: Int { get }
    var markdownTable: MarkdownTable? { get }
    var idealHeight: CGFloat { get }
    var sizeChanged: (() -> Void)? { get set }
  }
  final class TranscriptTableBlockView: TranscriptTablePieceView<TranscriptTableBlockRoot>,
    TranscriptTableBlockSurface
  {
    private(set) var piece = -1
    var markdownTable: MarkdownTable? {
      if case .table(let tbl) = rootView.block { tbl } else { nil }
    }
    static func make(environment: TranscriptTableEnvironment) -> TranscriptTableBlockView {
      .init(rootView: .init(block: nil, width: 0, environment: environment))
    }
    func show(
      _ block: MarkdownBlock, piece: Int, width: CGFloat, mermaid: MermaidBlockView? = nil
    ) {
      let cur = rootView
      guard
        block != cur.block || width != cur.width || piece != self.piece
          || mermaid?.presentation?.key != cur.mermaid?.presentation?.key
          || mermaid?.presentation?.showsCode != cur.mermaid?.presentation?.showsCode
      else { return }
      self.piece = piece
      var root = TranscriptTableBlockRoot(
        block: block, width: width, environment: cur.environment, mermaid: mermaid)
      if case .table = block { root.gridMeasurement = cur.gridMeasurement ?? .init() }
      present(root)
    }
  }
  final class TranscriptTableGridView: TranscriptFlippedView, TranscriptTableBlockSurface {
    private weak var style: TranscriptTableTextStyle?
    let gridContainer = NativeView(frame: .zero)
    let grid = MacMarkdownTable.Scroll(measurement: nil)
    private let controls: MessageTableControlsView
    private var (colors, rowID, width) = (nil as MessageTableColors?, nil as String?, CGFloat(0))
    private(set) var piece = -1
    var markdownTable: MarkdownTable? { controls.table }
    var sizeChanged: (() -> Void)?
    init(style: TranscriptTableTextStyle) {
      self.style = style
      controls = .init(environment: style.environment, stamp: style.rasterStyle?.tableChrome)
      super.init(frame: .zero)
      (clipsToBounds, gridContainer.clipsToBounds) = (true, true)
      addSubviews([gridContainer, controls])
      gridContainer.addSubview(grid)
      grid.cells.openURL = { [weak env = style.environment] in env?.openLink($0) }
      grid.scrollerStyleChanged = { [weak self] in self?.sizeChanged?() }
    }
    required init?(coder: NSCoder) { nil }
    static func take(style: TranscriptTableTextStyle) -> TranscriptTableGridView {
      guard let grid = style.spareGrid else { return TranscriptTableGridView(style: style) }
      style.spareGrid = nil
      return grid
    }
    static func prepare(
      _ msg: TranscriptTableTextMessage, style: TranscriptTableTextStyle, width: CGFloat
    ) -> Bool {
      guard let (piece, tbl) = msg.tableForLookahead, MacMarkdownTable.supports(tbl) else {
        return false
      }
      let grid = take(style: style)
      let textW = msg.textWidth(style.metrics(width: width), layoutWidth: style.layoutWidth)
      grid.show(.table(tbl), rowID: msg.row.id, piece: piece, width: textW, deferFields: true)
      _ = grid.idealHeight
      style.spareGrid = grid
      return true
    }
    func recycle() {
      if let style, style.spareGrid == nil, grid.cells.canRecycle { style.spareGrid = self }
    }
    func show(
      _ block: MarkdownBlock, rowID: String?, piece: Int, width: CGFloat, deferFields: Bool = false
    ) {
      guard case .table(let tbl) = block, let textStyle = style?.style else { return }
      if self.rowID != rowID || self.piece != piece {
        self.rowID = rowID
        if grid.contentView.bounds.minX != 0 {
          grid.contentView.scroll(to: .zero)
          grid.reflectScrolledClipView(grid.contentView)
        }
      }
      (self.piece, self.width) = (piece, width)
      if colors != textStyle.tableColors {
        let pal = textStyle.tableColors
        colors = pal
        setSurface(
          background: pal.card, border: pal.border, borderWidth: 1,
          cornerRadius: MessageTextMetrics.tableCardRadius, continuous: false)
        gridContainer.setSurface(
          background: pal.grid, border: pal.border, borderWidth: 1,
          cornerRadius: MessageTextMetrics.tableGridRadius, continuous: false)
      }
      grid.cells.show(tbl, style: textStyle, deferFields: deferFields)
      controls.table = tbl
      controls.updateStamp(deferFields ? style?.rasterStyle?.tableChrome : nil)
    }
    func settle() {
      grid.cells.mountFields()
      controls.mountButtons()
    }
    var idealHeight: CGFloat {
      let (pad, rtl) = (MessageTextMetrics.small, style?.environment.values?.isRightToLeft ?? false)
      let inner = max(0, width - 2 * pad)
      let ctlW = min(inner, MarkdownTableControl.expand.frame(in: .zero, rightToLeft: false).maxX)
      let ctlRect = cgRect(rtl ? pad : width - pad - ctlW, pad, ctlW, Theme.Control.target)
      let gridRect = CGRect(
        origin: cgPoint(pad, ctlRect.maxY + pad), size: grid.size(fitting: inner))
      gridContainer.place(in: gridRect)
      grid.place(in: gridContainer.bounds)
      controls.place(in: ctlRect)
      return gridRect.maxY + pad
    }
  }
  final class TranscriptTableFittedCell: NativeLayoutView, TranscriptTableCell {
    private(set) var (shown, kind) = (nil as TranscriptTableShown?, nil as TranscriptTableCellKind?)
    var idealSizeChanged: ((any TranscriptTableCell) -> Void)?
    private let contents = TranscriptPieceSlot(frame: .zero)
    private let environment: TranscriptCollectionRowEnvironment
    private var measured: CGFloat?
    init(environment: TranscriptTableEnvironment) {
      self.environment = TranscriptCollectionRowEnvironment(environment)
      super.init(frame: .zero)
      attachmentDidChange = { [env = self.environment] in env.setMounted($0) }
      addSubview(contents)
      contents.sizeChanged = { [weak self] in
        guard let self, let prev = measured else { return }
        let next = contents.size().height
        guard prev != next else { return }
        measured = next
        idealSizeChanged?(self)
      }
    }
    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      environment.prepare()
      let next = TranscriptTableShown(id: row.id, version: version, width: width)
      guard next != shown else { return }
      let reuse = shown?.id == row.id
      (shown, kind, measured) = (next, .hosted(row.kind), nil)
      contents.show(row, width: width, reuse: reuse) { [environment] in environment.values }
    }
    var idealHeight: CGFloat {
      if let measured { return measured }
      let next = contents.size().height
      measured = next
      return next
    }
    func settle() {}
  }
#else
  @MainActor protocol TranscriptCollectionRowView: AnyObject {
    var rowView: UIView { get }
    var shown: TranscriptTableShown? { get }
    var kind: TranscriptTableCellKind? { get }
    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat)
    func idealHeight(at width: CGFloat) -> CGFloat
    func didLeaveScreen()
  }
  extension TranscriptCollectionRowView { var shownID: String? { shown?.id } }
  @MainActor final class TranscriptCollectionRowHost: TranscriptCollectionRowView {
    let view = TranscriptPieceSlot(frame: .zero)
    private(set) var (shown, kind) = (nil as TranscriptTableShown?, nil as TranscriptTableCellKind?)
    var heightChanged: ((TranscriptCollectionRowHost, CGFloat) -> Void)?
    var remeasures = 0
    fileprivate let environment: TranscriptCollectionRowEnvironment
    var rowView: UIView { view }
    init(environment: TranscriptTableEnvironment) {
      self.environment = TranscriptCollectionRowEnvironment(environment)
      view.sizeChanged = { [weak self] in if let self { heightChanged?(self, view.size().height) } }
    }
    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      environment.prepare()
      let next = TranscriptTableShown(id: row.id, version: version, width: width)
      guard next != shown else { return }
      let reuse = shown?.id == row.id
      (shown, kind, remeasures) = (next, .hosted(row.kind), 0)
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
  final class TranscriptCollectionCell: UICollectionViewCell {
    private(set) var host: (any TranscriptCollectionRowView)?
    override init(frame: CGRect) {
      super.init(frame: frame)
      (backgroundColor, contentView.backgroundColor) = (.clear, .clear)
    }
    required init?(coder: NSCoder) { nil }
    func attach(_ host: any TranscriptCollectionRowView) {
      guard host !== self.host else { return }
      _ = detach()
      self.host = host
      (host as? TranscriptCollectionRowHost)?.environment.setMounted(true)
      (host.rowView.frame, host.rowView.autoresizingMask) = (
        contentView.bounds, [.flexibleWidth, .flexibleHeight]
      )
      contentView.addSubview(host.rowView)
    }
    func detach() -> (any TranscriptCollectionRowView)? {
      guard let host else { return nil }
      (host as? TranscriptCollectionRowHost)?.environment.setMounted(false)
      if host.rowView.superview === contentView { host.rowView.removeFromSuperview() }
      self.host = nil
      return host
    }
    override func preferredLayoutAttributesFitting(_ attrs: UICollectionViewLayoutAttributes) -> UICollectionViewLayoutAttributes { attrs }
  }
  final class TranscriptCollectionLayout: UICollectionViewLayout {
    weak var owner: TranscriptCollectionController?
    override var collectionViewContentSize: CGSize {
      guard let owner, let view = collectionView else { return .zero }
      return cgSize(view.bounds.width, owner.offsets.contentHeight)
    }
    private var currentItems: Range<Int> {
      collectionView.flatMap { $0.numberOfSections > 0 ? 0..<$0.numberOfItems(inSection: 0) : nil }
        ?? 0..<0
    }
    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes] {
      owner.map { own in
        own.offsets.rows(from: rect.minY, to: rect.maxY).clamped(to: currentItems)
          .map { attributes(at: $0, own) }
      } ?? []
    }
    override func layoutAttributesForItem(at path: IndexPath) -> UICollectionViewLayoutAttributes? {
      guard let owner, path.section == 0, path.item < owner.offsets.count,
        currentItems.contains(path.item)
      else { return nil }
      return attributes(at: path.item, owner)
    }
    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
      newBounds.size != collectionView?.bounds.size
    }
    override func targetContentOffset(forProposedContentOffset proposed: CGPoint) -> CGPoint {
      collectionView?.contentOffset ?? proposed
    }
    private func attributes(at idx: Int, _ owner: TranscriptCollectionController) -> UICollectionViewLayoutAttributes {
      let attrs = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: idx, section: 0))
      attrs.frame = owner.frame(ofRow: idx)
      return attrs
    }
  }
  final class TranscriptCollectionView: UICollectionView {
    weak var owner: TranscriptCollectionController?
    override func layoutSubviews() {
      let (prev, offset, deadline) = (
        owner?.laidOutOffset ?? bounds.minY, bounds.minY, CACurrentMediaTime() + 0.001
      )
      let resized = owner?.willLayout() ?? false
      super.layoutSubviews()
      if resized, let owner, !owner.isJumpingToEnd { owner.landAtEnd() }
      if !resized, prev != offset, owner?.follow.isUserScrolling == true {
        owner?.prepareNextTable(above: offset < prev, until: deadline)
      }
    }
  }
  extension TranscriptTableHeader {
    var usesNativeCollectionHeader: Bool {
      usesNativeHistoryCell || (isCLI && plan != nil && superseded == nil && empty == nil)
    }
  }
  final class TranscriptCollectionLoadingCaption: NativeLayoutView {
    private let indicator = UIActivityIndicatorView(style: .medium)
    private let label = NativeLabel(EmptyTranscriptView.loadingTitle, secondary: true)
    var category: UIContentSizeCategory { didSet { if category != oldValue { requestLayout() } } }
    init(category: UIContentSizeCategory) {
      self.category = category
      super.init(frame: .zero)
      indicator.hidesWhenStopped = false
      indicator.configureAccessibility(
        id: EmptyTranscriptView.loadingIdentifier, label: EmptyTranscriptView.loadingTitle,
        isElement: true)
      label.configureAccessibility(isElement: false)
      label.align(.center)
      addSubviews([indicator, label])
    }
    required init?(coder: NSCoder) { nil }
    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      let wid = limit.width ?? bounds.width
      return cgSize(wid, measure(width: wid, placing: false))
    }
    override func arrange(in rect: CGRect) { _ = measure(width: rect.width, placing: true) }
    private func measure(width: CGFloat, placing: Bool) -> CGFloat {
      let traits = UITraitCollection(preferredContentSizeCategory: category)
      let base = indicator.intrinsicContentSize.width
      let side = min(
        width, UIFontMetrics(forTextStyle: .body).scaledValue(for: base, compatibleWith: traits))
      let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits)
      if label.font != font { label.font = font }
      let size = label.sizeThatFits(cgSize(width, .greatestFiniteMagnitude))
      let top = side + font.capHeight / 2
      if placing {
        indicator.bounds = cgRect(0, 0, base, base)
        let ratio = side / base
        (indicator.center, indicator.transform) = (
          cgPoint(width / 2, side / 2), CGAffineTransform(scaleX: ratio, y: ratio)
        )
        label.frame = cgRect(0, top, width, size.height)
      }
      return ceil(top + size.height)
    }
    override func didMoveToWindow() {
      super.didMoveToWindow()
      if window == nil { indicator.stopAnimating() } else { indicator.startAnimating() }
    }
  }
#endif
@MainActor @Observable final class TranscriptCollectionRowEnvironment {
  private let source: TranscriptTableEnvironment
  @ObservationIgnored private var isMounted = false
  @ObservationIgnored private var observingVersion: UInt64?
  @ObservationIgnored private var version: UInt64?
  init(_ source: TranscriptTableEnvironment) { self.source = source }
  var values: TabCtx? {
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
    guard observingVersion != version else { return }
    observingVersion = version
    withObservationTracking(
      { _ = source.values },
      onChange: { [weak self] in
        MainActor.assumeIsolated {
          if let self, self.isMounted { self.withMutation(keyPath: \.values) {} }
        }
      })
  }
  func prepare() {
    guard !isMounted, version != source.version else { return }
    version = source.version
    withMutation(keyPath: \.values) {}
  }
}
