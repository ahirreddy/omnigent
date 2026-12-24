import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

// MARK: - Shared Line & Pair Views

typealias PatchPair = PatchPairView
typealias MacPatchLineView = PatchLineView
typealias MobilePatchLineView = PatchLineView

final class PatchPairView: NativeLayoutView {
  let left = PatchLineView(frame: .zero)
  let right = PatchLineView(frame: .zero)
  private let divider = NativeRule(.vertical)
  private var rightToLeft = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(left)
    addSubview(right)
    addSubview(divider)
  }

  func show(
    _ leftCell: SplitCell?, _ rightCell: SplitCell?, scheme: InterfaceScheme, rightToLeft: Bool,
    highlight: SplitHighlight? = nil
  ) {
    self.rightToLeft = rightToLeft
    left.show(
      .side(leftCell), highlight: highlight?.side == .old ? highlight?.range : nil,
      scheme: scheme, rightToLeft: rightToLeft)
    right.show(
      .side(rightCell), highlight: highlight?.side == .new ? highlight?.range : nil,
      scheme: scheme, rightToLeft: rightToLeft)
    requestLayout()
  }

  override func arrange(in rect: CGRect) {
    let middle = floor(rect.width / 2)
    let first = CGRect(x: 0, y: 0, width: middle, height: rect.height)
    let second = CGRect(
      x: middle + 1, y: 0, width: max(0, rect.width - middle - 1), height: rect.height)
    left.place(in: rightToLeft ? second : first)
    right.place(in: rightToLeft ? first : second)
    divider.place(x: middle, y: 0, width: 1, height: rect.height)
  }
}

/// A patch line draws its gutter beside selectable text and an optional review target.
final class PatchLineView: NativeLayoutView {
  private var line: PatchLineFace?
  private var highlight: Range<Int>?
  private var scheme: InterfaceScheme?
  private var rightToLeft = false
  private var bodyFont: NativeFont?
  private var gutterFont = NativeFont.monospaced(size: 11)
  private var codeWidth: CGFloat = 0
  private var background = NativeColor.clear
  private var gutterBackground = NativeColor.clear

  #if os(macOS)
    let code: NSTextField = PatchSourceField(labelWithString: "")
    private var endMark: NativeIcon?
    private var reviewButton: PatchReviewButton?
    private var review: PatchLineReview? { reviewButton?.review }
  #else
    weak var selection: MobilePatchSelection?
    private(set) var editor: UITextView?
    private var source = NSAttributedString(string: "")
    private var review: PatchLineReview?
    private var reviewButton: UIButton?
    private lazy var sourceElement = SourceElement(accessibilityContainer: self)
    private static let endMark = NativeImage.symbol("return", pointSize: 10, tint: .systemRed)
  #endif

  var measuredSourceWidth: CGFloat {
    max(0, codeWidth - 4) + (line?.missingNewline == true ? 16 : 0)
  }

