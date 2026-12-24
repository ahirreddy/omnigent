import CoreText
import Foundation
public import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// How the diff is laid out.
nonisolated public enum DiffLayoutMode: String, Hashable, Sendable, CaseIterable, Identifiable {
  /// Side by side when the view is wide enough, unified otherwise.
  case automatic
  /// One column with removals above additions.
  case unified
  /// Old and new side by side.
  case split

  /// The width from which `automatic` shows side by side.
  public static let splitMinimumWidth: CGFloat = 860

  /// The layout used at `width`.
  /// - Parameter width: The available width.
  /// - Returns: `.unified` or `.split`.
  public func resolved(width: CGFloat) -> Self {
    switch self {
    case .automatic: width >= Self.splitMinimumWidth ? .split : .unified
    case .unified, .split: self
    }
  }

  /// The picker title.
  public var title: String {
    switch self {
    case .automatic: "Automatic"
    case .unified: "Unified"
    case .split: "Side by Side"
    }
  }

  /// The raw value.
  public var id: String { rawValue }
}

/// Which hunk is current, for previous and next navigation.
nonisolated public struct HunkNavigator: Hashable, Sendable {
  /// The number of hunks.
  public let total: Int
  /// The current hunk; `nil` before the first move.
  public private(set) var current: Int?

  /// A navigator over `total` hunks.
  /// - Parameter total: The number of hunks.
  public init(total: Int) {
    self.total = total
  }

  /// Moves to the next hunk, stopping at the last.
  /// - Returns: The new current hunk, or `nil` when there are none.
  @discardableResult
  public mutating func next() -> Int? {
    guard total > 0 else { return nil }
    current = current.map { min($0 + 1, total - 1) } ?? 0
    return current
  }

  /// Moves to the previous hunk, stopping at the first.
  /// - Returns: The new current hunk, or `nil` when there are none.
  @discardableResult
  public mutating func previous() -> Int? {
    guard total > 0 else { return nil }
    current = current.map { max($0 - 1, 0) } ?? 0
    return current
  }

  mutating func resize(to total: Int) {
    let previous = current
    self = Self(total: total)
    if let previous, total > 0 { current = min(previous, total - 1) }
  }

  /// "Change 2 of 5".
  public var label: String {
    guard total > 0 else { return "No changes" }
    guard let current else { return total == 1 ? "1 change" : "\(total) changes" }
    return "Change \(current + 1) of \(total)"
  }
}

/// A changed file's diff, unified or side by side (automatically side by side on wide
/// windows), with previous and next change navigation (Option-Command-Up and Down, or `p` and
/// `n`). Binary, identical, approximate and too-large diffs say so instead of rendering.
public struct DiffViewerView: WorkspaceScreen {
  fileprivate let diff: FileDiff
  fileprivate let source: any WorkspaceDataSource
  fileprivate let actions: WorkspaceActions
  fileprivate let mode: DiffLayoutMode

  /// A diff viewer.
  /// - Parameters:
  ///   - diff: The diff, computed by the core.
  ///   - mode: The initial layout.
  ///   - source: Used for absolute paths.
  ///   - actions: Host hooks.
  public init(
    diff: FileDiff, mode: DiffLayoutMode = .automatic, source: any WorkspaceDataSource,
    actions: WorkspaceActions = .none
  ) {
    self.diff = diff
    self.source = source
    self.actions = actions
    self.mode = mode
  }

  /// Creates the native diff viewer.
  public func makeView() -> NativeView {
    let view = DiffPane(frame: .zero)
    update(view)
    return view
  }

  /// Updates an existing diff viewer in place.
  public func update(_ view: NativeView, context: NativeViewContext?) {
    guard let pane = view as? DiffPane else { return }
    pane.bind(context) { [weak pane] in pane?.show(self) }
  }

  fileprivate var subtitle: String {
    switch diff.change {
    case .renamed, .copied:
      "\(diff.oldPath ?? "") \u{2192} \(diff.newPath ?? "")"
    case .added: "\(diff.path), new file"
    case .deleted: "\(diff.path), deleted"
    case .modified: diff.path
    }
  }

  fileprivate var changeSymbol: String {
    switch diff.change {
    case .added: "doc.badge.plus"
    case .deleted: "trash"
    case .renamed, .copied: "arrow.right.doc.on.clipboard"
    case .modified: "doc.badge.ellipsis"
    }
  }

}

