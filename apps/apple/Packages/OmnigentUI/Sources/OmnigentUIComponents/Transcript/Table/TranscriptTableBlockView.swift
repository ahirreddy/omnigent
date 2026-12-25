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
  var figureContext: NativeViewContext? { get }
  func makeView(in context: NativeViewContext, reusing previous: NativeView?) -> NativeView
}

extension TranscriptFigureContent {
  func makeView(reusing previous: NativeView?) -> NativeView {
    makeView(in: figureContext ?? NativeViewContext(), reusing: previous)
  }
}

extension MarkdownView {
  func reusing(_ previous: NativeView?, in context: NativeViewContext) -> NativeView {
    guard let view = previous as? NativeMarkdownContent else { return makeView(in: context) }
    update(view, in: context)
    return view
  }
}

private struct RequestPresentation: Equatable {
  let values: NativeViewContext
  let code = MessageCodeFont()
  static func == (lhs: Self, rhs: Self) -> Bool {
    let (left, right) = (lhs.values, rhs.values)
    return lhs.code == rhs.code && left.omnigentTheme == right.omnigentTheme
      && left.transcriptAppearance == right.transcriptAppearance && left.typeRamp == right.typeRamp
      && left.dynamicTypeSize == right.dynamicTypeSize && left.isDark == right.isDark
      && left.isRightToLeft == right.isRightToLeft && left.locale == right.locale
      && left.colorSchemeContrast == right.colorSchemeContrast
      && left.layoutWidth == right.layoutWidth && left.hasDeviceHinge == right.hasDeviceHinge
      && left.isEnabled == right.isEnabled && left.decisionIDPrefix == right.decisionIDPrefix
      && left.decisionDrafts === right.decisionDrafts
      && left.decisionSurfaces === right.decisionSurfaces
      && left.transcriptTableViewport === right.transcriptTableViewport
      && left.decisionShortcutCardID == right.decisionShortcutCardID
      && left.decisionShortcutIsLive == right.decisionShortcutIsLive
      && left.decisionCodeLayout == right.decisionCodeLayout
      && (left.answerSessionDirectory != nil) == (right.answerSessionDirectory != nil)
      && (left.openDecisionBrowser != nil) == (right.openDecisionBrowser != nil)
      && left.conversationActions.menuSignature == right.conversationActions.menuSignature
  }
}

private struct AnswerPresentation: Equatable {
  let actions: TranscriptActionSource
  let values: NativeViewContext
  let code = MessageCodeFont()
  init?(_ context: NativeViewContext?) {
    guard let context, let source = context[TranscriptActionSource.self],
      context.pullRequestImageReader == nil
    else { return nil }
    (actions, values) = (source, context)
  }
  static func == (lhs: Self, rhs: Self) -> Bool {
    let (left, right) = (lhs.values, rhs.values)
    #if os(iOS)
      guard left.selectAcrossMessages == right.selectAcrossMessages else { return false }
    #endif
    return lhs.actions == rhs.actions && lhs.code == rhs.code
      && TranscriptTableMetrics(left) == TranscriptTableMetrics(right)
      && left.omnigentTheme == right.omnigentTheme && left.typeRamp == right.typeRamp
      && left.displayScale == right.displayScale && left.isDark == right.isDark
      && left.isRightToLeft == right.isRightToLeft && left.locale == right.locale
      && left.colorSchemeContrast == right.colorSchemeContrast && left.isEnabled == right.isEnabled
      && left.accessibilityVoiceOverEnabled == right.accessibilityVoiceOverEnabled
      && left.markdownBlockIsOpen == right.markdownBlockIsOpen
      && left.accessibilityReduceMotion == right.accessibilityReduceMotion
      && left.accessibilityReduceTransparency == right.accessibilityReduceTransparency
      && left.settingsDefaults === right.settingsDefaults
      && left.transcriptFocus === right.transcriptFocus
      && left.workspaceFileLinks === right.workspaceFileLinks
      && left.copyWithConfirmation == right.copyWithConfirmation
      && left.chatPullRequestScope == right.chatPullRequestScope
  }
}

