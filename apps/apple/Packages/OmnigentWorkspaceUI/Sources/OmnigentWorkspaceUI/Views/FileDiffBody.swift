import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
final class PatchPairView: NativeLayoutView {
  let left = PatchLineView(frame: .zero), right = PatchLineView(frame: .zero)
  private let divider = NativeRule(.vertical)
  private var rightToLeft = false
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubviews([left, right, divider])
  }
  func show(_ leftCell: SplitCell?, _ rightCell: SplitCell?, scheme: InterfaceScheme, rightToLeft: Bool, highlight: SplitHighlight? = nil) {
    self.rightToLeft = rightToLeft
    left.show(.side(leftCell), highlight: highlight?.side == .old ? highlight?.range : nil, scheme: scheme, rightToLeft: rightToLeft)
    right.show(.side(rightCell), highlight: highlight?.side == .new ? highlight?.range : nil, scheme: scheme, rightToLeft: rightToLeft)
    requestLayout()
  }
  override func arrange(in rect: CGRect) {
    let middle = floor(rect.width / 2), first = CGRect(x: 0, y: 0, width: middle, height: rect.height)
    let second = CGRect(x: middle + 1, y: 0, width: max(0, rect.width - middle - 1), height: rect.height)
    left.place(in: rightToLeft ? second : first)
    right.place(in: rightToLeft ? first : second)
    divider.place(x: middle, y: 0, width: 1, height: rect.height)
  }
}
final class PatchLineView: NativeLayoutView {
  private var line: PatchLineFace?, highlight: Range<Int>?, scheme: InterfaceScheme?, bodyFont: NativeFont?
  private var rightToLeft = false, codeWidth: CGFloat = 0
  private var gutterFont = NativeFont.monospaced(size: 11), background = NativeColor.clear, gutterBackground = NativeColor.clear
  var measuredSourceWidth: CGFloat { max(0, codeWidth - 4) + (line?.missingNewline == true ? 16 : 0) }
  var naturalWidth: CGFloat { (line?.codeOffset ?? 0) + measuredSourceWidth + 20 }
  override init(frame: CGRect) {
    super.init(frame: frame)
    setupPlatform()
  }
  private var reviewRect: CGRect {
    let width = currentReview?.gutter ?? 0
    return CGRect(x: rightToLeft ? bounds.width - width : 0, y: 0, width: width, height: bounds.height)
  }
  private var codeFrame: CGRect {
    guard let line, let font = bodyFont else { return .zero }
    let height = ceil(font.lineHeight) + 2
    return CGRect(x: rightToLeft ? 0 : line.codeOffset, y: floor((bounds.height - height) / 2), width: max(0, bounds.width - line.codeOffset), height: height)
  }
  private func endMarkRect(in rect: CGRect, line: PatchLineFace) -> CGRect {
    let start = line.codeOffset + codeWidth + 4
    return CGRect(x: rightToLeft ? rect.width - start - 10 : start, y: floor(rect.midY - 5), width: 10, height: 10)
  }
  func show(_ line: PatchLineFace, highlight: Range<Int>?, scheme: InterfaceScheme, rightToLeft: Bool) {
    let (codeFont, gutter) = (CodeTypography.shared.nativeFont(size: 12), CodeTypography.shared.nativeFont(size: 11))
    guard self.line != line || self.highlight != highlight || self.scheme != scheme || self.rightToLeft != rightToLeft || bodyFont != codeFont || gutterFont != gutter else { return }
    let lineChanged = self.line != line
    (self.line, self.scheme, self.highlight, self.rightToLeft, bodyFont, gutterFont) = (line, scheme, highlight, rightToLeft, codeFont, gutter)
    (gutterBackground, background) = (WorkspaceTheme.gutterBackground(scheme), WorkspaceTheme.lineBackground(line.kind, scheme))
    let attributed = line.attributedSource(highlight: highlight, font: codeFont, scheme: scheme)
    codeWidth = ceil(attributed.size().width) + 4
    applySource(attributed, font: codeFont, line: line, lineChanged: lineChanged)
    requestLayout()
    setNeedsRedraw()
  }
  #if os(macOS)
    let code: NSTextField = PatchSourceField(labelWithString: "")
    private var endMark: NativeIcon?, reviewButton: PatchReviewButton?
    private var currentReview: PatchLineReview? { reviewButton?.review }
    private func setupPlatform() {
      (hitTestBehavior, code.isSelectable, code.maximumNumberOfLines, code.lineBreakMode) = (.passThroughBackground, true, 1, .byTruncatingTail)
      addSubview(code)
    }
    func updateReview(_ next: PatchLineReview?) {
      let old = currentReview
      if let next {
        let button = reuseChild(&reviewButton) {
          let created = PatchReviewButton(title: "", target: self, action: #selector(chooseLine))
          (created.isTransparent, created.isBordered, created.toolTip) = (true, false, "Comment on this line; Shift-click to choose a range")
          return created
        }
        button.review = next
        button.setAccessibilityLabel(next.label)
      } else { installChild(&reviewButton, nil) }
      if old?.gutter != next?.gutter { requestLayout() }
      if old?.selected != next?.selected || old?.gutter != next?.gutter { setNeedsRedraw() }
    }
    private func applySource(_ attributed: NSAttributedString, font: NativeFont, line: PatchLineFace, lineChanged: Bool) {
      (code.font, code.attributedStringValue, code.alignment) = (font, attributed, rightToLeft ? .right : .left)
      code.setAccessibilityElement(line.kind != nil)
      if line.missingNewline, endMark == nil {
        let mark = NativeIcon(symbol: "return", tintColor: .systemRed)
        mark.setToolTip("No newline at end of file")
        installChild(&endMark, mark)
      }
      endMark?.isHidden = !line.missingNewline
    }
    override func arrange(in rect: CGRect) {
      reviewButton?.place(in: reviewRect)
      guard let line, bodyFont != nil else { return }
      code.place(in: codeFrame)
      if line.missingNewline { endMark?.place(in: endMarkRect(in: rect, line: line)) }
    }
    @objc private func chooseLine() { currentReview?.choose(extend: NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false) }
    override func draw(_ dirtyRect: NSRect) {
      guard let line else { return }
      background.setFill()
      dirtyRect.fill()
      gutterBackground.setFill()
      line.gutterRect(in: bounds, rightToLeft: rightToLeft).fill()
      guard let bodyFont else { return }
      line.drawGutter(in: bounds, rightToLeft: rightToLeft, body: bodyFont, gutter: gutterFont)
      if currentReview?.selected == true {
        NativeColor.controlAccent.withAlphaComponent(0.18).setFill()
        reviewRect.fill()
      }
    }
  #else
    weak var selection: MobilePatchSelection?
    private(set) var editor: UITextView?
    private var source = NSAttributedString(string: ""), currentReview: PatchLineReview?, reviewButton: UIButton?
    private lazy var sourceElement = SourceElement(accessibilityContainer: self)
    private static let endMark = NativeImage.symbol("return", pointSize: 10, tint: .systemRed)
    private func setupPlatform() { (isOpaque, isAccessibilityElement, contentMode) = (false, false, .redraw) }
    func updateReview(_ next: PatchLineReview?) {
      currentReview = next
      if let next {
        let button = reuseChild(&reviewButton) {
          let created = UIButton(type: .custom)
          created.addAction(UIAction { [weak self] _ in self?.currentReview?.choose() }, for: .primaryActionTriggered)
          return created
        }
        (button.accessibilityLabel, button.accessibilityHint, button.backgroundColor) = (
          next.label, "Comment on this line", next.selected ? tintColor.withAlphaComponent(0.18) : .clear)
      } else { installChild(&reviewButton, nil) }
      requestLayout()
    }
    private func applySource(_ attributed: NSAttributedString, font: NativeFont, line: PatchLineFace, lineChanged: Bool) {
      if lineChanged { endSelection() }
      backgroundColor = background
      let styled = NSMutableAttributedString(attributedString: attributed), paragraph = NSMutableParagraphStyle()
      (paragraph.lineBreakMode, paragraph.alignment) = (.byTruncatingTail, rightToLeft ? .right : .left)
      styled.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: attributed.length))
      source = styled
      if let editor {
        let range = editor.selectedRange
        (editor.attributedText, editor.selectedRange) = (source, range)
      }
      (sourceElement.accessibilityLabel, sourceElement.accessibilityValue) = (source.string, line.missingNewline ? "No newline at end of file" : nil)
    }
    override func arrange(in rect: CGRect) {
      reviewButton?.place(in: reviewRect)
      editor?.place(in: codeFrame)
      sourceElement.accessibilityFrameInContainerSpace = codeFrame
      accessibilityElements = (reviewButton.map { [$0] } ?? []) + (editor.map { [$0] } ?? (line?.kind != nil ? [sourceElement] : []))
    }
    override func draw(_ rect: CGRect) {
      guard let line, let font = bodyFont else { return }
      gutterBackground.setFill()
      UIRectFill(line.gutterRect(in: bounds, rightToLeft: rightToLeft))
      line.drawGutter(in: bounds, rightToLeft: rightToLeft, body: font, gutter: gutterFont)
      if editor == nil { source.draw(in: codeFrame) }
      if line.missingNewline { Self.endMark?.draw(in: endMarkRect(in: bounds, line: line)) }
    }
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
      if event?.type == .touches, codeFrame.contains(point), line?.kind != nil, editor == nil { _ = beginSelection() }
      return super.hitTest(point, with: event)
    }
    fileprivate func beginSelection() -> UITextView {
      if let editor { return editor }
      selection?.focus(self)
      let view = MobileCodeSelection.editor(in: codeFrame, source: source, lineBreakMode: .byTruncatingTail)
      editor = view
      addSubview(view)
      requestLayout()
      setNeedsRedraw()
      return view
    }
    func endSelection() {
      guard let old = editor else { return }
      editor = nil
      old.removeFromSuperview()
      requestLayout()
      setNeedsRedraw()
    }
    private final class SourceElement: UIAccessibilityElement {
      override var accessibilityTraits: UIAccessibilityTraits { get { .staticText } set {} }
      override func accessibilityActivate() -> Bool {
        guard let row = accessibilityContainer as? PatchLineView else { return false }
        return MobileCodeSelection.activate(row.beginSelection())
      }
    }
  #endif
}
private struct PatchBodyState {
  typealias Change = (layout: Bool, style: Bool, prevCurrent: Int?, diff: Bool, navigated: Bool, font: Bool, dir: Bool)
  private(set) var diff: FileDiff?, current: Int?, font: NativeFont?
  private(set) var projection = FileDiffRows(), scheme = InterfaceScheme.light
  private(set) var split = false, compact = false, rightToLeft = false, navigation = 0, sourceWidth: CGFloat = 0
  var rows: [PatchRow] { projection.rows }
  var headers: [Int: Int] { projection.headers }
  mutating func update(_ body: FileDiffBody, scheme: InterfaceScheme, rightToLeft: Bool) -> Change {
    let nextFont = CodeTypography.shared.nativeFont(size: 12), diffChanged = diff != body.diff
    let layoutChanged = diffChanged || split != body.split, nextCompact = DiffGutter.isCompact(body.width)
    let (fontChanged, directionChanged) = (font != nextFont, self.rightToLeft != rightToLeft)
    let styleChanged = self.scheme != scheme || directionChanged || compact != nextCompact || fontChanged
    let (previousCurrent, navigated) = (current, navigation != body.navigation)
    (current, navigation, self.scheme, self.rightToLeft, compact) = (body.current, body.navigation, scheme, rightToLeft, nextCompact)
    if layoutChanged {
      (diff, split) = (body.diff, body.split)
      projection = FileDiffRows(body.diff, split: split)
    }
    if !split, layoutChanged || fontChanged { sourceWidth = projection.widestLine(font: nextFont) }
    font = nextFont
    return (layoutChanged, styleChanged, previousCurrent, diffChanged, navigated, fontChanged, directionChanged)
  }
  func documentWidth(viewport: CGFloat) -> CGFloat {
    split ? viewport : max(viewport, PatchLineFace.unifiedCodeOffset(compact: compact) + sourceWidth + 20)
  }
}
#if os(macOS)
  typealias PlatformFileDiffScroll = MacFileDiffScroll
  final class DiffPatchTable: NSTableView {
    var navigate: ((NSEvent) -> Bool)?, allowDescendantControls = false
    override func keyDown(with event: NSEvent) { if navigate?(event) != true { super.keyDown(with: event) } }
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
      (allowDescendantControls ? (responder as? NSControl)?.isDescendant(of: self) == true : (responder as? NSTextField)?.isSelectable == true)
        || super.validateProposedFirstResponder(responder, for: event)
    }
  }
  class DiffTableScrollView: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
    let table = DiffPatchTable(), column = NSTableColumn(identifier: .init("patch"))
    init(automaticHeights: Bool, allowDescendantControls: Bool = false) {
      super.init(frame: .zero)
      (table.allowDescendantControls, drawsBackground, hasVerticalScroller, autohidesScrollers, documentView) = (allowDescendantControls, false, true, true, table)
      (table.headerView, table.style, table.backgroundColor, table.intercellSpacing, table.usesAutomaticRowHeights,
        table.selectionHighlightStyle, table.rowSizeStyle, table.columnAutoresizingStyle, column.minWidth, column.maxWidth, column.resizingMask) = (
        nil, .plain, .clear, .zero, automaticHeights, .none, .custom, .noColumnAutoresizing, 0, .greatestFiniteMagnitude, [])
      table.addTableColumn(column)
      (table.dataSource, table.delegate) = (self, self)
      table.setAccessibilityLabel("File changes")
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    func reuse<Cell: NSView>(id: String, make: () -> Cell) -> Cell {
      let identifier = NSUserInterfaceItemIdentifier(id), cell = table.makeView(withIdentifier: identifier, owner: nil) as? Cell ?? make()
      cell.identifier = identifier
      return cell
    }
    func viewportWidth(for width: CGFloat) -> CGFloat { max(1, width - (scrollerStyle == .legacy ? verticalScroller?.frame.width ?? 0 : 0)) }
    func updateWidth(_ width: CGFloat) {
      guard column.width != width else { return }
      column.width = width
      table.setFrameSize(CGSize(width: width, height: table.frame.height))
    }
    func scroll(toY targetY: CGFloat, resetX: Bool, animated: Bool) {
      let clip = contentView.bounds
      let origin = contentView.constrainBoundsRect(CGRect(origin: CGPoint(x: resetX ? 0 : clip.minX, y: targetY), size: clip.size)).origin
      if animated && origin != clip.origin {
        NSAnimationContext.runAnimationGroup {
          $0.duration = 0.15
          contentView.animator().setBoundsOrigin(origin)
        }
      } else { contentView.scroll(to: origin) }
      reflectScrolledClipView(contentView)
    }
    func numberOfRows(in tableView: NSTableView) -> Int { 0 }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }
  }
  final class MacFileDiffScroll: DiffTableScrollView {
    var navigate: ((NSEvent) -> Bool)? { didSet { table.navigate = navigate } }
    private var state = PatchBodyState()
    init() { super.init(automaticHeights: false) }
    func show(_ body: FileDiffBody, scheme: InterfaceScheme, rightToLeft: Bool, animated: Bool) {
      let top = state.diff == body.diff && state.split != body.split ? currentAnchor() : nil
      let change = state.update(body, scheme: scheme, rightToLeft: rightToLeft)
      hasHorizontalScroller = !state.split
      updateWidth(state.documentWidth(viewport: viewportWidth(for: body.width)))
      if change.layout || change.style {
        table.rowHeight = WorkspaceTheme.lineHeight
        table.reloadData()
      } else if change.prevCurrent != state.current {
        for index in [change.prevCurrent, state.current].compactMap(\.self) {
          if let row = state.headers[index], let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? PatchHeaderView { cell.isCurrent = state.current == index }
        }
      }
      if change.navigated, let current = state.current, let row = state.headers[current] {
        scroll(toY: table.rect(ofRow: row).minY, resetX: state.split, animated: animated)
      } else if let top, let row = state.rows.firstIndex(where: { $0.contains(top.anchor) }) {
        scroll(toY: table.rect(ofRow: row).minY + top.offset, resetX: state.split, animated: false)
      }
    }
    private func currentAnchor() -> (anchor: PatchRow.Anchor, offset: CGFloat)? {
      let visible = table.rows(in: documentVisibleRect)
      guard visible.length > 0, state.rows.indices.contains(visible.location), let anchor = state.rows[visible.location].anchor else { return nil }
      return (anchor, documentVisibleRect.minY - table.rect(ofRow: visible.location).minY)
    }
    override func numberOfRows(in tableView: NSTableView) -> Int { state.rows.count }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
      state.rows.indices.contains(row) && state.rows[row].isHeader ? max(22, WorkspaceTheme.lineHeight) : WorkspaceTheme.lineHeight
    }
    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
      guard state.rows.indices.contains(row) else { return nil }
      switch state.rows[row] {
      case .header(let index, let title):
        let cell = reuse(id: "hunk") { PatchHeaderView(frame: .zero) }
        cell.show(title, current: state.current == index, scheme: state.scheme, rightToLeft: state.rightToLeft)
        return cell
      case .line(let line):
        let cell = reuse(id: "source") { PatchLineView(frame: .zero) }
        cell.show(.unified(line, compact: state.compact), highlight: nil, scheme: state.scheme, rightToLeft: state.rightToLeft)
        return cell
      case .pair(let left, let right):
        let cell = reuse(id: "pair") { PatchPairView(frame: .zero) }
        cell.show(left, right, scheme: state.scheme, rightToLeft: state.rightToLeft)
        return cell
      }
    }
  }
  private final class PatchReviewButton: NSButton {
    var review: PatchLineReview?
    private var pressedAnchor: DiffLineAnchor?
    override func mouseDown(with event: NSEvent) { pressedAnchor = isEnabled ? review?.anchor : nil }
    override func mouseUp(with event: NSEvent) {
      defer { pressedAnchor = nil }
      guard isEnabled, let review, pressedAnchor == review.anchor, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
      review.choose(extend: event.modifierFlags.contains(.shift))
    }
  }
  private final class PatchSourceField: NSTextField {
    override func mouseDown(with event: NSEvent) {
      super.mouseDown(with: event)
      guard let scroll = enclosingScrollView as? MacFileDiffScroll, let editor = currentEditor(), editor.selectedRange.length == 0 else { return }
      unsafe window?.makeFirstResponder(scroll.documentView)
    }
  }