struct FileDiffBody {
  let diff: FileDiff
  let split: Bool
  let width: CGFloat
  let current: Int?
  let navigation: Int
}

struct DiffHeader {
  let symbol: String
  let name: String
  let path: String
  let added: UInt64
  let removed: UInt64
  let navigator: HunkNavigator
  let mode: DiffLayoutMode
  let choose: (DiffLayoutMode) -> Void
  let move: (Bool) -> Void
  let fileMenu: () -> PathMenu
}

private final class DiffPane: WorkspaceSurface {
  #if os(macOS)
    private let header = MacDiffHeaderView()
    private let divider = NSBox()
    private let rows = MacFileDiffScroll()
  #else
    private let header = MobileDiffHeaderView(frame: .zero)
    private let divider = UIView()
    private let rows = MobileFileDiffCollection()
  #endif
  private let notice = WorkspaceNotice(frame: .zero)
  private let status = WorkspaceStatus(frame: .zero)
  private var diff: FileDiff?
  private var mode: DiffLayoutMode = .automatic
  private var navigator = HunkNavigator(total: 0)
  private var navigation = 0
  private var renderedWidth: CGFloat = 0

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      divider.boxType = .separator
      rows.navigate = { [weak self] event in self?.navigate(event) ?? false }
    #else
      divider.backgroundColor = .separator
      let focus = UITapGestureRecognizer(target: self, action: #selector(focusPane))
      focus.cancelsTouchesInView = false
      addGestureRecognizer(focus)
    #endif
    addSubview(header)
    addSubview(divider)
    identify("workspace.diff")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(_ next: DiffViewerView) {
    let diff = next.diff
    if self.diff?.path != diff.path {
      mode = next.mode
      navigator = HunkNavigator(total: diff.hunks.count)
    } else if navigator.total != diff.hunks.count {
      navigator.resize(to: diff.hunks.count)
    }
    self.diff = diff
    header.show(
      DiffHeader(
        symbol: next.changeSymbol, name: WorkspacePaths.name(of: diff.path), path: next.subtitle,
        added: diff.added, removed: diff.removed, navigator: navigator, mode: mode,
        choose: { [weak self] in self?.choose($0) },
        move: { [weak self] in self?.move(forward: $0) },
        fileMenu: { PathMenu(path: diff.path, source: next.source, actions: next.actions) }),
      direction: context.layoutDirection)
    display(notice, when: diff.approximate)
    if diff.approximate {
      notice.show(
        "This change is too large to align line by line; it is shown as a replacement.",
        symbol: "wand.and.rays")
    }
    let unavailable = placeholder(diff)
    display(rows, when: !unavailable)
    display(status, when: unavailable)
    // Typography changes invalidate the document even while its viewport is stationary.
    _ = CodeTypography.shared.nativeFont(size: 12)
    renderedWidth = 0
  }

  private func placeholder(_ diff: FileDiff) -> Bool {
    if diff.binary {
      status.show("Binary File", symbol: "doc.zipper", detail: "Binary files have no line diff.")
    } else if diff.tooLarge {
      status.show(
        "Diff Too Large", symbol: "rectangle.stack.badge.minus",
        detail: "This change is too large to show. Open the file to review it.")
    } else if diff.isIdentical {
      status.show(
        "No Differences", symbol: "equal.circle",
        detail: "The file matches its state at the start of the session.")
    } else {
      return false
    }
    return true
  }

  private func choose(_ layout: DiffLayoutMode) {
    guard mode != layout else { return }
    mode = layout
    refresh()
  }

  private func move(forward: Bool) {
    let target = forward ? navigator.next() : navigator.previous()
    guard target != nil else { return }
    navigation &+= 1
    refresh()
  }

  override func placeContents() {
    guard let diff else { return }
    let width = bounds.width
    let height = header.arrange(width: width, place: false)
    header.place(x: 0, y: 0, width: width, height: height)
    divider.place(x: 0, y: height, width: width, height: 1)
    var top = height + 1
    if diff.approximate {
      notice.place(x: 0, y: top, width: width, height: notice.height(for: width))
      top = notice.frame.maxY
    }
    let remaining = bounds.height - top
    guard !diff.binary, !diff.tooLarge, !diff.isIdentical else {
      status.place(x: 0, y: top, width: width, height: remaining)
      return
    }
    rows.place(x: 0, y: top, width: width, height: remaining)
    guard width > 0, renderedWidth != width else { return }
    renderedWidth = width
    let body = FileDiffBody(
      diff: diff, split: mode.resolved(width: width) == .split, width: width,
      current: navigator.current, navigation: navigation)
    let animated = WorkspaceTheme.animates && !context.accessibilityReduceMotion
    #if os(macOS)
      rows.show(body, scheme: context.colorScheme, rightToLeft: rtl, animateNavigation: animated)
    #else
      rows.show(body, scheme: context.colorScheme, rtl: rtl, animated: animated)
    #endif
  }

  #if os(macOS)
    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) { unsafe window?.makeFirstResponder(self) }

