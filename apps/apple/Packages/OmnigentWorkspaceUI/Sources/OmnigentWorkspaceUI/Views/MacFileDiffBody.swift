#if os(macOS)
  import AppKit
  import SwiftUI

  /// The single-file diff scrolls one native table in both layout modes.
  struct MacFileDiffBody: NSViewRepresentable {
    let diff: FileDiff
    let split: Bool
    let width: CGFloat
    let current: Int?
    let navigation: Int
    @Environment(\.colorScheme) private var scheme
    @Environment(\.layoutDirection) private var direction
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> MacFileDiffScroll { MacFileDiffScroll() }

    func updateNSView(_ scroll: MacFileDiffScroll, context: Context) {
      scroll.show(
        self, scheme: scheme, rightToLeft: direction == .rightToLeft,
        animateNavigation: WorkspaceTheme.animates && !reduceMotion)
    }
  }

  private enum PatchRow {
    case header(Int, String)
    case line(DiffLine)
    case pair(SplitCell?, SplitCell?)
  }

  extension PatchRow {
    fileprivate enum Anchor: Equatable {
      case hunk(Int)
      case old(UInt64)
      case new(UInt64)
    }

    fileprivate var anchor: Anchor? {
      switch self {
      case .header(let index, _): .hunk(index)
      case .line(let line): line.newNumber.map(Anchor.new) ?? line.oldNumber.map(Anchor.old)
      case .pair(let left, let right): right.map { .new($0.number) } ?? left.map { .old($0.number) }
      }
    }

    fileprivate func contains(_ anchor: Anchor) -> Bool {
      if case .pair(let left, let right) = self {
        switch anchor {
        case .old(let number): return left?.number == number
        case .new(let number): return right?.number == number
        case .hunk: return false
        }
      }
      if case .line(let line) = self, case .old(let number) = anchor {
        return line.oldNumber == number
      }
      return self.anchor == anchor
    }
  }

  final class MacFileDiffScroll: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
    private let table = PatchTable()
    private let column = NSTableColumn(identifier: .init("patch"))
    private var diff: FileDiff?
    private var rows: [PatchRow] = []
    private var headers: [Int: Int] = [:]
    private var current: Int?
    private var navigation = 0
    private var split = false
    private var compact = false
    private var scheme = ColorScheme.light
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
      _ body: MacFileDiffBody, scheme: ColorScheme, rightToLeft: Bool, animateNavigation: Bool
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
        rebuild(body.diff)
      }
      if !split, layoutChanged || codeFont != font { sourceWidth = widestLine(font: font) }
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

    private func rebuild(_ diff: FileDiff) {
      rows.removeAll(keepingCapacity: true)
      headers.removeAll(keepingCapacity: true)
      if split {
        for row in diff.splitRows {
          switch row {
          case .hunk(let index, let title): appendHeader(index, title)
          case .line(let left, let right): rows.append(.pair(left, right))
          }
        }
      } else {
        for (index, hunk) in diff.hunks.enumerated() {
          appendHeader(index, hunk.header)
          rows.append(contentsOf: hunk.lines.map(PatchRow.line))
        }
      }
    }

    private func appendHeader(_ index: Int, _ title: String) {
      headers[index] = rows.count
      rows.append(.header(index, title))
    }

    private func widestLine(font: NSFont) -> CGFloat {
      let measure = PatchLineMeasure(font: font)
      var width: CGFloat = 0
      for case .line(let line) in rows { width = max(width, measure.width(of: line)) }
      return width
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
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?)
      -> Bool
    {
      if let text = responder as? NSTextField, text.isSelectable { return true }
      return super.validateProposedFirstResponder(responder, for: event)
    }
  }

  private final class PatchHeader: NSView {
    private let label = NSTextField(labelWithString: "")
    private var fill = NSColor.clear
    private var rightToLeft = false
    var isCurrent = false { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
      super.init(frame: frame)
      label.textColor = .secondaryLabelColor
      label.isSelectable = true
      label.maximumNumberOfLines = 1
      label.lineBreakMode = .byTruncatingTail
      addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ title: String, current: Bool, scheme: ColorScheme, rightToLeft: Bool) {
      isCurrent = current
      fill = NSColor(WorkspaceTheme.hunkBackground(scheme))
      self.rightToLeft = rightToLeft
      label.font = CodeTypography.shared.nativeFont(size: 11)
      label.alignment = rightToLeft ? .right : .left
      label.stringValue = title
      needsLayout = true
    }

    override func layout() {
      super.layout()
      let height = label.intrinsicContentSize.height
      label.frame = CGRect(
        x: 10, y: floor(bounds.midY - height / 2), width: max(0, bounds.width - 20), height: height)
    }

    override func draw(_ dirtyRect: NSRect) {
      fill.setFill()
      dirtyRect.fill()
      if isCurrent {
        NSColor.controlAccentColor.setFill()
        CGRect(x: rightToLeft ? bounds.maxX - 3 : 0, y: 0, width: 3, height: bounds.height).fill()
      }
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
      _ leftCell: SplitCell?, _ rightCell: SplitCell?, scheme: ColorScheme, rightToLeft: Bool,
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
#endif