  var naturalWidth: CGFloat { (line?.codeOffset ?? 0) + measuredSourceWidth + 20 }

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      code.isSelectable = true
      code.maximumNumberOfLines = 1
      code.lineBreakMode = .byTruncatingTail
      addSubview(code)
    #else
      isOpaque = false
      isAccessibilityElement = false
      contentMode = .redraw
    #endif
  }

  func updateReview(_ next: PatchLineReview?) {
    #if os(macOS)
      let old = review
      if let next {
        let button =
          reviewButton ?? PatchReviewButton(title: "", target: self, action: #selector(chooseLine))
        if reviewButton == nil {
          button.isTransparent = true
          button.isBordered = false
          button.toolTip = "Comment on this line; Shift-click to choose a range"
          addSubview(button)
          reviewButton = button
        }
        button.review = next
        button.setAccessibilityLabel(next.label)
      } else {
        reviewButton?.removeFromSuperview()
        reviewButton = nil
      }
      if old?.gutter != next?.gutter { requestLayout() }
      if old?.selected != next?.selected || old?.gutter != next?.gutter { setNeedsRedraw() }
    #else
      review = next
      if let next {
        let button = reviewButton ?? makeReviewButton()
        button.accessibilityLabel = next.label
        button.accessibilityHint = "Comment on this line"
        button.backgroundColor = next.selected ? tintColor.withAlphaComponent(0.18) : .clear
      } else if let button = reviewButton {
        button.removeFromSuperview()
        reviewButton = nil
      }
      requestLayout()
    #endif
  }

  private var reviewRect: CGRect {
    let width = review?.gutter ?? 0
    return CGRect(
      x: rightToLeft ? bounds.width - width : 0, y: 0, width: width, height: bounds.height)
  }

  private var codeFrame: CGRect {
    guard let line, let font = bodyFont else { return .zero }
    let height = ceil(font.lineHeight) + 2
    return CGRect(
      x: rightToLeft ? 0 : line.codeOffset, y: floor((bounds.height - height) / 2),
      width: max(0, bounds.width - line.codeOffset), height: height)
  }

  func show(
    _ line: PatchLineFace, highlight: Range<Int>?, scheme: InterfaceScheme, rightToLeft: Bool
  ) {
    let codeFont = CodeTypography.shared.nativeFont(size: 12)
    let gutter = CodeTypography.shared.nativeFont(size: 11)
    guard
      self.line != line || self.highlight != highlight || self.scheme != scheme
        || self.rightToLeft != rightToLeft || bodyFont != codeFont || gutterFont != gutter
    else { return }
    #if os(iOS)
      if self.line != line { endSelection() }
    #endif
    self.line = line
    self.scheme = scheme
    self.highlight = highlight
    self.rightToLeft = rightToLeft
    bodyFont = codeFont
    gutterFont = gutter
    gutterBackground = WorkspaceTheme.gutterBackground(scheme)
    background = WorkspaceTheme.lineBackground(line.kind, scheme)
    let attributed = line.attributedSource(highlight: highlight, font: codeFont, scheme: scheme)
    codeWidth = ceil(attributed.size().width) + 4
    #if os(macOS)
      code.font = codeFont
      code.attributedStringValue = attributed
      code.setAccessibilityElement(line.kind != nil)
      code.alignment = rightToLeft ? .right : .left
      updateEndMark(visible: line.missingNewline)
    #else
      backgroundColor = background
      let styled = NSMutableAttributedString(attributedString: attributed)
      let paragraph = NSMutableParagraphStyle()
      paragraph.lineBreakMode = .byTruncatingTail
      paragraph.alignment = rightToLeft ? .right : .left
      styled.addAttribute(
        .paragraphStyle, value: paragraph, range: NSRange(location: 0, length: attributed.length))
      source = styled
      if let editor {
        let range = editor.selectedRange
        editor.attributedText = source
        editor.selectedRange = range
      }
      sourceElement.accessibilityLabel = source.string
      sourceElement.accessibilityValue = line.missingNewline ? "No newline at end of file" : nil
    #endif
    requestLayout()
    setNeedsRedraw()
  }

  override func arrange(in rect: CGRect) {
    reviewButton?.place(in: reviewRect)
    #if os(macOS)
      guard let line, bodyFont != nil else { return }
      code.place(in: codeFrame)
      if line.missingNewline {
        let start = line.codeOffset + codeWidth + 4
        endMark?.place(
          x: rightToLeft ? rect.width - start - 10 : start, y: floor(rect.midY - 5), width: 10,
          height: 10)
      }
    #else
      editor?.place(in: codeFrame)
      sourceElement.accessibilityFrameInContainerSpace = codeFrame
      var elements: [NSObject] = []
      if let reviewButton { elements.append(reviewButton) }
      if let editor {
        elements.append(editor)
      } else if line?.kind != nil {
        elements.append(sourceElement)
      }
      accessibilityElements = elements
    #endif
  }

  #if os(macOS)
    override func hitTest(_ point: NSPoint) -> NSView? {
      let hit = super.hitTest(point)
      return hit === self ? nil : hit
    }

    @objc private func chooseLine() {
      review?.choose(extend: NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false)
    }

    private func updateEndMark(visible: Bool) {
      if visible, endMark == nil {
        let mark = NativeIcon(symbol: "return", tintColor: .systemRed)
        mark.setToolTip("No newline at end of file")
        addSubview(mark)
        endMark = mark
      }
      endMark?.isHidden = !visible
    }

    override func draw(_ dirtyRect: NSRect) {
      guard let line else { return }
      background.setFill()
      dirtyRect.fill()
      gutterBackground.setFill()
      line.gutterRect(in: bounds, rightToLeft: rightToLeft).fill()
      if let bodyFont {
        line.drawGutter(in: bounds, rightToLeft: rightToLeft, body: bodyFont, gutter: gutterFont)
        if review?.selected == true {
          NativeColor.controlAccent.withAlphaComponent(0.18).setFill()
          reviewRect.fill()
        }
      }
    }
  #else
    private func makeReviewButton() -> UIButton {
      let button = UIButton(type: .custom)
      button.addAction(
        UIAction { [weak self] _ in self?.review?.choose() }, for: .primaryActionTriggered)
      addSubview(button)
      reviewButton = button
      return button
    }

    override func draw(_ rect: CGRect) {
      guard let line, let font = bodyFont else { return }
      gutterBackground.setFill()
      UIRectFill(line.gutterRect(in: bounds, rightToLeft: rightToLeft))
      line.drawGutter(in: bounds, rightToLeft: rightToLeft, body: font, gutter: gutterFont)
      if editor == nil { source.draw(in: codeFrame) }
      if line.missingNewline {
        let start = line.codeOffset + codeWidth + 4
        Self.endMark?.draw(
          in: CGRect(
            x: rightToLeft ? bounds.width - start - 10 : start, y: floor(bounds.midY - 5),
            width: 10, height: 10))
      }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
      if event?.type == .touches, codeFrame.contains(point), line?.kind != nil, editor == nil {
        _ = beginSelection()
      }
      return super.hitTest(point, with: event)
    }

    fileprivate func beginSelection() -> UITextView {
      if let editor { return editor }
      selection?.focus(self)
      let view = MobileCodeSelection.editor(
        in: codeFrame, source: source, lineBreakMode: .byTruncatingTail)
      addSubview(view)
      editor = view
      requestLayout()
      setNeedsRedraw()
      return view
    }

    func endSelection() {
      guard let editor else { return }
      editor.removeFromSuperview()
      self.editor = nil
      requestLayout()
      setNeedsRedraw()
    }

    private final class SourceElement: UIAccessibilityElement {
      override func accessibilityActivate() -> Bool {
        guard let row = accessibilityContainer as? PatchLineView else { return false }
        let editor = row.beginSelection()
        editor.becomeFirstResponder()
        editor.selectAll(nil)
        unsafe UIAccessibility.post(notification: .layoutChanged, argument: editor)
        return true
      }

      override var accessibilityTraits: UIAccessibilityTraits {
        get { .staticText }
        set {}
      }
    }
  #endif
}