    override func keyDown(with event: NSEvent) {
      if !navigate(event) { super.keyDown(with: event) }
    }

    private func navigate(_ event: NSEvent) -> Bool {
      guard event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift])
      else { return false }
      switch event.charactersIgnoringModifiers {
      case "n", "j": move(forward: true)
      case "p", "k": move(forward: false)
      default: return false
      }
      return true
    }
  #else
    override var canBecomeFirstResponder: Bool { true }

    @objc private func focusPane() { becomeFirstResponder() }

    override var keyCommands: [UIKeyCommand] {
      guard navigator.total > 0 else { return [] }
      let keys = ["n", "j", "p", "k", UIKeyCommand.inputUpArrow, UIKeyCommand.inputDownArrow]
      return keys.map {
        UIKeyCommand(
          input: $0,
          modifierFlags: $0 == UIKeyCommand.inputUpArrow || $0 == UIKeyCommand.inputDownArrow
            ? [.command, .alternate] : [],
          action: #selector(navigate(_:)))
      }
    }

    @objc private func navigate(_ key: UIKeyCommand) {
      move(
        forward: key.input == "n" || key.input == "j" || key.input == UIKeyCommand.inputDownArrow)
    }
  #endif
}

// MARK: - Diff Rows

// The rows of `DiffViewerView`: hunk headers, unified lines and side-by-side cells.

/// The unified diff's line-number gutter: old and new columns, or on a phone-width pane one
/// narrower column (the new number, else the old), which leaves about 60 pt more for code.
enum DiffGutter {
  /// Widths under this get the single column.
  static let compactBelow: CGFloat = 520
  static let width: CGFloat = 44
  static let compactWidth: CGFloat = 32

  static func isCompact(_ width: CGFloat) -> Bool { width > 0 && width < compactBelow }

  /// The numbers shown for `line`: both columns, or the single one.
  static func numbers(_ line: DiffLine, compact: Bool) -> [UInt64?] {
    compact ? [line.newNumber ?? line.oldNumber] : [line.oldNumber, line.newNumber]
  }
}

/// Display text for a diff line: a trailing carriage return is not drawn.
nonisolated enum DiffText {
  static func display(_ text: String) -> String {
    text.hasSuffix("\r") ? String(text.dropLast()) : text
  }

  static func match(_ offsets: Range<Int>, in display: String) -> Range<String.Index>? {
    TextRange(start: offsets.lowerBound, end: offsets.upperBound).utf16Range(in: display)
  }

}

extension SplitCell {
  func changedRange(in display: String) -> Range<String.Index>? {
    guard let changed, kind != .context else { return nil }
    let limit = UInt64(display.utf8.count)
    return TextRange(start: min(changed.start, limit), end: min(changed.end, limit))
      .utf8Range(in: display)
  }
}

// MARK: - File Diff Rows

enum PatchRow {
  case header(Int, String)
  case line(DiffLine)
  case pair(SplitCell?, SplitCell?)
}

extension PatchRow {
  enum Anchor: Equatable {
    case hunk(Int)
    case old(UInt64)
    case new(UInt64)
  }

  var anchor: Anchor? {
    switch self {
    case .header(let index, _): .hunk(index)
    case .line(let line): line.newNumber.map(Anchor.new) ?? line.oldNumber.map(Anchor.old)
    case .pair(let left, let right): right.map { .new($0.number) } ?? left.map { .old($0.number) }
    }
  }