#else
  typealias PlatformFileDiffScroll = MobileFileDiffCollection
  final class MobilePatchSelection {
    weak var active: PatchLineView?
    func focus(_ row: PatchLineView) {
      if active !== row { active?.endSelection() }
      active = row
    }
  }
  class DiffCollectionView: UICollectionView, UICollectionViewDataSource, UICollectionViewDelegate {
    let geometry = MobileSourceLayout(), selection = MobilePatchSelection()
    init(id: String? = nil) {
      super.init(frame: .zero, collectionViewLayout: geometry)
      (geometry.inset, backgroundColor, contentInsetAdjustmentBehavior, allowsSelection, allowsFocus, dataSource, delegate) = (0, .clear, .never, false, false, self, self)
      register(MobileDiffCodeCell.self, forCellWithReuseIdentifier: "line")
      register(MobileDiffCodeCell.self, forCellWithReuseIdentifier: "pair")
      register(MobileDiffHunkCell.self, forCellWithReuseIdentifier: "hunk")
      configureAccessibility(id: id, label: String(localized: "File changes"))
    }
    required init?(coder: NSCoder) { nil }
    func setRowEdges(_ heights: [CGFloat]) {
      geometry.rowEdges = prefixSums(heights)
      geometry.invalidateLayout()
    }
    func refreshVisible(_ update: (UICollectionViewCell, IndexPath) -> Void) {
      for index in indexPathsForVisibleItems { if let cell = cellForItem(at: index) { update(cell, index) } }
    }
    func scroll(top: CGFloat, resetLeading: Bool, rightToLeft: Bool, animated: Bool = false) {
      layoutIfNeeded()
      let leading = rightToLeft ? max(0, contentSize.width - bounds.width) : 0
      let origin = CGPoint(x: resetLeading ? leading : contentOffset.x, y: min(max(0, top), max(0, contentSize.height - bounds.height)))
      if contentOffset != origin { setContentOffset(origin, animated: animated) }
    }
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { 0 }
    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell { UICollectionViewCell() }
  }
  final class MobileFileDiffCollection: DiffCollectionView {
    private var state = PatchBodyState(), pendingOrigin: (width: CGFloat, top: CGFloat)?
    init() { super.init(id: "workspace.diff.body") }
    func show(_ body: FileDiffBody, scheme: InterfaceScheme, rightToLeft: Bool, animated: Bool) {
      guard body.width > 0 else { return }
      let anchor = state.diff == body.diff && state.split != body.split ? topAnchor() : nil
      let change = state.update(body, scheme: scheme, rightToLeft: rightToLeft)
      if change.layout || change.font {
        let line = WorkspaceTheme.lineHeight
        setRowEdges(state.rows.map { $0.isHeader ? max(22, line) : line })
      }
      let idealWidth = state.documentWidth(viewport: body.width)
      if geometry.documentWidth != idealWidth || change.layout {
        geometry.documentWidth = idealWidth
        geometry.invalidateLayout()
      }
      if change.layout { reloadData() }
      else if change.style { refreshVisible(configure) }
      else if change.prevCurrent != state.current {
        for hunk in [change.prevCurrent, state.current].compactMap(\.self) {
          if let row = state.headers[hunk], let cell = cellForItem(at: IndexPath(item: row, section: 0)) { configure(cell, at: IndexPath(item: row, section: 0)) }
        }
      }
      if change.navigated, let current = state.current, let index = state.headers[current] {
        pendingOrigin = nil
        scroll(top: geometry.rowEdges[index], resetLeading: false, rightToLeft: false, animated: animated)
      } else if change.layout || change.dir {
        let top = anchor.flatMap { anchor in state.rows.firstIndex { $0.contains(anchor.line) }.map { geometry.rowEdges[$0] + anchor.offset } } ?? (change.diff ? 0 : bounds.minY)
        pendingOrigin = (body.width, top)
        setNeedsLayout()
      }
    }
    private func topAnchor() -> (line: PatchRow.Anchor, offset: CGFloat)? {
      let point = CGPoint(x: max(0, bounds.midX), y: max(0, bounds.minY + 0.1))
      guard let item = indexPathForItem(at: point)?.item, state.rows.indices.contains(item), let line = state.rows[item].anchor else { return nil }
      return (line, bounds.minY - geometry.rowEdges[item])
    }
    override func layoutSubviews() {
      super.layoutSubviews()
      guard let pendingOrigin, abs(pendingOrigin.width - bounds.width) < 1 else { return }
      self.pendingOrigin = nil
      scroll(top: pendingOrigin.top, resetLeading: true, rightToLeft: state.rightToLeft && !state.split)
    }
    override func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { state.rows.count }
    override func collectionView(_ collectionView: UICollectionView, cellForItemAt index: IndexPath) -> UICollectionViewCell {
      let id = switch state.rows[index.item] {
        case .header: "hunk"
        case .pair: "pair"
        case .line: "line"
        }
      let cell = dequeueReusableCell(withReuseIdentifier: id, for: index)
      configure(cell, at: index)
      return cell
    }
    private func configure(_ cell: UICollectionViewCell, at index: IndexPath) {
      switch state.rows[index.item] {
      case .header(let index, let text): (cell as? MobileDiffHunkCell)?.header.show(text, current: state.current == index, scheme: state.scheme, rightToLeft: state.rightToLeft)
      case .line(let line): (cell as? MobileDiffCodeCell)?.show(.unified(line, compact: state.compact), selection: selection, scheme: state.scheme, rtl: state.rightToLeft)
      case .pair(let left, let right): (cell as? MobileDiffCodeCell)?.showPair(left, right, selection: selection, scheme: state.scheme, rtl: state.rightToLeft)
      }
    }
  }
  final class MobileDiffCodeCell: UICollectionViewCell {
    let leading = PatchLineView(frame: .zero)
    private var pair: PatchPairView?
    override init(frame: CGRect) {
      super.init(frame: frame)
      contentView.addSubview(leading)
    }
    required init?(coder: NSCoder) { nil }
    func show(_ face: PatchLineFace, selection: MobilePatchSelection, scheme: InterfaceScheme, rtl: Bool, highlight: Range<Int>? = nil, review: PatchLineReview? = nil) {
      pair?.isHidden = true
      (leading.isHidden, leading.selection) = (false, selection)
      leading.updateReview(review)
      leading.show(face, highlight: highlight, scheme: scheme, rightToLeft: rtl)
    }
    func showPair(_ left: SplitCell?, _ right: SplitCell?, selection: MobilePatchSelection, scheme: InterfaceScheme, rtl: Bool, highlight: SplitHighlight? = nil, leftReview: PatchLineReview? = nil, rightReview: PatchLineReview? = nil) {
      leading.isHidden = true
      let host = contentView.reuseChild(&pair) { PatchPairView(frame: .zero) }
      (host.isHidden, host.left.selection, host.right.selection) = (false, selection, selection)
      host.left.updateReview(leftReview)
      host.right.updateReview(rightReview)
      host.show(left, right, scheme: scheme, rightToLeft: rtl, highlight: highlight)
      setNeedsLayout()
    }
    override func prepareForReuse() {
      super.prepareForReuse()
      leading.endSelection()
      pair?.left.endSelection()
      pair?.right.endSelection()
    }
    override func layoutSubviews() {
      super.layoutSubviews()
      leading.place(in: contentView.bounds)
      pair?.place(in: contentView.bounds)
    }
  }
  final class MobileDiffHunkCell: UICollectionViewCell {
    let header = PatchHeaderView(frame: .zero)
    override init(frame: CGRect) {
      super.init(frame: frame)
      contentView.addSubview(header)
    }
    required init?(coder: NSCoder) { nil }
    override func layoutSubviews() {
      super.layoutSubviews()
      header.place(in: contentView.bounds)
    }
  }
#endif