/// Shared state and projection updates for both single-file diff containers.
private struct PatchBodyState {
  struct Update {
    let layoutChanged: Bool
    let styleChanged: Bool
    let previousCurrent: Int?
    let splitSwitched: Bool
    let diffChanged: Bool
    let navigated: Bool
    let fontChanged: Bool
    let directionChanged: Bool
  }

  private(set) var diff: FileDiff?
  private(set) var projection = FileDiffRows()
  private(set) var split = false
  private(set) var compact = false
  private(set) var current: Int?
  private(set) var navigation = 0
  private(set) var scheme = InterfaceScheme.light
  private(set) var rightToLeft = false
  private(set) var font: NativeFont?
  private(set) var sourceWidth: CGFloat = 0

  var rows: [PatchRow] { projection.rows }
  var headers: [Int: Int] { projection.headers }

  mutating func update(_ body: FileDiffBody, scheme: InterfaceScheme, rightToLeft: Bool) -> Update {
    let nextFont = CodeTypography.shared.nativeFont(size: 12)
    let diffChanged = diff != body.diff
    let splitSwitched = !diffChanged && split != body.split
    let layoutChanged = diffChanged || split != body.split
    let nextCompact = DiffGutter.isCompact(body.width)
    let fontChanged = font != nextFont
    let directionChanged = self.rightToLeft != rightToLeft
    let styleChanged =
      self.scheme != scheme || directionChanged || compact != nextCompact || fontChanged
    let previousCurrent = current
    let navigated = navigation != body.navigation
    current = body.current
    navigation = body.navigation
    self.scheme = scheme
    self.rightToLeft = rightToLeft
    compact = nextCompact
    if layoutChanged {
      diff = body.diff
      split = body.split
      projection = FileDiffRows(body.diff, split: split)
    }
    if !split, layoutChanged || fontChanged { sourceWidth = projection.widestLine(font: nextFont) }
    font = nextFont
    return Update(
      layoutChanged: layoutChanged, styleChanged: styleChanged, previousCurrent: previousCurrent,
      splitSwitched: splitSwitched, diffChanged: diffChanged, navigated: navigated,
      fontChanged: fontChanged, directionChanged: directionChanged)
  }

