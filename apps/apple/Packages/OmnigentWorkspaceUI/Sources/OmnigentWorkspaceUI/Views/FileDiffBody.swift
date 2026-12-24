import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

#if os(macOS)
  // MARK: - macOS Body

  final class MacFileDiffScroll: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
    private let table = PatchTable()
    var navigate: ((NSEvent) -> Bool)? {
      didSet { table.navigate = navigate }
    }
    private let column = NSTableColumn(identifier: .init("patch"))
    private var diff: FileDiff?
    private var projection = FileDiffRows()
    private var rows: [PatchRow] { projection.rows }
    private var headers: [Int: Int] { projection.headers }
    private var current: Int?
    private var navigation = 0
    private var split = false
    private var compact = false
    private var scheme = InterfaceScheme.light
    private var rightToLeft = false
    private var codeFont: NSFont?
    private var sourceWidth: CGFloat = 0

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
      let font = CodeTypography.shared.nativeFont(size: 12)
      let changed = diff != body.diff
      let layoutChanged = changed || split != body.split
      let top = !changed && split != body.split ? currentAnchor() : nil
      let compact = DiffGutter.isCompact(body.width)
      let styleChanged =
        self.scheme != scheme || self.rightToLeft != rightToLeft
        || self.compact != compact || codeFont != font
      let previous = current
      current = body.current
      self.scheme = scheme
      self.rightToLeft = rightToLeft
      self.compact = compact
      if layoutChanged {
        self.diff = body.diff
        split = body.split
        projection = FileDiffRows(body.diff, split: split)
      }
      if !split, layoutChanged || codeFont != font {
        sourceWidth = projection.widestLine(font: font)
      }
      codeFont = font
      sizeDocument(viewport: body.width)
      if layoutChanged || styleChanged {
        table.rowHeight = WorkspaceTheme.lineHeight
        table.reloadData()
      } else if previous != current {
        for index in [previous, current].compactMap({ $0 }) {
          if let row = headers[index],
            let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? PatchHeader
          {
            cell.isCurrent = current == index
          }
        }
      }
      if navigation != body.navigation, let current, let row = headers[current] {
        scrollToRow(row, offset: 0, animated: animateNavigation)
      } else if let top, let row = rows.firstIndex(where: { $0.contains(top.anchor) }) {
        scrollToRow(row, offset: top.offset, animated: false)
      }
      navigation = body.navigation
    }

    private func sizeDocument(viewport width: CGFloat) {
      hasHorizontalScroller = !split
      let viewport = max(
        1, width - (scrollerStyle == .legacy ? verticalScroller?.frame.width ?? 0 : 0))
      let documentWidth =
        split
        ? viewport
        : max(viewport, PatchLineFace.unifiedCodeOffset(compact: compact) + sourceWidth + 20)
      if column.width != documentWidth {
        column.width = documentWidth
        table.setFrameSize(CGSize(width: documentWidth, height: table.frame.height))
      }
    }

    private func currentAnchor() -> (anchor: PatchRow.Anchor, offset: CGFloat)? {
      let visible = table.rows(in: documentVisibleRect)
      guard visible.length > 0, rows.indices.contains(visible.location),
        let anchor = rows[visible.location].anchor
      else { return nil }
      return (anchor, documentVisibleRect.minY - table.rect(ofRow: visible.location).minY)
    }

    private func scrollToRow(_ row: Int, offset: CGFloat, animated: Bool) {
      let bounds = contentView.bounds
      let point = CGPoint(x: split ? 0 : bounds.minX, y: table.rect(ofRow: row).minY + offset)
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

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
      if rows.indices.contains(row), case .header = rows[row] {
        return max(22, WorkspaceTheme.lineHeight)
      }
      return WorkspaceTheme.lineHeight
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
      guard rows.indices.contains(row) else { return nil }
      switch rows[row] {
      case .header(let index, let title):
        let identifier = NSUserInterfaceItemIdentifier("hunk")
        let cell =
          table.makeView(withIdentifier: identifier, owner: nil) as? PatchHeader ?? PatchHeader()
        cell.identifier = identifier
        cell.show(title, current: current == index, scheme: scheme, rightToLeft: rightToLeft)
        return cell
      case .line(let line):
        let identifier = NSUserInterfaceItemIdentifier("source")
        let cell =
          table.makeView(withIdentifier: identifier, owner: nil) as? MacPatchLineView
          ?? MacPatchLineView()
        cell.identifier = identifier
        cell.show(
          .unified(line, compact: compact), highlight: nil, scheme: scheme, rightToLeft: rightToLeft
        )
        return cell
      case .pair(let left, let right):
        let identifier = NSUserInterfaceItemIdentifier("pair")
        let cell =
          table.makeView(withIdentifier: identifier, owner: nil) as? PatchPair ?? PatchPair()
        cell.identifier = identifier
        cell.show(left, right, scheme: scheme, rightToLeft: rightToLeft)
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

  final class PatchPair: NSView {
    let left = MacPatchLineView()
    let right = MacPatchLineView()
    private let divider = NSBox()
    private var rightToLeft = false

    override init(frame: NSRect) {
      super.init(frame: frame)
      divider.boxType = .separator
      addSubview(left)
      addSubview(right)
      addSubview(divider)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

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
      needsLayout = true
    }

    override func layout() {
      super.layout()
      let middle = floor(bounds.width / 2)
      let first = CGRect(x: 0, y: 0, width: middle, height: bounds.height)
      let second = CGRect(
        x: middle + 1, y: 0, width: max(0, bounds.width - middle - 1), height: bounds.height)
      left.frame = rightToLeft ? second : first
      right.frame = rightToLeft ? first : second
      divider.frame = CGRect(x: middle, y: 0, width: 1, height: bounds.height)
    }
  }

  // MARK: - macOS Line Face

  /// A patch line draws its gutter beside selectable text and an optional review target.
  final class MacPatchLineView: NSView {
    let code: NSTextField = PatchSourceField(labelWithString: "")
    private var endMark: NSImageView?
    private var review: PatchLineReview? { reviewButton?.review }
    private var reviewButton: PatchReviewButton?
    private var line: PatchLineFace?
    private var highlight: Range<Int>?
    private var scheme: InterfaceScheme?
    private var rightToLeft = false
    private var bodyFont: NSFont?
    private var gutterFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    private var codeWidth: CGFloat = 0
    private var background = NSColor.clear
    private var gutterBackground = NSColor.clear

    var measuredSourceWidth: CGFloat {
      max(0, codeWidth - 4) + (line?.missingNewline == true ? 16 : 0)
    }

    var naturalWidth: CGFloat { (line?.codeOffset ?? 0) + measuredSourceWidth + 20 }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
      let hit = super.hitTest(point)
      return hit === self ? nil : hit
    }

    override init(frame: NSRect) {
      super.init(frame: frame)
      code.isSelectable = true
      code.maximumNumberOfLines = 1
      code.lineBreakMode = .byTruncatingTail
      addSubview(code)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func updateReview(_ next: PatchLineReview?) {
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
      if old?.gutter != next?.gutter { needsLayout = true }
      if old?.selected != next?.selected || old?.gutter != next?.gutter { needsDisplay = true }
    }

    @objc private func chooseLine() {
      review?.choose(extend: NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false)
    }

    private var reviewRect: CGRect {
      let width = review?.gutter ?? 0
      return CGRect(
        x: rightToLeft ? bounds.width - width : 0, y: 0, width: width, height: bounds.height)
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
      self.line = line
      self.scheme = scheme
      self.highlight = highlight
      self.rightToLeft = rightToLeft
      bodyFont = codeFont
      gutterFont = gutter
      gutterBackground = WorkspaceTheme.gutterBackground(scheme)
      background = WorkspaceTheme.lineBackground(line.kind, scheme)
      updateSource(line, highlight: highlight, font: codeFont, scheme: scheme)
      updateEndMark(visible: line.missingNewline)
      needsLayout = true
      needsDisplay = true
    }

    private func updateSource(
      _ line: PatchLineFace, highlight: Range<Int>?, font codeFont: NSFont,
      scheme: InterfaceScheme
    ) {
      let attributed = line.attributedSource(highlight: highlight, font: codeFont, scheme: scheme)
      code.font = codeFont
      code.attributedStringValue = attributed
      code.setAccessibilityElement(line.kind != nil)
      codeWidth = ceil(attributed.size().width) + 4
      code.alignment = rightToLeft ? .right : .left
    }

    private func updateEndMark(visible: Bool) {
      if visible, endMark == nil {
        let mark = NSImageView(
          image: NSImage(
            systemSymbolName: "return", accessibilityDescription: "No newline at end of file")
            ?? NSImage())
        mark.contentTintColor = .systemRed
        mark.toolTip = "No newline at end of file"
        addSubview(mark)
        endMark = mark
      }
      endMark?.isHidden = !visible
    }

    override func layout() {
      super.layout()
      reviewButton?.frame = reviewRect
      guard let line, let font = bodyFont else { return }
      let height = ceil(font.ascender - font.descender + font.leading) + 2
      let width = max(0, bounds.width - line.codeOffset)
      code.frame = CGRect(
        x: rightToLeft ? 0 : line.codeOffset, y: floor((bounds.height - height) / 2), width: width,
        height: height)
      if line.missingNewline {
        let start = line.codeOffset + codeWidth + 4
        endMark?.frame = CGRect(
          x: rightToLeft ? bounds.width - start - 10 : start, y: floor(bounds.midY - 5), width: 10,
          height: 10)
      }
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
          NSColor.controlAccentColor.withAlphaComponent(0.18).setFill()
          reviewRect.fill()
        }
      }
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
    private var scheme = InterfaceScheme.light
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

    func show(_ body: FileDiffBody, scheme: InterfaceScheme, rtl: Bool, animated: Bool) {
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

  // MARK: - iOS Cell

  final class MobileDiffCodeCell: UICollectionViewCell {
    let leading = MobilePatchLineView()
    private var trailing: MobilePatchLineView?
    private var divider: UIView?
    private var rightToLeft = false

    override init(frame: CGRect) {
      super.init(frame: frame)
      contentView.addSubview(leading)
    }
    required init?(coder: NSCoder) { nil }

    func show(
      _ face: PatchLineFace, selection: MobilePatchSelection, scheme: InterfaceScheme, rtl: Bool,
      highlight: Range<Int>? = nil, review: PatchLineReview? = nil
    ) {
      rightToLeft = rtl
      leading.selection = selection
      leading.updateReview(review)
      leading.show(face, highlight: highlight, scheme: scheme, rightToLeft: rtl)
    }

    func showPair(
      _ left: SplitCell?, _ right: SplitCell?, selection: MobilePatchSelection,
      scheme: InterfaceScheme, rtl: Bool, highlight: SplitHighlight? = nil,
      leftReview: PatchLineReview? = nil, rightReview: PatchLineReview? = nil
    ) {
      show(
        .side(left), selection: selection, scheme: scheme, rtl: rtl,
        highlight: highlight?.side == .old ? highlight?.range : nil, review: leftReview)
      if trailing == nil {
        let side = MobilePatchLineView()
        contentView.addSubview(side)
        trailing = side
        let rule = UIView()
        rule.backgroundColor = .separator
        contentView.addSubview(rule)
        divider = rule
      }
      trailing?.selection = selection
      trailing?.updateReview(rightReview)
      trailing?.show(
        .side(right), highlight: highlight?.side == .new ? highlight?.range : nil,
        scheme: scheme, rightToLeft: rtl)
      setNeedsLayout()
    }

    override func prepareForReuse() {
      super.prepareForReuse()
      leading.endSelection()
      trailing?.endSelection()
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let bounds = contentView.bounds
      guard let trailing else {
        leading.frame = bounds
        return
      }
      let center = floor(bounds.width / 2)
      let first = CGRect(x: 0, y: 0, width: center, height: bounds.height)
      let second = CGRect(
        x: center + 1, y: 0, width: max(0, bounds.width - center - 1), height: bounds.height)
      leading.frame = rightToLeft ? second : first
      trailing.frame = rightToLeft ? first : second
      divider?.frame = CGRect(x: center, y: 0, width: 1, height: bounds.height)
    }
  }

  final class MobileDiffHunkCell: UICollectionViewCell {
    private let title = UILabel()
    private let marker = UIView()
    private var rightToLeft = false

    override init(frame: CGRect) {
      super.init(frame: frame)
      title.textColor = .secondaryLabel
      title.lineBreakMode = .byTruncatingTail
      title.isAccessibilityElement = false
      contentView.addSubview(title)
      contentView.addSubview(marker)
      isAccessibilityElement = true
      accessibilityTraits = [.header, .staticText]
    }
    required init?(coder: NSCoder) { nil }

    func show(_ text: String, current: Bool, scheme: InterfaceScheme, rtl: Bool) {
      title.text = text
      title.font = CodeTypography.shared.nativeFont(size: 11)
      title.textAlignment = rtl ? .right : .left
      accessibilityLabel = text
      contentView.backgroundColor = WorkspaceTheme.hunkBackground(scheme)
      marker.backgroundColor = tintColor
      marker.isHidden = !current
      rightToLeft = rtl
      setNeedsLayout()
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let bounds = contentView.bounds
      title.frame = bounds.insetBy(dx: 10, dy: 0)
      marker.frame = CGRect(
        x: rightToLeft ? bounds.width - 3 : 0, y: 0, width: 3, height: bounds.height)
    }
  }

  // MARK: - iOS Line Face

  final class MobilePatchSelection {
    weak var active: MobilePatchLineView?

    func focus(_ row: MobilePatchLineView) {
      if active !== row { active?.endSelection() }
      active = row
    }
  }

  final class MobilePatchLineView: UIView {
    weak var selection: MobilePatchSelection?
    private(set) var editor: UITextView?
    private var source = NSAttributedString(string: "")
    private var line: PatchLineFace?
    private var highlight: Range<Int>?
    private var scheme: InterfaceScheme?
    private var rightToLeft = false
    private var bodyFont: UIFont?
    private var gutterFont = UIFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    private var gutterBackground = UIColor.clear
    private var codeWidth: CGFloat = 0
    private var review: PatchLineReview?
    private var reviewButton: UIButton?
    private lazy var sourceElement = SourceElement(accessibilityContainer: self)
    private static let endMark = UIImage(systemName: "return")?.withTintColor(
      .systemRed, renderingMode: .alwaysOriginal)

    var measuredSourceWidth: CGFloat {
      max(0, codeWidth - 4) + (line?.missingNewline == true ? 16 : 0)
    }

    var naturalWidth: CGFloat {
      (line?.codeOffset ?? 0) + codeWidth + (line?.missingNewline == true ? 16 : 0) + 16
    }

    override init(frame: CGRect) {
      super.init(frame: frame)
      isOpaque = false
      isAccessibilityElement = false
      contentMode = .redraw
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func updateReview(_ value: PatchLineReview?) {
      review = value
      if let value {
        let button = reviewButton ?? makeReviewButton()
        button.accessibilityLabel = value.label
        button.accessibilityHint = "Comment on this line"
        button.backgroundColor = value.selected ? tintColor.withAlphaComponent(0.18) : .clear
      } else if let button = reviewButton {
        button.removeFromSuperview()
        reviewButton = nil
      }
      setNeedsLayout()
    }

    private func makeReviewButton() -> UIButton {
      let button = UIButton(type: .custom)
      button.addAction(
        UIAction { [weak self] _ in self?.review?.choose() }, for: .primaryActionTriggered)
      addSubview(button)
      reviewButton = button
      return button
    }

    func show(
      _ line: PatchLineFace, highlight: Range<Int>?, scheme: InterfaceScheme, rightToLeft: Bool
    ) {
      let font = CodeTypography.shared.nativeFont(size: 12)
      let gutter = CodeTypography.shared.nativeFont(size: 11)
      guard
        self.line != line || self.highlight != highlight || self.scheme != scheme
          || self.rightToLeft != rightToLeft || bodyFont != font || gutterFont != gutter
      else { return }
      if self.line != line { endSelection() }
      self.line = line
      self.highlight = highlight
      self.scheme = scheme
      self.rightToLeft = rightToLeft
      bodyFont = font
      gutterFont = gutter
      backgroundColor = WorkspaceTheme.lineBackground(line.kind, scheme)
      gutterBackground = WorkspaceTheme.gutterBackground(scheme)
      let value = line.attributedSource(highlight: highlight, font: font, scheme: scheme)
      let styled = NSMutableAttributedString(attributedString: value)
      let paragraph = NSMutableParagraphStyle()
      paragraph.lineBreakMode = .byTruncatingTail
      paragraph.alignment = rightToLeft ? .right : .left
      styled.addAttribute(
        .paragraphStyle, value: paragraph, range: NSRange(location: 0, length: value.length))
      source = styled
      if let editor {
        let range = editor.selectedRange
        editor.attributedText = source
        editor.selectedRange = range
      }
      sourceElement.accessibilityLabel = source.string
      sourceElement.accessibilityValue = line.missingNewline ? "No newline at end of file" : nil
      codeWidth = ceil(value.size().width) + 4
      setNeedsLayout()
      setNeedsDisplay()
    }

    private var codeFrame: CGRect {
      guard let line, let font = bodyFont else { return .zero }
      let height = ceil(font.lineHeight) + 1
      return CGRect(
        x: rightToLeft ? 0 : line.codeOffset, y: floor((bounds.height - height) / 2),
        width: max(0, bounds.width - line.codeOffset), height: height)
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      editor?.frame = codeFrame
      let width = review?.gutter ?? 0
      reviewButton?.frame = CGRect(
        x: rightToLeft ? bounds.width - width : 0, y: 0, width: width, height: bounds.height)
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

    /// Install the standard text interaction before UIKit delivers the originating touch.
    fileprivate func beginSelection() -> UITextView {
      if let editor { return editor }
      selection?.focus(self)
      let view = MobileCodeSelection.editor(
        in: codeFrame, source: source, lineBreakMode: .byTruncatingTail)
      addSubview(view)
      editor = view
      setNeedsLayout()
      setNeedsDisplay()
      return view
    }

    func endSelection() {
      guard let editor else { return }
      editor.removeFromSuperview()
      self.editor = nil
      setNeedsLayout()
      setNeedsDisplay()
    }

    private final class SourceElement: UIAccessibilityElement {
      override func accessibilityActivate() -> Bool {
        guard let row = accessibilityContainer as? MobilePatchLineView else { return false }
        let editor = row.beginSelection()
        editor.becomeFirstResponder()
        editor.selectAll(nil)
        // The notification carries the mounted native text control for VoiceOver focus.
        unsafe UIAccessibility.post(notification: .layoutChanged, argument: editor)
        return true
      }
      override var accessibilityTraits: UIAccessibilityTraits {
        get { .staticText }
        set {}
      }
    }
  }
#endif
