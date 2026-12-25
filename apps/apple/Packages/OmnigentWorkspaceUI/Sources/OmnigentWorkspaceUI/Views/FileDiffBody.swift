import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

final class PatchPairView: NativeLayoutView {
  let left = PatchLineView(frame: .zero)
  let right = PatchLineView(frame: .zero)
  private let divider = NativeRule(.vertical)
  private var rightToLeft = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubviews([left, right, divider])
  }

  func show(
    _ leftCell: SplitCell?, _ rightCell: SplitCell?, scheme: InterfaceScheme, rightToLeft: Bool,
    highlight: SplitHighlight? = nil
  ) {
    self.rightToLeft = rightToLeft
    left.show(
      .side(leftCell), highlight: highlight?.side == .old ? highlight?.range : nil, scheme: scheme,
      rightToLeft: rightToLeft)
    right.show(
      .side(rightCell), highlight: highlight?.side == .new ? highlight?.range : nil, scheme: scheme,
      rightToLeft: rightToLeft)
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

  var measuredSourceWidth: CGFloat {
    max(0, codeWidth - 4) + (line?.missingNewline == true ? 16 : 0)
  }
  var naturalWidth: CGFloat { (line?.codeOffset ?? 0) + measuredSourceWidth + 20 }

  override init(frame: CGRect) {
    super.init(frame: frame)
    setupPlatform()
  }

  private var reviewRect: CGRect {
    let width = currentReview?.gutter ?? 0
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

  private func endMarkRect(in rect: CGRect, line: PatchLineFace) -> CGRect {
    let start = line.codeOffset + codeWidth + 4
    return CGRect(
      x: rightToLeft ? rect.width - start - 10 : start, y: floor(rect.midY - 5), width: 10,
      height: 10)
  }

  func show(
    _ line: PatchLineFace, highlight: Range<Int>?, scheme: InterfaceScheme, rightToLeft: Bool
  ) {
    let (codeFont, gutter) = (
      CodeTypography.shared.nativeFont(size: 12), CodeTypography.shared.nativeFont(size: 11)
    )
    guard
      self.line != line || self.highlight != highlight || self.scheme != scheme
        || self.rightToLeft != rightToLeft || bodyFont != codeFont || gutterFont != gutter
    else { return }
    let lineChanged = self.line != line
    (self.line, self.scheme, self.highlight, self.rightToLeft, bodyFont, gutterFont) = (
      line, scheme, highlight, rightToLeft, codeFont, gutter
    )
    gutterBackground = WorkspaceTheme.gutterBackground(scheme)
    background = WorkspaceTheme.lineBackground(line.kind, scheme)
    let attributed = line.attributedSource(highlight: highlight, font: codeFont, scheme: scheme)
    codeWidth = ceil(attributed.size().width) + 4
    applySource(attributed, font: codeFont, line: line, lineChanged: lineChanged)
    requestLayout()
    setNeedsRedraw()
  }

  #if os(macOS)
    let code: NSTextField = PatchSourceField(labelWithString: "")
    private var endMark: NativeIcon?
    private var reviewButton: PatchReviewButton?
    private var currentReview: PatchLineReview? { reviewButton?.review }

    private func setupPlatform() {
      hitTestBehavior = .passThroughBackground
      code.isSelectable = true
      code.maximumNumberOfLines = 1
      code.lineBreakMode = .byTruncatingTail
      addSubview(code)
    }

    func updateReview(_ next: PatchLineReview?) {
      let old = currentReview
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
    }

    private func applySource(
      _ attributed: NSAttributedString, font: NativeFont, line: PatchLineFace, lineChanged: Bool
    ) {
      code.font = font
      code.attributedStringValue = attributed
      code.setAccessibilityElement(line.kind != nil)
      code.alignment = rightToLeft ? .right : .left
      if line.missingNewline, endMark == nil {
        let mark = NativeIcon(symbol: "return", tintColor: .systemRed)
        mark.setToolTip("No newline at end of file")
        addSubview(mark)
        endMark = mark
      }
      endMark?.isHidden = !line.missingNewline
    }

    override func arrange(in rect: CGRect) {
      reviewButton?.place(in: reviewRect)
      guard let line, bodyFont != nil else { return }
      code.place(in: codeFrame)
      if line.missingNewline { endMark?.place(in: endMarkRect(in: rect, line: line)) }
    }

    @objc private func chooseLine() {
      currentReview?.choose(extend: NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false)
    }

    override func draw(_ dirtyRect: NSRect) {
      guard let line else { return }
      background.setFill()
      dirtyRect.fill()
      gutterBackground.setFill()
      line.gutterRect(in: bounds, rightToLeft: rightToLeft).fill()
      if let bodyFont {
        line.drawGutter(in: bounds, rightToLeft: rightToLeft, body: bodyFont, gutter: gutterFont)
        if currentReview?.selected == true {
          NativeColor.controlAccent.withAlphaComponent(0.18).setFill()
          reviewRect.fill()
        }
      }
    }
  #else
    weak var selection: MobilePatchSelection?
    private(set) var editor: UITextView?
    private var source = NSAttributedString(string: "")
    private var currentReview: PatchLineReview?
    private var reviewButton: UIButton?
    private lazy var sourceElement = SourceElement(accessibilityContainer: self)
    private static let endMark = NativeImage.symbol("return", pointSize: 10, tint: .systemRed)

    private func setupPlatform() {
      isOpaque = false
      isAccessibilityElement = false
      contentMode = .redraw
    }

    func updateReview(_ next: PatchLineReview?) {
      currentReview = next
      if let next {
        let button =
          reviewButton
          ?? {
            let created = UIButton(type: .custom)
            created.addAction(
              UIAction { [weak self] _ in self?.currentReview?.choose() },
              for: .primaryActionTriggered)
            addSubview(created)
            reviewButton = created
            return created
          }()
        button.accessibilityLabel = next.label
        button.accessibilityHint = "Comment on this line"
        button.backgroundColor = next.selected ? tintColor.withAlphaComponent(0.18) : .clear
      } else {
        reviewButton?.removeFromSuperview()
        reviewButton = nil
      }
      requestLayout()
    }

    private func applySource(
      _ attributed: NSAttributedString, font: NativeFont, line: PatchLineFace, lineChanged: Bool
    ) {
      if lineChanged { endSelection() }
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
    }

    override func arrange(in rect: CGRect) {
      reviewButton?.place(in: reviewRect)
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
      override var accessibilityTraits: UIAccessibilityTraits {
        get { .staticText }
        set {}
      }
      override func accessibilityActivate() -> Bool {
        guard let row = accessibilityContainer as? PatchLineView else { return false }
        let editor = row.beginSelection()
        editor.becomeFirstResponder()
        editor.selectAll(nil)
        unsafe UIAccessibility.post(notification: .layoutChanged, argument: editor)
        return true
      }
    }
  #endif
}

private struct PatchBodyState {
  struct Update {
    let layoutChanged: Bool
    let styleChanged: Bool
    let previousCurrent: Int?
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
    let layoutChanged = diffChanged || split != body.split
    let nextCompact = DiffGutter.isCompact(body.width)
    let (fontChanged, directionChanged) = (font != nextFont, self.rightToLeft != rightToLeft)
    let styleChanged =
      self.scheme != scheme || directionChanged || compact != nextCompact || fontChanged
    let (previousCurrent, navigated) = (current, navigation != body.navigation)
    (current, navigation, self.scheme, self.rightToLeft, compact) = (
      body.current, body.navigation, scheme, rightToLeft, nextCompact
    )
    if layoutChanged {
      (diff, split) = (body.diff, body.split)
      projection = FileDiffRows(body.diff, split: split)
    }
    if !split, layoutChanged || fontChanged { sourceWidth = projection.widestLine(font: nextFont) }
    font = nextFont
    return Update(
      layoutChanged: layoutChanged, styleChanged: styleChanged, previousCurrent: previousCurrent,
      diffChanged: diffChanged, navigated: navigated, fontChanged: fontChanged,
      directionChanged: directionChanged)
  }

  func documentWidth(viewport: CGFloat) -> CGFloat {
    split
      ? viewport
      : max(viewport, PatchLineFace.unifiedCodeOffset(compact: compact) + sourceWidth + 20)
  }
}

#if os(macOS)
  typealias PlatformFileDiffScroll = MacFileDiffScroll

  final class DiffPatchTable: NSTableView {
    var navigate: ((NSEvent) -> Bool)?
    var allowDescendantControls = false

    override func keyDown(with event: NSEvent) {
      if navigate?(event) != true { super.keyDown(with: event) }
    }

    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?)
      -> Bool
    {
      let allows =
        allowDescendantControls
        ? (responder as? NSControl)?.isDescendant(of: self) == true
        : (responder as? NSTextField)?.isSelectable == true
      return allows || super.validateProposedFirstResponder(responder, for: event)
    }
  }

  extension NSScrollView {
    func configureDiffTable(
      _ table: NSTableView, column: NSTableColumn, automaticHeights: Bool,
      dataSource: any NSTableViewDataSource, delegate: any NSTableViewDelegate
    ) {
      drawsBackground = false
      hasVerticalScroller = true
      autohidesScrollers = true
      table.headerView = nil
      table.style = .plain
      table.backgroundColor = .clear
      table.intercellSpacing = .zero
      table.usesAutomaticRowHeights = automaticHeights
      table.selectionHighlightStyle = .none
      table.rowSizeStyle = .custom
      table.columnAutoresizingStyle = .noColumnAutoresizing
      column.minWidth = 0
      column.maxWidth = .greatestFiniteMagnitude
      column.resizingMask = []
      table.addTableColumn(column)
      table.dataSource = dataSource
      table.delegate = delegate
      table.setAccessibilityLabel("File changes")
      documentView = table
    }

    func reuseDiffCell<Cell: NSView>(_ table: NSTableView, id: String, make: () -> Cell) -> Cell {
      let identifier = NSUserInterfaceItemIdentifier(id)
      let cell = table.makeView(withIdentifier: identifier, owner: nil) as? Cell ?? make()
      cell.identifier = identifier
      return cell
    }

    func diffViewportWidth(for width: CGFloat) -> CGFloat {
      max(1, width - (scrollerStyle == .legacy ? verticalScroller?.frame.width ?? 0 : 0))
    }

    func updateDiffColumn(_ column: NSTableColumn, table: NSTableView, width: CGFloat) {
      guard column.width != width else { return }
      column.width = width
      table.setFrameSize(CGSize(width: width, height: table.frame.height))
    }

    func scrollDiff(toY targetY: CGFloat, resetX: Bool, animated: Bool) {
      let clip = contentView.bounds
      let point = CGPoint(x: resetX ? 0 : clip.minX, y: targetY)
      let origin = contentView.constrainBoundsRect(CGRect(origin: point, size: clip.size)).origin
      if animated && origin != clip.origin {
        NSAnimationContext.runAnimationGroup {
          $0.duration = 0.15
          contentView.animator().setBoundsOrigin(origin)
        }
      } else {
        contentView.scroll(to: origin)
      }
      reflectScrolledClipView(contentView)
    }
  }

  final class MacFileDiffScroll: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
    private let table = DiffPatchTable()
    var navigate: ((NSEvent) -> Bool)? { didSet { table.navigate = navigate } }
    private let column = NSTableColumn(identifier: .init("patch"))
    private var state = PatchBodyState()

    override init(frame: NSRect) {
      super.init(frame: frame)
      configureDiffTable(
        table, column: column, automaticHeights: false, dataSource: self, delegate: self)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    func show(_ body: FileDiffBody, scheme: InterfaceScheme, rightToLeft: Bool, animated: Bool) {
      let top = state.diff == body.diff && state.split != body.split ? currentAnchor() : nil
      let update = state.update(body, scheme: scheme, rightToLeft: rightToLeft)
      hasHorizontalScroller = !state.split
      updateDiffColumn(
        column, table: table,
        width: state.documentWidth(viewport: diffViewportWidth(for: body.width)))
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
        scrollDiff(toY: table.rect(ofRow: row).minY, resetX: state.split, animated: animated)
      } else if let top, let row = state.rows.firstIndex(where: { $0.contains(top.anchor) }) {
        scrollDiff(
          toY: table.rect(ofRow: row).minY + top.offset, resetX: state.split, animated: false)
      }
    }

    private func currentAnchor() -> (anchor: PatchRow.Anchor, offset: CGFloat)? {
      let visible = table.rows(in: documentVisibleRect)
      guard visible.length > 0, state.rows.indices.contains(visible.location),
        let anchor = state.rows[visible.location].anchor
      else { return nil }
      return (anchor, documentVisibleRect.minY - table.rect(ofRow: visible.location).minY)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { state.rows.count }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
      if state.rows.indices.contains(row), case .header = state.rows[row] {
        return max(22, WorkspaceTheme.lineHeight)
      }
      return WorkspaceTheme.lineHeight
    }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
      guard state.rows.indices.contains(row) else { return nil }
      switch state.rows[row] {
      case .header(let index, let title):
        let cell = reuseDiffCell(table, id: "hunk") { PatchHeaderView(frame: .zero) }
        cell.show(
          title, current: state.current == index, scheme: state.scheme,
          rightToLeft: state.rightToLeft)
        return cell
      case .line(let line):
        let cell = reuseDiffCell(table, id: "source") { PatchLineView(frame: .zero) }
        cell.show(
          .unified(line, compact: state.compact), highlight: nil, scheme: state.scheme,
          rightToLeft: state.rightToLeft)
        return cell
      case .pair(let left, let right):
        let cell = reuseDiffCell(table, id: "pair") { PatchPairView(frame: .zero) }
        cell.show(left, right, scheme: state.scheme, rightToLeft: state.rightToLeft)
        return cell
      }
    }
  }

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

  private final class PatchSourceField: NSTextField {
    override func mouseDown(with event: NSEvent) {
      super.mouseDown(with: event)
      guard let scroll = enclosingScrollView as? MacFileDiffScroll,
        let editor = currentEditor(), editor.selectedRange.length == 0
      else { return }
      unsafe window?.makeFirstResponder(scroll.documentView)
    }
  }