  func documentWidth(viewport: CGFloat) -> CGFloat {
    split
      ? viewport
      : max(viewport, PatchLineFace.unifiedCodeOffset(compact: compact) + sourceWidth + 20)
  }
}

#if os(macOS)
  // MARK: - macOS Body

  final class MacFileDiffScroll: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
    private let table = PatchTable()
    var navigate: ((NSEvent) -> Bool)? {
      didSet { table.navigate = navigate }
    }
    private let column = NSTableColumn(identifier: .init("patch"))
    private var state = PatchBodyState()

    override init(frame: NSRect) {
      super.init(frame: frame)
      drawsBackground = false
      hasVerticalScroller = true
      autohidesScrollers = true
      table.headerView = nil
      table.style = .plain
      table.backgroundColor = .clear
      table.intercellSpacing = .zero
      table.usesAutomaticRowHeights = false
      table.selectionHighlightStyle = .none
      table.rowSizeStyle = .custom
      table.columnAutoresizingStyle = .noColumnAutoresizing
      column.minWidth = 0
      column.maxWidth = .greatestFiniteMagnitude
      column.resizingMask = []
      table.addTableColumn(column)
      table.dataSource = self
      table.delegate = self
      table.setAccessibilityLabel("File changes")
      documentView = table
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(
      _ body: FileDiffBody, scheme: InterfaceScheme, rightToLeft: Bool, animateNavigation: Bool
    ) {
      let top = state.diff == body.diff && state.split != body.split ? currentAnchor() : nil
      let update = state.update(body, scheme: scheme, rightToLeft: rightToLeft)
      sizeDocument(viewport: body.width)
      if update.layoutChanged || update.styleChanged {
        table.rowHeight = WorkspaceTheme.lineHeight
        table.reloadData()
      } else if update.previousCurrent != state.current {
        for index in [update.previousCurrent, state.current].compactMap({ $0 }) {
          if let row = state.headers[index],
            let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? PatchHeaderView
          {
            cell.isCurrent = state.current == index
          }
        }
      }
      if update.navigated, let current = state.current, let row = state.headers[current] {
        scrollToRow(row, offset: 0, animated: animateNavigation)
      } else if let top, let row = state.rows.firstIndex(where: { $0.contains(top.anchor) }) {
        scrollToRow(row, offset: top.offset, animated: false)
      }
    }

    private func sizeDocument(viewport width: CGFloat) {
      hasHorizontalScroller = !state.split
      let viewport = max(
        1, width - (scrollerStyle == .legacy ? verticalScroller?.frame.width ?? 0 : 0))
      let documentWidth = state.documentWidth(viewport: viewport)
      if column.width != documentWidth {
        column.width = documentWidth
        table.setFrameSize(CGSize(width: documentWidth, height: table.frame.height))
      }
    }

    private func currentAnchor() -> (anchor: PatchRow.Anchor, offset: CGFloat)? {
      let visible = table.rows(in: documentVisibleRect)
      guard visible.length > 0, state.rows.indices.contains(visible.location),
        let anchor = state.rows[visible.location].anchor
      else { return nil }
      return (anchor, documentVisibleRect.minY - table.rect(ofRow: visible.location).minY)
    }

    private func scrollToRow(_ row: Int, offset: CGFloat, animated: Bool) {
      let bounds = contentView.bounds
      let point = CGPoint(x: state.split ? 0 : bounds.minX, y: table.rect(ofRow: row).minY + offset)
      let origin = contentView.constrainBoundsRect(CGRect(origin: point, size: bounds.size)).origin
      if animated && origin != bounds.origin {
        NSAnimationContext.runAnimationGroup { context in
          context.duration = 0.15
          contentView.animator().setBoundsOrigin(origin)
        }
      } else {
        contentView.scroll(to: origin)
      }
      reflectScrolledClipView(contentView)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { state.rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
      if state.rows.indices.contains(row), case .header = state.rows[row] {
        return max(22, WorkspaceTheme.lineHeight)
      }
      return WorkspaceTheme.lineHeight
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
      guard state.rows.indices.contains(row) else { return nil }
      switch state.rows[row] {
      case .header(let index, let title):
        let identifier = NSUserInterfaceItemIdentifier("hunk")
        let cell =
          table.makeView(withIdentifier: identifier, owner: nil) as? PatchHeaderView
          ?? PatchHeaderView(frame: .zero)
        cell.identifier = identifier
        cell.show(
          title, current: state.current == index, scheme: state.scheme,
          rightToLeft: state.rightToLeft)
        return cell
      case .line(let line):
        let identifier = NSUserInterfaceItemIdentifier("source")
        let cell =
          table.makeView(withIdentifier: identifier, owner: nil) as? PatchLineView
          ?? PatchLineView(frame: .zero)
        cell.identifier = identifier
        cell.show(
          .unified(line, compact: state.compact), highlight: nil, scheme: state.scheme,
          rightToLeft: state.rightToLeft)
        return cell
      case .pair(let left, let right):
        let identifier = NSUserInterfaceItemIdentifier("pair")
        let cell =
          table.makeView(withIdentifier: identifier, owner: nil) as? PatchPairView
          ?? PatchPairView(frame: .zero)
        cell.identifier = identifier
        cell.show(left, right, scheme: state.scheme, rightToLeft: state.rightToLeft)
        return cell
      }
    }
  }

  private final class PatchTable: NSTableView {
    var navigate: ((NSEvent) -> Bool)?

    override func keyDown(with event: NSEvent) {
      if navigate?(event) != true { super.keyDown(with: event) }
    }

    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?)
      -> Bool
    {
      if let text = responder as? NSTextField, text.isSelectable { return true }
      return super.validateProposedFirstResponder(responder, for: event)
    }
  }

  /// A review click can outlive the row under the pointer while the table scrolls or updates.
  private final class PatchReviewButton: NSButton {
    var review: PatchLineReview?
    private var pressedAnchor: DiffLineAnchor?

    override func mouseDown(with event: NSEvent) {
      pressedAnchor = isEnabled ? review?.anchor : nil
    }

    override func mouseUp(with event: NSEvent) {
      defer { pressedAnchor = nil }
      guard isEnabled, let review, pressedAnchor == review.anchor,
        bounds.contains(convert(event.locationInWindow, from: nil))
      else { return }
      review.choose(extend: event.modifierFlags.contains(.shift))
    }
  }

  /// A plain click navigates the diff. A drag or word selection keeps the field editor for copying.
  private final class PatchSourceField: NSTextField {
    override func mouseDown(with event: NSEvent) {
      super.mouseDown(with: event)
      guard let scroll = enclosingScrollView as? MacFileDiffScroll,
        let editor = currentEditor(), editor.selectedRange.length == 0
      else { return }
      unsafe window?.makeFirstResponder(scroll.documentView)
    }
  }