final class TranscriptPieceSlot: NativeSlot {
  private let observation = NativeObservation()
  private var measured: CGSize?
  private var offeredWidth: CGFloat = 0
  private var revision = 0
  private var pending = false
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
    environment: @escaping @MainActor () -> NativeViewContext?
  ) {
    prepare(width: width, reuse: reuse)
    let render: @MainActor (NativeViewContext?) -> Void = { [weak self] values in
      guard let self else { return }
      let context = values ?? NativeViewContext()
      let column = content as? TranscriptRowColumn ?? TranscriptRowColumn(frame: .zero)
      column.context = context
      switch row.content {
      case .segment(let entry):
        #if os(macOS)
          if case .item(.message(let message)) = entry.segment, !message.isStreaming,
            message.awaitingAgentSince == nil, message.originSessionId == nil,
            entry.decorations[message.id]?.workedFor == nil
          {
            column.content = MessageRowView(
              row: message, decoration: entry.decorations[message.id] ?? MessageDecoration(),
              rowSpacing: Theme.Spacing.row
            ).makeView(in: context)
            column.bottom = 0
            break
          }
        #endif
        column.content =
          switch entry.segment {
          case .item(let item):
            TranscriptItemView(item: item, decorations: entry.decorations).makeView(in: context)
          case .worked(_, _, let items, let isLive):
            WorkedFold(
              items: items, isLive: isLive, duration: entry.duration, decorations: entry.decorations
            ).makeView(in: context)
          }
        column.bottom = Theme.Spacing.row
      case .block(let entry):
        column.content = CLIBlockView(block: entry.block, decorations: entry.decorations).makeView(
          in: context)
        column.bottom = CLIMetrics.blockGap
      case .header(let header):
        (column.content, column.bottom) = (
          TranscriptTableHeaderView(header: header).makeView(in: context), 0
        )
      case .footer(let footer):
        (column.content, column.bottom) = (
          TranscriptTableFooterView(footer: footer).makeView(in: context), 0
        )
      }
      column.setFlash(context.transcriptFocus?.flashedRowID == row.id)
      content = column
    }
    if row.showsPendingRequest {
      observation.bind {
        environment().map { RequestPresentation(values: $0) }
      } update: {
        render($0?.values)
      }
    } else if case .segment(let entry) = row.content,
      case .item(.message(let message)) = entry.segment, message.role == .assistant,
      message.attachments.isEmpty, message.activity == nil
    {
      observeAnswer(environment, render: render)
    } else {
      observation.observe { render(environment()) }
    }
  }
  private func observeAnswer(
    _ environment: @escaping @MainActor () -> NativeViewContext?,
    render: @escaping @MainActor (NativeViewContext?) -> Void
  ) {
    let contentWatch = NativeObservation()
    var previous: AnswerPresentation?
    observation.start {
      let context = environment()
      return (context, AnswerPresentation(context))
    } deliver: { context, presentation in
      if let presentation, presentation == previous { return }
      previous = presentation
      contentWatch.observe { render(context) }
    }
  }
  func show(_ root: some TranscriptTablePieceContent, reuse: Bool = true) {
    prepare(width: root.width, reuse: reuse)
    if let figure = root as? any TranscriptFigureContent, figure.isFigure {
      observeAnswer {
        figure.figureContext
      } render: { [weak self] context in
        guard let self else { return }
        content = figure.makeView(in: context ?? NativeViewContext(), reusing: content)
      }
      return
    }
    observation.observe { [weak self] in if let self { content = root.makeView(reusing: content) } }
  }
  func size(at width: CGFloat? = nil) -> CGSize {
    if let width { offeredWidth = max(0, width) }
    let result = contentSizeThatFits(width: offeredWidth)
    measured = result
    return result
  }
  private func scheduleMeasurement() {
    guard measured != nil, !pending else { return }
    pending = true
    let revision = revision
    Task { @MainActor [weak self] in
      guard let self, revision == self.revision else { return }
      pending = false
      if let previous = measured, size() != previous { sizeChanged?() }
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
    let slot = view ?? TranscriptPieceSlot(frame: .zero)
    if view == nil {
      view = slot
      parent.addSubview(slot)
    }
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
    view?.place(in: CGRect(origin: origin, size: CGSize(width: width, height: height)))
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
    var imageFailure: String?
    var mermaid: MermaidBlockView?
    var isFigure: Bool {
      switch block {
      case .math: true
      case .code(let language, _): CodeHighlighting.fenceName(language) == "mermaid"
      default: false
      }
    }
    var figureContext: NativeViewContext? { environment.values }
    func makeView(in values: NativeViewContext, reusing previous: NativeView?) -> NativeView {
      var context = values
      if let links = context.workspaceFileLinks {
        context.openURL = links.openURLAction(fallback: context.openURL)
      }
      if let imageFailure, case .image(let source, let alt) = block {
        return MarkdownImageView(source: source, alt: alt, failure: imageFailure).makeView(
          in: context)
      }
      if let mermaid { return mermaid.makeView(in: context) }
      if case .table(let table) = block {
        return MarkdownTableBlock(table: table, measurement: gridMeasurement).makeView(
          in: context, reusing: previous)
      }
      if let block {
        return MarkdownBlockView(block: block).makeView(in: context, reusing: previous)
      }
      return NativeSlot(frame: .zero)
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
      CGSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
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
      if case .table(let table) = rootView.block { table } else { nil }
    }
    static func make(environment: TranscriptTableEnvironment) -> TranscriptTableBlockView {
      TranscriptTableBlockView(
        rootView: TranscriptTableBlockRoot(block: nil, width: 0, environment: environment))
    }
    func show(
      _ block: MarkdownBlock, piece: Int, width: CGFloat, mermaid: MermaidBlockView? = nil,
      imageFailure: String? = nil
    ) {
      guard
        imageFailure != rootView.imageFailure || block != rootView.block || width != rootView.width
          || piece != self.piece
          || mermaid?.presentation?.key != rootView.mermaid?.presentation?.key
          || mermaid?.presentation?.showsCode != rootView.mermaid?.presentation?.showsCode
      else { return }
      self.piece = piece
      var root = TranscriptTableBlockRoot(
        block: block, width: width, environment: rootView.environment, imageFailure: imageFailure,
        mermaid: mermaid)
      if case .table = block {
        root.gridMeasurement = rootView.gridMeasurement ?? MacMarkdownTable.Measurement()
      }
      present(root)
    }
  }

  class TranscriptTablePanel: NSView {
    enum Surface {
      case card
      case grid
    }
    private let surface: Surface
    private var colors: MessageTableColors?
    init(_ surface: Surface) {
      self.surface = surface
      super.init(frame: .zero)
      wantsLayer = true
    }
    required init?(coder: NSCoder) { nil }
    func apply(_ colors: MessageTableColors) {
      guard self.colors != colors else { return }
      self.colors = colors
      style(layer)
    }
    override func makeBackingLayer() -> CALayer {
      let backing = super.makeBackingLayer()
      style(backing)
      return backing
    }
    private func style(_ layer: CALayer?) {
      guard let colors, let layer else { return }
      (layer.cornerRadius, layer.masksToBounds, layer.borderWidth) = (
        surface == .card ? MessageTextMetrics.tableCardRadius : MessageTextMetrics.tableGridRadius,
        true, 1
      )
      (layer.backgroundColor, layer.borderColor) = (
        (surface == .card ? colors.card : colors.grid).cgColor, colors.border.cgColor
      )
    }
  }

  final class TranscriptTableGridView: TranscriptTablePanel, TranscriptTableBlockSurface {
    private weak var style: TranscriptTableTextStyle?
    let gridContainer = TranscriptTablePanel(.grid)
    let grid = MacMarkdownTable.Scroll(measurement: nil)
    private let controls: MessageTableControlsView
    private var rowID: String?
    private var width: CGFloat = 0
    private(set) var piece = -1
    var markdownTable: MarkdownTable? { controls.table }
    var sizeChanged: (() -> Void)?
    override var isFlipped: Bool { true }
    init(style: TranscriptTableTextStyle) {
      self.style = style
      controls = MessageTableControlsView(
        environment: style.environment, stamp: style.rasterStyle?.tableChrome)
      super.init(.card)
      addSubviews([gridContainer, controls])
      gridContainer.addSubview(grid)
      grid.cells.openURL = { [weak environment = style.environment] in environment?.openLink($0) }
      grid.scrollerStyleChanged = { [weak self] in self?.sizeChanged?() }
    }
    required init?(coder: NSCoder) { nil }
    static func take(style: TranscriptTableTextStyle) -> TranscriptTableGridView {
      guard let grid = style.spareGrid else { return TranscriptTableGridView(style: style) }
      style.spareGrid = nil
      return grid
    }
    static func prepare(
      _ message: TranscriptTableTextMessage, style: TranscriptTableTextStyle, width: CGFloat
    ) -> Bool {
      guard let (piece, table) = message.tableForLookahead, MacMarkdownTable.supports(table) else {
        return false
      }
      let grid = take(style: style)
      let textWidth = message.textWidth(style.metrics(width: width), layoutWidth: style.layoutWidth)
      grid.show(
        .table(table), rowID: message.row.id, piece: piece, width: textWidth, deferFields: true)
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
      guard case .table(let table) = block, let textStyle = style?.style else { return }
      if self.rowID != rowID || self.piece != piece {
        self.rowID = rowID
        if grid.contentView.bounds.minX != 0 {
          grid.contentView.scroll(to: .zero)
          grid.reflectScrolledClipView(grid.contentView)
        }
      }
      (self.piece, self.width) = (piece, width)
      apply(textStyle.tableColors)
      gridContainer.apply(textStyle.tableColors)
      grid.cells.show(table, style: textStyle, deferFields: deferFields)
      controls.table = table
      controls.updateStamp(deferFields ? style?.rasterStyle?.tableChrome : nil)
    }
    func settle() {
      grid.cells.mountFields()
      controls.mountButtons()
    }
    var idealHeight: CGFloat {
      let inset = MessageTextMetrics.small
      let innerWidth = max(0, width - 2 * inset)
      let gridSize = grid.size(fitting: innerWidth)
      let controlsWidth = min(
        innerWidth, MarkdownTableControl.expand.frame(in: .zero, rightToLeft: false).maxX)
      let rtl = style?.environment.values?.layoutDirection == .rightToLeft
      let controlsFrame = NSRect(
        x: rtl ? inset : width - inset - controlsWidth, y: inset, width: controlsWidth,
        height: Theme.Control.target)
      let gridFrame = NSRect(
        origin: NSPoint(x: inset, y: controlsFrame.maxY + inset), size: gridSize)
      if gridContainer.frame != gridFrame { gridContainer.frame = gridFrame }
      if grid.frame != gridContainer.bounds { grid.frame = gridContainer.bounds }
      if controls.frame != controlsFrame { controls.frame = controlsFrame }
      return gridFrame.maxY + inset
    }
  }

  final class TranscriptTableFittedCell: NativeLayoutView, TranscriptTableCell {
    private(set) var shown: TranscriptTableShown?
    private(set) var kind: TranscriptTableCellKind?
    var idealSizeChanged: ((any TranscriptTableCell) -> Void)?
    private let contents = TranscriptPieceSlot(frame: .zero)
    private let environment: TranscriptCollectionRowEnvironment
    private var measured: CGFloat?
    init(environment: TranscriptTableEnvironment) {
      self.environment = TranscriptCollectionRowEnvironment(environment)
      super.init(frame: .zero)
      attachmentDidChange = { [environment = self.environment] in environment.setMounted($0) }
      addSubview(contents)
      contents.sizeChanged = { [weak self] in
        guard let self, let previous = measured else { return }
        let height = contents.size().height
        guard previous != height else { return }
        measured = height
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
      let height = contents.size().height
      measured = height
      return height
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
    private(set) var shown: TranscriptTableShown?
    private(set) var kind: TranscriptTableCellKind?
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
    override func preferredLayoutAttributesFitting(
      _ layoutAttributes: UICollectionViewLayoutAttributes
    ) -> UICollectionViewLayoutAttributes { layoutAttributes }
  }

  final class TranscriptCollectionLayout: UICollectionViewLayout {
    weak var owner: TranscriptCollectionController?
    override var collectionViewContentSize: CGSize {
      guard let owner, let collectionView else { return .zero }
      return CGSize(width: collectionView.bounds.width, height: owner.offsets.contentHeight)
    }
    private var currentItems: Range<Int> {
      guard let collectionView, collectionView.numberOfSections > 0 else { return 0..<0 }
      return 0..<collectionView.numberOfItems(inSection: 0)
    }
    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]
    {
      owner.map { owner in
        owner.offsets.rows(from: rect.minY, to: rect.maxY).clamped(to: currentItems).map {
          attributes(at: $0, owner)
        }
      } ?? []
    }
    override func layoutAttributesForItem(at indexPath: IndexPath)
      -> UICollectionViewLayoutAttributes?
    {
      guard let owner, indexPath.section == 0, indexPath.item < owner.offsets.count,
        currentItems.contains(indexPath.item)
      else { return nil }
      return attributes(at: indexPath.item, owner)
    }
    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
      newBounds.size != collectionView?.bounds.size
    }
    override func targetContentOffset(forProposedContentOffset proposedContentOffset: CGPoint)
      -> CGPoint
    { collectionView?.contentOffset ?? proposedContentOffset }
    private func attributes(at index: Int, _ owner: TranscriptCollectionController)
      -> UICollectionViewLayoutAttributes
    {
      let attributes = UICollectionViewLayoutAttributes(
        forCellWith: IndexPath(item: index, section: 0))
      attributes.frame = owner.frame(ofRow: index)
      return attributes
    }
  }

  final class TranscriptCollectionView: UICollectionView {
    weak var owner: TranscriptCollectionController?
    override func layoutSubviews() {
      let (previous, offset, deadline) = (
        owner?.laidOutOffset ?? bounds.minY, bounds.minY, CACurrentMediaTime() + 0.001
      )
      let resized = owner?.willLayout() ?? false
      super.layoutSubviews()
      if resized, let owner, !owner.isJumpingToEnd { owner.landAtEnd() }
      if !resized, previous != offset, owner?.follow.isUserScrolling == true {
        owner?.prepareNextTable(above: offset < previous, until: deadline)
      }
    }
  }

  extension TranscriptTableHeader {
    var usesNativeCollectionHeader: Bool {
      usesNativeHistoryCell || (isCLI && plan != nil && superseded == nil && empty == nil)
    }
  }

  typealias TranscriptCollectionHostedContent = TranscriptHostedContent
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
      let width = limit.width ?? bounds.width
      return CGSize(width: width, height: measure(width: width, placing: false))
    }
    override func arrange(in rect: CGRect) { _ = measure(width: rect.width, placing: true) }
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
        (indicator.bounds, indicator.center, indicator.transform) = (
          CGRect(x: 0, y: 0, width: base, height: base), CGPoint(x: width / 2, y: side / 2),
          CGAffineTransform(scaleX: side / base, y: side / base)
        )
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

@MainActor @Observable final class TranscriptCollectionRowEnvironment {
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
    guard observingVersion != version else { return }
    observingVersion = version
    withObservationTracking {
      _ = source.values
    } onChange: { [weak self] in
      MainActor.assumeIsolated { if let self, self.isMounted { self.withMutation(keyPath: \.values) {} } }
    }
  }
  func prepare() {
    guard !isMounted, version != source.version else { return }
    version = source.version
    withMutation(keyPath: \.values) {}
  }
}