  func contains(_ anchor: Anchor) -> Bool {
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

struct FileDiffRows {
  private(set) var rows: [PatchRow] = []
  private(set) var headers: [Int: Int] = [:]

  init() {}

  init(_ diff: FileDiff, split: Bool) {
    if split {
      for row in diff.splitRows {
        switch row {
        case .hunk(let index, let title): appendHeader(Int(index), title)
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

  private mutating func appendHeader(_ index: Int, _ title: String) {
    headers[index] = rows.count
    rows.append(.header(index, title))
  }

  func widestLine(font: PlatformFont) -> CGFloat {
    let measure = PatchLineMeasure(font: font)
    var width: CGFloat = 0
    for case .line(let line) in rows { width = max(width, measure.width(of: line)) }
    return width
  }

}

// MARK: - Patch Line Face

/// Source, glyphs and geometry for a code line on either side of a patch.
enum PatchLineFace: Equatable {
  case unified(DiffLine, compact: Bool)
  case side(SplitCell?)

  private var text: String {
    switch self {
    case .unified(let line, _): line.text
    case .side(let cell): cell?.text ?? ""
    }
  }

  var kind: DiffLineKind? {
    switch self {
    case .unified(let line, _): line.kind
    case .side(let cell): cell?.kind
    }
  }

  var codeOffset: CGFloat {
    switch self {
    case .unified(_, let compact):
      Self.unifiedCodeOffset(compact: compact)
    case .side: DiffGutter.width + 8
    }
  }

  static func unifiedCodeOffset(compact: Bool) -> CGFloat {
    (compact ? DiffGutter.compactWidth + 4 : 2 * (DiffGutter.width + 4)) + 16
  }

  var missingNewline: Bool {
    if case .unified(let line, _) = self { return line.missingNewline }
    return false
  }

  func attributedSource(highlight: Range<Int>?, font: PlatformFont, scheme: InterfaceScheme)
    -> NSAttributedString
  {
    let text = DiffText.display(self.text)
    #if os(macOS)
      let foreground = NSColor.labelColor
    #else
      let foreground = UIColor.label
    #endif
    let result = NSMutableAttributedString(
      string: text, attributes: [.font: font, .foregroundColor: foreground])
    let mark: (Range<String.Index>?, NativeColor)?
    if let highlight {
      mark = (DiffText.match(highlight, in: text), WorkspaceTheme.matchBackground(scheme))
    } else if case .side(let cell?) = self {
      mark = (cell.changedRange(in: text), WorkspaceTheme.spanBackground(cell.kind, scheme))
    } else {
      mark = nil
    }
    if let mark, let range = mark.0 {
      #if os(macOS)
        let bold = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
      #else
        let descriptor = font.fontDescriptor
        let bold =
          descriptor.withSymbolicTraits(descriptor.symbolicTraits.union(.traitBold))
          .map { UIFont(descriptor: $0, size: font.pointSize) } ?? font
      #endif
      result.addAttributes(
        [.backgroundColor: mark.1, .font: bold], range: NSRange(range, in: text))
    }
    return result
  }

  private var gutterWidth: CGFloat {
    switch self {
    case .unified: codeOffset - 16
    case .side: codeOffset
    }
  }

  func gutterRect(in bounds: CGRect, rightToLeft: Bool) -> CGRect {
    CGRect(
      x: rightToLeft ? bounds.width - gutterWidth : 0, y: 0, width: gutterWidth,
      height: bounds.height)
  }

  func drawGutter(in bounds: CGRect, rightToLeft: Bool, body: PlatformFont, gutter: PlatformFont) {
    #if os(macOS)
      let numberColor = NSColor.tertiaryLabelColor
    #else
      let numberColor = UIColor.tertiaryLabel
    #endif
    func draw(_ text: String, trailing: CGFloat, font: PlatformFont, color: PlatformColor) {
      let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
      let size = text.size(withAttributes: attributes)
      text.draw(
        at: CGPoint(
          x: rightToLeft ? bounds.width - trailing : trailing - size.width,
          y: floor((bounds.height - size.height) / 2)), withAttributes: attributes)
    }
    switch self {
    case .unified(let value, let compact):
      let width = compact ? DiffGutter.compactWidth : DiffGutter.width
      for (index, number) in DiffGutter.numbers(value, compact: compact).enumerated() {
        if let number {
          draw(
            String(number), trailing: CGFloat(index) * (width + 4) + width, font: gutter,
            color: numberColor)
        }
      }
      if value.kind != .context {
        draw(
          value.kind == .added ? "+" : "-", trailing: gutterWidth + 12, font: body,
          color: value.kind == .added ? .systemGreen : .systemRed)
      }
    case .side(let cell):
      if let cell {
        draw(String(cell.number), trailing: DiffGutter.width, font: gutter, color: numberColor)
      }
    }
  }
}

/// The horizontal scroll extent follows the selected code font, including tabs and composed text.
nonisolated struct PatchLineMeasure {
  let font: PlatformFont
  private let advance: CGFloat?

  init(font: PlatformFont) {
    self.font = font
    #if os(macOS)
      let monospaced = font.isFixedPitch
    #else
      let monospaced = font.fontDescriptor.symbolicTraits.contains(.traitMonoSpace)
    #endif
    advance = monospaced ? "0".size(withAttributes: [.font: font]).width : nil
  }

  func width(of line: DiffLine) -> CGFloat {
    ceil(width(of: DiffText.display(line.text))) + (line.missingNewline ? 16 : 0)
  }

  @MainActor func width(of line: DiffLine, highlight: Range<Int>?) -> CGFloat {
    guard let highlight else { return width(of: line) }
    let marked = PatchLineFace.unified(line, compact: false)
      .attributedSource(highlight: highlight, font: font, scheme: .light)
    return ceil(marked.size().width) + (line.missingNewline ? 16 : 0)
  }

  func width(of text: String) -> CGFloat {
    if let advance, text.utf8.allSatisfy({ $0 >= 32 && $0 < 127 }) {
      return CGFloat(text.utf8.count) * advance
    }
    if text.rangeOfCharacter(from: .newlines) == nil {
      let value = NSAttributedString(string: text, attributes: [.font: font])
      // Only the advance is needed for horizontal scrolling.
      return CTLineGetTypographicBounds(
        CTLineCreateWithAttributedString(value), nil, nil, nil)
    }
    return text.size(withAttributes: [.font: font]).width
  }
}

#if os(macOS)
  // MARK: - macOS Diff Header

  final class MacDiffHeaderView: NSView, NSMenuDelegate {
    private let glyph = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let path = NSTextField(labelWithString: "")
    private let counts = NSTextField(labelWithString: "")
    private let position = NSTextField(labelWithString: "")
    private let arrows = NSSegmentedControl()
    private let modes = NSPopUpButton(frame: .zero, pullsDown: false)
    private let options = NSPopUpButton(frame: .zero, pullsDown: true)
    private var model: DiffHeader?
    private var reversed = false
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
      super.init(frame: frame)
      name.font = .preferredFont(forTextStyle: .headline)
      path.font = .preferredFont(forTextStyle: .caption1)
      path.textColor = .secondaryLabelColor
      path.isSelectable = true
      name.lineBreakMode = .byTruncatingTail
      path.lineBreakMode = .byTruncatingHead
      glyph.contentTintColor = .secondaryLabelColor
      glyph.setAccessibilityElement(false)
      position.font = .monospacedDigitSystemFont(
        ofSize: NSFont.smallSystemFontSize, weight: .regular)
      position.textColor = .secondaryLabelColor
      position.cell?.wraps = true
      position.cell?.usesSingleLineMode = false
      arrows.segmentCount = 2
      arrows.trackingMode = .momentary
      arrows.target = self
      arrows.action = #selector(moveChange)
      for (index, symbol) in ["chevron.up", "chevron.down"].enumerated() {
        let title =
          index == 0 ? String(localized: "Previous change") : String(localized: "Next change")
        arrows.setImage(
          NSImage(systemSymbolName: symbol, accessibilityDescription: title), forSegment: index)
        arrows.setToolTip(title, forSegment: index)
      }
      for layout in DiffLayoutMode.allCases {
        let item = WorkspaceMenuItem(title: layout.title) { [weak self] in
          self?.model?.choose(layout)
        }
        modes.menu?.addItem(item)
      }
      modes.setAccessibilityLabel(String(localized: "Layout"))
      options.isBordered = false
      options.imagePosition = .imageOnly
      options.addItem(withTitle: "")
      options.item(at: 0)?.image = NSImage(
        systemSymbolName: "ellipsis.circle", accessibilityDescription: nil)
      options.setAccessibilityLabel(String(localized: "File actions"))
      options.toolTip = String(localized: "File actions")
      options.menu?.delegate = self
      for view in [glyph, name, path, counts, position, arrows, modes, options] as [NSView] {
        addSubview(view)
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ next: DiffHeader, direction: InterfaceDirection) {
      if model?.symbol != next.symbol {
        glyph.image = NSImage(systemSymbolName: next.symbol, accessibilityDescription: nil)
      }
      if name.stringValue != next.name { name.stringValue = next.name }
      if path.stringValue != next.path { path.stringValue = next.path }
      if model?.added != next.added || model?.removed != next.removed {
        let value = NSMutableAttributedString()
        func append(_ count: UInt64, prefix: String, color: NSColor) {
          let space = value.length == 0 ? "" : " "
          value.append(
            NSAttributedString(
              string: "\(space)\(prefix)\(count)",
              attributes: [
                .foregroundColor: color,
                .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular),
              ]))
        }
        append(next.added, prefix: "+", color: .systemGreen)
        append(next.removed, prefix: "-", color: .systemRed)
        counts.attributedStringValue = value
      }
      if position.stringValue != next.navigator.label {
        position.stringValue = next.navigator.label
      }
      arrows.isEnabled = next.navigator.total > 0
      modes.selectItem(withTitle: next.mode.title)
      reversed = direction == .rightToLeft
      model = next
      needsLayout = true
    }

    @objc private func moveChange() { model?.move(arrows.selectedSegment == 1) }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
      if arrows.isEnabled, modifiers == [.command, .option],
        event.keyCode == 125 || event.keyCode == 126
      {
        model?.move(event.keyCode == 125)
        return true
      }
      return super.performKeyEquivalent(with: event)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
      guard let items = model?.fileMenu().macMenu else { return }
      while menu.numberOfItems > 1 { menu.removeItem(at: 1) }
      for item in items.items {
        items.removeItem(item)
        menu.addItem(item)
      }
    }

    override func layout() {
      super.layout()
      _ = arrange(width: bounds.width, place: true)
    }

    private func controlSizes(_ controls: [NSView], available: CGFloat) -> ([CGSize], CGFloat) {
      var sizes = controls.map { $0.intrinsicContentSize }
      var controlGap: CGFloat = 8
      let naturalWidth = sizes.reduce(0) { $0 + ceil($1.width) }
      if naturalWidth + controlGap * CGFloat(controls.count - 1) > available {
        controlGap = 4
        let captionWidth = min(
          sizes[1].width,
          available - naturalWidth + sizes[1].width - 4 * CGFloat(controls.count - 1))
        if captionWidth >= 36, let cell = position.cell {
          let box = CGRect(x: 0, y: 0, width: floor(captionWidth), height: 1000)
          sizes[1] = CGSize(width: box.width, height: cell.cellSize(forBounds: box).height)
        }
      }
      return (sizes, controlGap)
    }

    func arrange(width: CGFloat, place: Bool) -> CGFloat {
      let margin: CGFloat = 12
      let gap: CGFloat = 8
      let available = max(0, width - 2 * margin)
      let controls: [NSView] = [counts, position, arrows, modes, options]
      let (sizes, controlGap) = controlSizes(controls, available: available)
      let controlsWidth =
        sizes.reduce(0) { $0 + ceil($1.width) } + controlGap * CGFloat(controls.count - 1)
      let controlHeight = ceil(sizes.map(\.height).max() ?? 0)
      let nameHeight = ceil(name.intrinsicContentSize.height)
      let pathHeight = ceil(path.intrinsicContentSize.height)
      let titleHeight = nameHeight + 1 + pathHeight
      let titleWidth = 24 + max(name.intrinsicContentSize.width, path.intrinsicContentSize.width)
      let inline = titleWidth + gap + controlsWidth <= available
      let textWidth = max(0, available - 24 - (inline ? controlsWidth + gap : 0))
      let firstHeight = inline ? max(titleHeight, controlHeight) : titleHeight
      func frame(
        _ view: NSView, _ leading: CGFloat, _ top: CGFloat, _ viewWidth: CGFloat, _ height: CGFloat
      ) {
        guard place else { return }
        view.frame = CGRect(
          x: reversed ? width - leading - viewWidth : leading, y: top, width: viewWidth,
          height: height)
      }
      let titleY = 8 + floor((firstHeight - titleHeight) / 2)
      frame(glyph, margin, 8 + floor((firstHeight - 16) / 2), min(16, available), 16)
      frame(name, margin + 24, titleY, textWidth, nameHeight)
      frame(path, margin + 24, titleY + nameHeight + 1, textWidth, pathHeight)
      var leading = margin + max(0, available - controlsWidth)
      var top: CGFloat = inline ? 8 + floor((firstHeight - controlHeight) / 2) : 8 + titleHeight + 6
      for (view, size) in zip(controls, sizes) {
        let viewWidth = min(available, ceil(size.width))
        if leading > margin && leading + viewWidth > width - margin + 0.5 {
          leading = margin
          top += controlHeight + 6
        }
        let height = ceil(size.height)
        frame(view, leading, top + floor((controlHeight - height) / 2), viewWidth, height)
        leading += viewWidth + controlGap
      }
      return inline ? firstHeight + 16 : top + controlHeight + 8
    }
  }

  // MARK: - macOS Patch Header

  final class PatchHeader: NSView {
    private let label = NSTextField(labelWithString: "")
    var textWidth: CGFloat { label.intrinsicContentSize.width }
    private var fill = NSColor.clear
    private var rightToLeft = false
    private var scheme: InterfaceScheme?
    var isCurrent = false { didSet { if isCurrent != oldValue { needsDisplay = true } } }
    var leadingInset: CGFloat = 10 { didSet { if leadingInset != oldValue { needsLayout = true } } }
    var trailingInset: CGFloat = 10 {
      didSet { if trailingInset != oldValue { needsLayout = true } }
    }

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

    func show(_ title: String, current: Bool, scheme: InterfaceScheme, rightToLeft: Bool) {
      isCurrent = current
      if self.scheme != scheme {
        self.scheme = scheme
        fill = WorkspaceTheme.hunkBackground(scheme)
        needsDisplay = true
      }
      let font = CodeTypography.shared.nativeFont(size: 11)
      if label.font != font {
        label.font = font
        needsLayout = true
      }
      if label.stringValue != title { label.stringValue = title }
      if self.rightToLeft != rightToLeft {
        self.rightToLeft = rightToLeft
        label.alignment = rightToLeft ? .right : .left
        needsLayout = true
      }
    }

    override func layout() {
      super.layout()
      let height = label.intrinsicContentSize.height
      label.frame = CGRect(
        x: rightToLeft ? trailingInset : leadingInset, y: floor(bounds.midY - height / 2),
        width: max(0, bounds.width - leadingInset - trailingInset), height: height)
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
#endif

#if os(iOS)
  // MARK: - iOS Diff Header

  final class MobileDiffHeaderView: WorkspaceDocumentHeader {
    private let added = WorkspaceLabel(style: .caption, lines: 1)
    private let removed = WorkspaceLabel(style: .caption, lines: 1)
    private let position = WorkspaceLabel(style: .caption, secondary: true, lines: 1)
    private let previous = WorkspaceButton("Previous change", symbol: "chevron.up", iconOnly: true)
    private let forwardButton = WorkspaceButton(
      "Next change", symbol: "chevron.down", iconOnly: true)
    private let modes = WorkspaceMenuButton()
    private let options = WorkspaceMenuButton()
    private var current: DiffHeader?

    func show(_ model: DiffHeader, direction: InterfaceDirection) {
      current = model
      added.textColor = .systemGreen
      removed.textColor = .systemRed
      added.value = "+\(model.added)"
      removed.value = "-\(model.removed)"
      position.value = model.navigator.label
      previous.isEnabled = model.navigator.total > 0
      forwardButton.isEnabled = previous.isEnabled
      previous.invoke = { [weak self] in self?.current?.move(false) }
      forwardButton.invoke = { [weak self] in self?.current?.move(true) }
      modes.show(model.mode.title, symbol: "chevron.down")
      modes.accessibilityLabel = "Layout"
      modes.accessibilityValue = model.mode.title
      modes.commands = { [weak self] in
        guard let current = self?.current else { return [] }
        return DiffLayoutMode.allCases.map { mode in
          WorkspaceCommand(title: mode.title, selected: mode == current.mode) {
            self?.current?.choose(mode)
          }
        }
      }
      options.show("File actions", symbol: "ellipsis.circle", iconOnly: true)
      options.commands = { [weak self] in
        self?.current?.fileMenu().commandGroups.flatMap { $0 } ?? []
      }
      var context = NativeViewContext(view: self)
      context.layoutDirection = direction
      configure(
        symbol: model.symbol, name: model.name, path: model.path,
        actions: [added, removed, position, previous, forwardButton, modes, options],
        context: context)
    }
  }
#endif