#endif

#if os(iOS)
  // MARK: - iOS Body

  final class MobilePatchSelection {
    weak var active: PatchLineView?

    func focus(_ row: PatchLineView) {
      if active !== row { active?.endSelection() }
      active = row
    }
  }

  final class MobileFileDiffCollection: UICollectionView, UICollectionViewDataSource {
    private let geometry = MobileSourceLayout()
    private let selection = MobilePatchSelection()
    private var state = PatchBodyState()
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
      configureAccessibility(id: "workspace.diff.body", label: String(localized: "File changes"))
    }
    required init?(coder: NSCoder) { nil }

    func show(_ body: FileDiffBody, scheme: InterfaceScheme, rtl: Bool, animated: Bool) {
      guard body.width > 0 else { return }
      let anchor = state.diff == body.diff && state.split != body.split ? topAnchor() : nil
      let update = state.update(body, scheme: scheme, rightToLeft: rtl)
      if update.layoutChanged || update.fontChanged { updateHeights() }
      let idealWidth = state.documentWidth(viewport: body.width)
      if geometry.documentWidth != idealWidth || update.layoutChanged {
        geometry.documentWidth = idealWidth
        geometry.invalidateLayout()
      }
      updateVisibleRows(
        reshaped: update.layoutChanged, styled: update.styleChanged,
        previous: update.previousCurrent)
      if update.navigated, let current = state.current, let index = state.headers[current] {
        pendingOrigin = nil
        layoutIfNeeded()
        let top = min(geometry.rowEdges[index], max(0, contentSize.height - bounds.height))
        setContentOffset(CGPoint(x: contentOffset.x, y: top), animated: animated)
      } else if update.layoutChanged || update.directionChanged {
        let top =
          anchor.flatMap { anchor in
            state.rows.firstIndex { $0.contains(anchor.line) }.map {
              geometry.rowEdges[$0] + anchor.offset
            }
          } ?? (update.diffChanged ? 0 : bounds.minY)
        pendingOrigin = (body.width, top)
        setNeedsLayout()
      }
    }

    private func updateVisibleRows(reshaped: Bool, styled: Bool, previous: Int?) {
      if reshaped {
        reloadData()
      } else if styled {
        for index in indexPathsForVisibleItems {
          if let cell = cellForItem(at: index) { configure(cell, at: index) }
        }
      } else if previous != state.current {
        for hunk in [previous, state.current].compactMap({ $0 }) {
          guard let row = state.headers[hunk] else { continue }
          let index = IndexPath(item: row, section: 0)
          if let cell = cellForItem(at: index) { configure(cell, at: index) }
        }
      }
    }

    private func updateHeights() {
      let line = WorkspaceTheme.lineHeight
      var edges: [CGFloat] = [0]
      edges.reserveCapacity(state.rows.count + 1)
      var bottom: CGFloat = 0
      for row in state.rows {
        if case .header = row { bottom += max(22, line) } else { bottom += line }
        edges.append(bottom)
      }
      geometry.rowEdges = edges
      geometry.invalidateLayout()
    }

    private func topAnchor() -> (line: PatchRow.Anchor, offset: CGFloat)? {
      let point = CGPoint(x: max(0, bounds.midX), y: max(0, bounds.minY + 0.1))
      guard let item = indexPathForItem(at: point)?.item, state.rows.indices.contains(item),
        let line = state.rows[item].anchor
      else { return nil }
      return (line, bounds.minY - geometry.rowEdges[item])
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      guard let pendingOrigin, abs(pendingOrigin.width - bounds.width) < 1 else { return }
      self.pendingOrigin = nil
      let top = min(max(0, pendingOrigin.top), max(0, contentSize.height - bounds.height))
      let leading = state.rightToLeft && !state.split ? max(0, contentSize.width - bounds.width) : 0
      setContentOffset(CGPoint(x: leading, y: top), animated: false)
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int)
      -> Int
    {
      state.rows.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt index: IndexPath)
      -> UICollectionViewCell
    {
      let identifier: String
      switch state.rows[index.item] {
      case .header: identifier = "hunk"
      case .pair: identifier = "pair"
      case .line: identifier = "line"
      }
      let cell = dequeueReusableCell(withReuseIdentifier: identifier, for: index)
      configure(cell, at: index)
      return cell
    }

    private func configure(_ cell: UICollectionViewCell, at index: IndexPath) {
      switch state.rows[index.item] {
      case .header(let index, let text):
        (cell as? MobileDiffHunkCell)?.header.show(
          text, current: state.current == index, scheme: state.scheme,
          rightToLeft: state.rightToLeft)
      case .line(let line):
        (cell as? MobileDiffCodeCell)?.show(
          .unified(line, compact: state.compact), selection: selection, scheme: state.scheme,
          rtl: state.rightToLeft)
      case .pair(let left, let right):
        (cell as? MobileDiffCodeCell)?.showPair(
          left, right, selection: selection, scheme: state.scheme, rtl: state.rightToLeft)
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

    func show(
      _ face: PatchLineFace, selection: MobilePatchSelection, scheme: InterfaceScheme, rtl: Bool,
      highlight: Range<Int>? = nil, review: PatchLineReview? = nil
    ) {
      pair?.isHidden = true
      leading.isHidden = false
      leading.selection = selection
      leading.updateReview(review)
      leading.show(face, highlight: highlight, scheme: scheme, rightToLeft: rtl)
    }

    func showPair(
      _ left: SplitCell?, _ right: SplitCell?, selection: MobilePatchSelection,
      scheme: InterfaceScheme, rtl: Bool, highlight: SplitHighlight? = nil,
      leftReview: PatchLineReview? = nil, rightReview: PatchLineReview? = nil
    ) {
      leading.isHidden = true
      let host = pair ?? {
        let created = PatchPairView(frame: .zero)
        contentView.addSubview(created)
        pair = created
        return created
      }()
      host.isHidden = false
      host.left.selection = selection
      host.right.selection = selection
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