#else
  typealias PlatformFileDiffScroll = MobileFileDiffCollection

  extension UICollectionView {
    func configureDiffCollection(
      geometry: MobileSourceLayout, dataSource: any UICollectionViewDataSource,
      delegate: (any UICollectionViewDelegate)? = nil, id: String? = nil
    ) {
      geometry.inset = 0
      backgroundColor = .clear
      contentInsetAdjustmentBehavior = .never
      allowsSelection = false
      allowsFocus = false
      (self.dataSource, self.delegate) = (dataSource, delegate)
      register(MobileDiffCodeCell.self, forCellWithReuseIdentifier: "line")
      register(MobileDiffCodeCell.self, forCellWithReuseIdentifier: "pair")
      register(MobileDiffHunkCell.self, forCellWithReuseIdentifier: "hunk")
      configureAccessibility(id: id, label: String(localized: "File changes"))
    }

    func setDiffRowEdges(_ geometry: MobileSourceLayout, heights: [CGFloat]) {
      var edges: [CGFloat] = [0]
      edges.reserveCapacity(heights.count + 1)
      var bottom: CGFloat = 0
      for height in heights {
        bottom += height
        edges.append(bottom)
      }
      geometry.rowEdges = edges
      geometry.invalidateLayout()
    }

    func refreshVisibleDiffCells(_ update: (UICollectionViewCell, IndexPath) -> Void) {
      for index in indexPathsForVisibleItems {
        if let cell = cellForItem(at: index) { update(cell, index) }
      }
    }

    func scrollDiff(top: CGFloat, resetLeading: Bool, rightToLeft: Bool, animated: Bool = false) {
      layoutIfNeeded()
      let leading = rightToLeft ? max(0, contentSize.width - bounds.width) : 0
      let origin = CGPoint(
        x: resetLeading ? leading : contentOffset.x,
        y: min(max(0, top), max(0, contentSize.height - bounds.height)))
      if contentOffset != origin { setContentOffset(origin, animated: animated) }
    }
  }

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
      configureDiffCollection(geometry: geometry, dataSource: self, id: "workspace.diff.body")
    }
    required init?(coder: NSCoder) { nil }

    func show(_ body: FileDiffBody, scheme: InterfaceScheme, rightToLeft: Bool, animated: Bool) {
      guard body.width > 0 else { return }
      let anchor = state.diff == body.diff && state.split != body.split ? topAnchor() : nil
      let update = state.update(body, scheme: scheme, rightToLeft: rightToLeft)
      if update.layoutChanged || update.fontChanged {
        let line = WorkspaceTheme.lineHeight
        setDiffRowEdges(
          geometry,
          heights: state.rows.map { if case .header = $0 { max(22, line) } else { line } })
      }
      let idealWidth = state.documentWidth(viewport: body.width)
      if geometry.documentWidth != idealWidth || update.layoutChanged {
        geometry.documentWidth = idealWidth
        geometry.invalidateLayout()
      }
      if update.layoutChanged {
        reloadData()
      } else if update.styleChanged {
        refreshVisibleDiffCells(configure)
      } else if update.previousCurrent != state.current {
        for hunk in [update.previousCurrent, state.current].compactMap({ $0 }) {
          if let row = state.headers[hunk] {
            let index = IndexPath(item: row, section: 0)
            if let cell = cellForItem(at: index) { configure(cell, at: index) }
          }
        }
      }
      if update.navigated, let current = state.current, let index = state.headers[current] {
        pendingOrigin = nil
        scrollDiff(
          top: geometry.rowEdges[index], resetLeading: false, rightToLeft: false, animated: animated
        )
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
      scrollDiff(
        top: pendingOrigin.top, resetLeading: true, rightToLeft: state.rightToLeft && !state.split)
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int)
      -> Int
    { state.rows.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt index: IndexPath)
      -> UICollectionViewCell
    {
      let identifier =
        switch state.rows[index.item] {
        case .header: "hunk"
        case .pair: "pair"
        case .line: "line"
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
      let host =
        pair
        ?? {
          let created = PatchPairView(frame: .zero)
          contentView.addSubview(created)
          pair = created
          return created
        }()
      host.isHidden = false
      (host.left.selection, host.right.selection) = (selection, selection)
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
