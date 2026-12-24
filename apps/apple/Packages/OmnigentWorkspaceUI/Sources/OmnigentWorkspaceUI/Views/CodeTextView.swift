public import Foundation
public import Observation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Lines with a gutter, rendered lazily so a long file scrolls smoothly. With a review context,
/// lines with comments show a marker in the gutter and every line's context menu offers
/// Comment, Attach to Agent and Ask About This (a long press on touch screens).
struct CodeTextView: WorkspaceScreen {
  let preview: TextPreview
  let markedLine: UInt64?
  var path = ""
  var review: FileReviewContext?
  var selectedCommentID: String?
  /// Opens the comment composer for a span.
  var comment: (FileTextSpan) -> Void = { _ in }
  /// Shows a comment in the comments panel (a gutter marker's tap).
  var showComment: (String) -> Void = { _ in }

  /// Split on `\n` scalars, so CRLF lines (one `Character` each) split too.
  var lines: [Substring] {
    var lines = preview.text.unicodeScalars
      .split(separator: "\n", omittingEmptySubsequences: false).map(Substring.init)
    if preview.text.unicodeScalars.last == "\n" { lines.removeLast() }
    return lines
  }

  func makeView() -> NativeView {
    let pane = SourcePane(frame: .zero)
    update(pane)
    return pane
  }

  func update(_ view: NativeView, context: NativeViewContext?) {
    guard let pane = view as? SourcePane else { return }
    pane.bind(context) { [weak pane] in
      pane?.show(
        SourcePresentation(
          viewer: self, font: CodeTypography.shared.nativeFont(size: 12),
          gutterFont: CodeTypography.shared.nativeFont(size: 11),
          lineHeight: WorkspaceTheme.lineHeight))
    }
  }

  func reviewCommands(for line: UInt64) -> (actions: [FileSpanCommand], span: FileTextSpan)? {
    guard let review, let span = FileTextSpan.line(line, in: preview.text, path: path) else {
      return nil
    }
    return (FileSpanCommand.available(for: span, review: review, comment: comment), span)
  }
}

struct SourcePresentation {
  let viewer: CodeTextView
  let font: NativeFont
  let gutterFont: NativeFont
  let lineHeight: CGFloat
}

private final class SourcePane: WorkspaceSurface {
  #if os(macOS)
    private let source = MacSourceScrollView()
  #else
    private let source = MobileSourceList()
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(source)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(_ presentation: SourcePresentation) {
    #if os(macOS)
      source.locale = context.locale
    #endif
    source.show(presentation, scheme: context.colorScheme)
  }

  override func placeContents() { source.place(in: bounds) }
}

// MARK: - Typography

/// Settings › Appearance › Code typography, under the web's keys: the code font's size, family
/// and weight for code blocks, files and diffs. Views read ``nativeFont(size:)`` in their bodies, so a
/// change redraws them.
@Observable
public final class CodeTypography {
  /// `omnigent:code-font-size`: points.
  public static let sizeKey = "omnigent:code-font-size"
  /// `omnigent:code-font-family`: a font family name; empty for the system monospaced font.
  public static let familyKey = "omnigent:code-font-family"
  /// `omnigent:code-font-weight`: 400 or 500.
  public static let weightKey = "omnigent:code-font-weight"
  /// The web's default size, which every view's own size is relative to.
  public static let defaultSize: Double = 13
  /// Sizes Settings offers.
  public static let sizes: ClosedRange<Double> = 10...24

  /// The device's preferences.
  public static let shared = CodeTypography()

  /// The code font size, in points.
  public var size: Double {
    didSet { if size != oldValue, !isReloading { defaults.set(size, forKey: Self.sizeKey) } }
  }
  /// A font family; empty uses the system monospaced font.
  public var family: String {
    didSet {
      guard family != oldValue, !isReloading else { return }
      if family.isEmpty {
        defaults.removeObject(forKey: Self.familyKey)
      } else {
        defaults.set(family, forKey: Self.familyKey)
      }
    }
  }
  /// Medium instead of regular weight.
  public var isHeavier: Bool {
    didSet {
      if isHeavier != oldValue, !isReloading {
        defaults.set(isHeavier ? 500 : 400, forKey: Self.weightKey)
      }
    }
  }

  private let defaults: UserDefaults
  @ObservationIgnored private var isReloading = false

  /// Loads the preferences; values out of range read as the defaults.
  /// - Parameter defaults: The store.
  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    let stored = defaults.double(forKey: Self.sizeKey)
    size = Self.sizes.contains(stored) ? stored : Self.defaultSize
    family = defaults.string(forKey: Self.familyKey)?.trimmingCharacters(in: .whitespaces) ?? ""
    isHeavier = defaults.integer(forKey: Self.weightKey) == 500
  }

  /// Rereads the store after its keys changed underneath (an import or reset), leaving an unset
  /// key unset.
  public func reload() {
    let stored = CodeTypography(defaults: defaults)
    isReloading = true
    defer { isReloading = false }
    if size != stored.size { size = stored.size }
    if family != stored.family { family = stored.family }
    if isHeavier != stored.isHeavier { isHeavier = stored.isHeavier }
  }

  /// How much larger than the default the code font is.
  public var scale: Double { size / Self.defaultSize }

  /// The same settings in a platform text control.
  public func nativeFont(size base: CGFloat) -> NativeFont {
    let points = (base * scale).rounded()
    let weight: NativeFont.Weight = isHeavier ? .medium : .regular
    if !family.isEmpty, let custom = NativeFont(name: family, size: points) { return custom }
    return .monospacedSystemFont(ofSize: points, weight: weight)
  }
}

// MARK: - Source Lines

/// Source lines retain their original UTF-16 positions, including CRLF terminators.
struct SourceLines {
  var text: [Substring] = []
  var offsets: [Int] = []

  init(_ lines: [Substring] = []) {
    text = lines
    var offset = 0
    offsets.reserveCapacity(lines.count)
    for line in lines {
      offsets.append(offset)
      offset += line.utf16.count + 1
    }
  }

  func index(at offset: Int) -> Int? {
    guard !offsets.isEmpty else { return nil }
    var lower = 0
    var upper = offsets.count
    while lower < upper {
      let middle = lower + (upper - lower) / 2
      if offsets[middle] <= offset { lower = middle + 1 } else { upper = middle }
    }
    return max(0, lower - 1)
  }

  func content(_ index: Int) -> Substring {
    let line = text[index]
    return line.hasSuffix("\r") ? line.dropLast() : line
  }

  func range(of index: Int) -> NSRange {
    NSRange(location: offsets[index], length: content(index).utf16.count)
  }

  func range(for mark: SourceCommentMark, on index: Int) -> NSRange? {
    let line = content(index)
    let scalars = line.unicodeScalars
    guard
      let start = scalars.index(
        scalars.startIndex, offsetBy: mark.columns.lowerBound, limitedBy: scalars.endIndex),
      let end = scalars.index(start, offsetBy: mark.columns.count, limitedBy: scalars.endIndex)
    else { return nil }
    return NSRange(
      location: offsets[index] + line[..<start].utf16.count, length: line[start..<end].utf16.count
    )
  }
}

// MARK: - Comment Marks

/// A part of a comment's source range visible on one line, in Unicode scalar columns.
struct SourceCommentMark: Equatable {
  let id: String
  let columns: Range<Int>

  /// Splits marks at line breaks without adding work to an uncommented file.
  static func lines(_ lines: [Substring], comments: [FileCommentLine], selected: String?) -> [Int:
    [Self]]
  {
    let positioned = comments.filter { ($0.isOpen || $0.id == selected) && $0.sourceRange != nil }
    guard !positioned.isEmpty else { return [:] }
    var offset: UInt64 = 0
    let bounds = lines.map { line in
      let end = offset + UInt64(line.unicodeScalars.count)
      defer { offset = end + 1 }
      return offset..<(line.hasSuffix("\r") ? end - 1 : end)
    }
    var marks: [Int: [Self]] = [:]
    for comment in positioned {
      guard let range = comment.sourceRange, let line = comment.line, line > 0,
        let first = Int(exactly: line - 1), first < lines.count
      else { continue }
      for index in first..<bounds.count {
        let line = bounds[index]
        if line.lowerBound >= range.upperBound { break }
        let visible = range.clamped(to: line)
        guard !visible.isEmpty else { continue }
        let start = Int(visible.lowerBound - line.lowerBound)
        let end = Int(visible.upperBound - line.lowerBound)
        marks[index, default: []].append(Self(id: comment.id, columns: start..<end))
      }
    }
    return marks
  }

  private static let scheme = "workspace-comment"

  static func link(at index: Int) -> URL? { URL(string: "\(scheme):\(index)") }

  /// Resolves only links assigned to this line's own comment ranges.
  static func comment(for url: URL, in marks: [Self]) -> String? {
    // These links have an opaque resource identifier; URL.path() can be empty.
    let prefix = scheme + ":"
    let reference = url.absoluteString
    guard reference.hasPrefix(prefix), let index = Int(reference.dropFirst(prefix.count)),
      marks.indices.contains(index), reference == "\(prefix)\(index)"
    else {
      return nil
    }
    return marks[index].id
  }

  static func apply(_ marks: [Self], to text: inout AttributedString, selected: String?) {
    // Where two ranges overlap, a click selects the first comment as in the web viewer.
    for (index, mark) in marks.enumerated().reversed() {
      let scalars = text.unicodeScalars
      guard
        let start = scalars.index(
          scalars.startIndex, offsetBy: mark.columns.lowerBound, limitedBy: scalars.endIndex),
        let end = scalars.index(start, offsetBy: mark.columns.count, limitedBy: scalars.endIndex)
      else { continue }
      text[start..<end].link = link(at: index)
      text[start..<end].backgroundColor = NativeColor.systemYellow.withAlphaComponent(
        mark.id == selected ? 0.35 : 0.16)
    }
  }
}

#if os(macOS)
  // MARK: - macOS Gutter

  private final class SourceGutter: NSRulerView {
    struct Badge {
      let line: Int
      let rect: CGRect
      let comments: [FileCommentLine]
    }

    weak var owner: MacSourceScrollView?
    var font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    var markedRect: CGRect?
    var markedColor = NSColor.clear
    private var numbers: [(Int, CGRect)] = []
    private var buttons: [Int: NSButton] = [:]
    private var commentIDs: [Int: String] = [:]

    func show(_ numbers: [(Int, CGRect)], badges: [Badge]) {
      self.numbers = numbers
      let visible = Set(badges.map(\.line))
      for key in buttons.keys where !visible.contains(key) {
        buttons.removeValue(forKey: key)?.removeFromSuperview()
        commentIDs.removeValue(forKey: key)
      }
      for badge in badges {
        let line = badge.line
        let comments = badge.comments
        guard let first = comments.first else { continue }
        let button: NSButton
        if let existing = buttons[line] {
          button = existing
        } else {
          button = NSButton(title: String(line), target: self, action: #selector(openComment(_:)))
          button.image = NSImage(
            systemSymbolName: "text.bubble.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .regular))
          button.imagePosition = .imageLeading
          button.alignment = .right
          button.isBordered = false
          button.tag = line
          addSubview(button)
          buttons[line] = button
        }
        button.font = font
        button.setAccessibilityLabel("\(comments.count) comments on line \(line)")
        button.setAccessibilityIdentifier("workspace.code.comment.\(line)")
        button.frame = CGRect(
          x: 0, y: badge.rect.minY, width: ruleThickness - 10, height: badge.rect.height)
        commentIDs[line] = first.id
      }
      needsDisplay = true
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
      if let markedRect {
        markedColor.setFill()
        rect.intersection(
          CGRect(x: 0, y: markedRect.minY, width: ruleThickness, height: markedRect.height)
        ).fill()
      }
      let attrs: [NSAttributedString.Key: Any] = [
        .font: font, .foregroundColor: NSColor.tertiaryLabelColor,
      ]
      for (number, row) in numbers where row.intersects(rect) {
        let label = NSAttributedString(string: String(number), attributes: attrs)
        let size = label.size()
        label.draw(
          at: CGPoint(x: ruleThickness - 10 - ceil(size.width), y: row.midY - ceil(size.height) / 2)
        )
      }
    }

    override func menu(for event: NSEvent) -> NSMenu? { owner?.sourceMenu(for: event) }

    @objc private func openComment(_ sender: NSButton) {
      if let id = commentIDs[sender.tag] { owner?.showComment(id) }
    }
  }

  // MARK: - macOS Source Text

  final class MacSourceScrollView: NSScrollView, NSTextViewDelegate {
    var locale = Locale.current
    private let storage = NSTextStorage()
    private let layoutEngine = NSLayoutManager()
    private let container = NSTextContainer(
      size: CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
    private let sourceView: SourceView
    private var viewer: CodeTextView?
    private var lines = SourceLines()
    private var colors: [SyntaxToken: NSColor] = [:]
    private var highlighter: SyntaxHighlighter?
    private var styled = IndexSet()
    private var scheme: InterfaceScheme?
    private var font: NSFont?
    private var comments: [UInt64: [FileCommentLine]] = [:]
    private var linkIDs: [URL: String] = [:]
    private var marked: Int?
    private var minimumDocumentHeight: CGFloat = 0
    private var pendingReveal = false
    private var updatePending = false
    private var visibleLines = 0..<0
    private var rowElements: [Int: NSAccessibilityElement] = [:]
    private var gutter: SourceGutter?

    override init(frame: NSRect) {
      storage.addLayoutManager(layoutEngine)
      layoutEngine.addTextContainer(container)
      layoutEngine.allowsNonContiguousLayout = true
      container.widthTracksTextView = false
      container.heightTracksTextView = false
      container.lineFragmentPadding = 0
      sourceView = SourceView(frame: .zero, textContainer: container)
      super.init(frame: frame)
      hasVerticalScroller = true
      hasHorizontalScroller = true
      autohidesScrollers = true
      borderType = .noBorder
      sourceView.isEditable = false
      sourceView.isSelectable = true
      sourceView.isRichText = true
      sourceView.isAutomaticLinkDetectionEnabled = false
      sourceView.importsGraphics = false
      sourceView.drawsBackground = false
      sourceView.isHorizontallyResizable = true
      sourceView.isVerticallyResizable = true
      sourceView.maxSize = CGSize(
        width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
      sourceView.textContainerInset = CGSize(width: 0, height: 6)
      sourceView.delegate = self
      sourceView.linkTextAttributes = [:]
      sourceView.setAccessibilityLabel("Source code")
      sourceView.owner = self
      documentView = sourceView
      let ruler = SourceGutter(scrollView: self, orientation: .verticalRuler)
      ruler.owner = self
      ruler.clientView = sourceView
      gutter = ruler
      verticalRulerView = ruler
      hasVerticalRuler = true
      hasHorizontalRuler = false
      rulersVisible = true
      contentView.postsBoundsChangedNotifications = true
      NotificationCenter.default.addObserver(
        self, selector: #selector(viewportChanged), name: NSView.boundsDidChangeNotification,
        object: contentView)
    }

    @available(*, unavailable) required init?(coder: NSCoder) {
      fatalError("init(coder:) is not supported")
    }

    func show(_ next: SourcePresentation, scheme: InterfaceScheme) {
      let previous = viewer
      let viewer = next.viewer
      self.viewer = viewer
      let newText = previous?.preview.text != viewer.preview.text
      let styleChanged =
        newText || self.scheme != scheme || font != next.font
        || previous?.preview.language != viewer.preview.language
        || previous?.preview.skipHighlighting != viewer.preview.skipHighlighting
      if newText {
        visibleLines = 0..<0
        rowElements.removeAll()
        lines = SourceLines(viewer.lines)
      }
      if styleChanged {
        applyStyle(next, scheme: scheme, newText: newText)
      }
      if styleChanged || previous?.review?.comments != viewer.review?.comments
        || previous?.selectedCommentID != viewer.selectedCommentID
      {
        comments = viewer.review?.commentsByLine ?? [:]
        updateLinks(for: viewer)
      }
      if newText || previous?.markedLine != viewer.markedLine {
        marked = viewer.markedLine.flatMap(Int.init(exactly:)).flatMap {
          $0 > 0 && $0 <= lines.text.count ? $0 - 1 : nil
        }
        pendingReveal = marked != nil
      }
      viewportChanged()
    }

    private func applyStyle(_ next: SourcePresentation, scheme: InterfaceScheme, newText: Bool) {
      let viewer = next.viewer
      self.scheme = scheme
      font = next.font
      styled.removeAll()
      colors.removeAll()
      highlighter =
        viewer.preview.skipHighlighting
        ? nil : viewer.preview.language.map { SyntaxHighlighter(language: $0) }
      backgroundColor = scheme == .dark ? NSColor.black.withAlphaComponent(0.15) : .white
      gutter?.font = next.gutterFont
      gutter?.ruleThickness = CGFloat(max(2, String(lines.text.count).count)) * 7.5 + 22
      let paragraph = NSMutableParagraphStyle()
      paragraph.minimumLineHeight = next.lineHeight
      minimumDocumentHeight =
        CGFloat(lines.text.count) * next.lineHeight + 2 * sourceView.textContainerInset.height
      let attrs: [NSAttributedString.Key: Any] = [
        .font: next.font, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph,
      ]
      if newText {
        storage.setAttributedString(
          NSAttributedString(string: viewer.preview.text, attributes: attrs))
      } else {
        storage.setAttributes(attrs, range: NSRange(location: 0, length: storage.length))
      }
      layoutEngine.removeTemporaryAttribute(
        .foregroundColor, forCharacterRange: NSRange(location: 0, length: storage.length))
    }

    private func updateLinks(for viewer: CodeTextView) {
      let whole = NSRange(location: 0, length: storage.length)
      storage.beginEditing()
      if !linkIDs.isEmpty {
        storage.removeAttribute(.link, range: whole)
        storage.removeAttribute(.backgroundColor, range: whole)
      }
      linkIDs.removeAll()
      let marks = SourceCommentMark.lines(
        lines.text, comments: viewer.review?.comments ?? [], selected: viewer.selectedCommentID)
      for (index, marks) in marks {
        for (ordinal, mark) in marks.enumerated().reversed() {
          guard let range = lines.range(for: mark, on: index),
            let url = URL(string: "workspace-comment:\(index)/\(ordinal)")
          else { continue }
          linkIDs[url] = mark.id
          storage.addAttributes(
            [
              .link: url,
              .backgroundColor: NSColor.systemYellow.withAlphaComponent(
                mark.id == viewer.selectedCommentID ? 0.35 : 0.16),
            ], range: range)
        }
      }
      storage.endEditing()
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
      guard let url = link as? URL, let id = linkIDs[url] else { return false }
      viewer?.showComment(id)
      return true
    }

    override func layout() {
      super.layout()
      viewportChanged()
    }

    @objc private func viewportChanged() {
      guard !updatePending else { return }
      updatePending = true
      DispatchQueue.main.async { [weak self] in self?.updateViewport() }
    }

  }

  extension MacSourceScrollView {
    fileprivate func updateViewport() {
      updatePending = false
      guard contentSize.width > 0, contentSize.height > 0 else { return }
      let minimumSize = CGSize(
        width: contentSize.width, height: max(contentSize.height, minimumDocumentHeight))
      if sourceView.minSize != minimumSize { sourceView.minSize = minimumSize }
      revealMarkedLineIfNeeded()
      let origin = sourceView.textContainerOrigin
      var visible = sourceView.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
      visible.size.width = max(1, visible.maxX)
      visible.origin.x = 0
      let glyphs = layoutEngine.glyphRange(forBoundingRect: visible, in: container)
      let range = unsafe layoutEngine.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
      guard let start = lines.index(at: range.location),
        let end = lines.index(at: NSMaxRange(range))
      else { return }
      visibleLines = start..<(end + 1)
      if !rowElements.isEmpty { rowElements = rowElements.filter { visibleLines.contains($0.key) } }
      var badges: [SourceGutter.Badge] = []
      var numbers: [(Int, CGRect)] = []
      for index in start...end {
        styleLine(index)
        let rect = lineRect(index)
        if let gutter {
          let converted = gutter.convert(rect, from: sourceView)
          let position = CGRect(
            x: 0, y: converted.minY, width: gutter.ruleThickness, height: converted.height)
          if let entries = comments[UInt64(index + 1)] {
            badges.append(.init(line: index + 1, rect: position, comments: entries))
          } else {
            numbers.append((index + 1, position))
          }
        }
      }
      sourceView.markedRect = marked.flatMap { visibleLines.contains($0) ? lineRect($0) : nil }
      if let scheme { sourceView.markedColor = WorkspaceTheme.matchBackground(scheme) }
      if let gutter {
        gutter.markedRect = sourceView.markedRect.map { gutter.convert($0, from: sourceView) }
        gutter.markedColor = sourceView.markedColor
        gutter.show(numbers, badges: badges)
      }
      sourceView.needsDisplay = true
    }

    private func revealMarkedLineIfNeeded() {
      guard pendingReveal, let marked else { return }
      pendingReveal = false
      // TextKit estimates positions across unlaid paragraphs until a distant jump needs them.
      layoutEngine.ensureLayout(
        forCharacterRange: NSRange(
          location: 0, length: min(storage.length, lines.offsets[marked] + 1)))
      let rect = lineRect(marked)
      let current = contentView.bounds
      let point = CGPoint(x: current.minX, y: rect.midY - current.height / 2)
      contentView.scroll(
        to: contentView.constrainBoundsRect(CGRect(origin: point, size: current.size)).origin)
      reflectScrolledClipView(contentView)
    }

    private func lineRect(_ index: Int) -> CGRect {
      let offset = lines.offsets[index]
      let origin = sourceView.textContainerOrigin
      if offset >= storage.length {
        return layoutEngine.extraLineFragmentRect.offsetBy(dx: origin.x, dy: origin.y)
      }
      let glyph = layoutEngine.glyphIndexForCharacter(at: offset)
      return unsafe layoutEngine.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).offsetBy(
        dx: origin.x, dy: origin.y)
    }

    private func styleLine(_ index: Int) {
      guard let highlighter, let scheme, !styled.contains(index) else { return }
      styled.insert(index)
      let lineRange = lines.range(of: index)
      for span in highlighter.spans(in: String(lines.content(index))) {
        guard span.range.lowerBound >= 0, span.range.upperBound <= lineRange.length else {
          continue
        }
        let range = NSRange(
          location: lineRange.location + span.range.lowerBound, length: span.range.count)
        let color: NSColor
        if let cached = colors[span.token] {
          color = cached
        } else {
          color = WorkspaceTheme.tokenColor(span.token, scheme)
          colors[span.token] = color
        }
        layoutEngine.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: range)
      }
    }

    fileprivate func accessibleLines() -> [NSAccessibilityElement] {
      visibleLines.compactMap { index in
        let rect = lineRect(index).intersection(sourceView.visibleRect)
        guard !rect.isEmpty else { return nil }
        let element: NSAccessibilityElement
        if let existing = rowElements[index] {
          element = existing
        } else {
          element = NSAccessibilityElement()
          element.setAccessibilityRole(.staticText)
          element.setAccessibilityParent(sourceView)
          element.setAccessibilityIdentifier("workspace.code.line.\(index+1)")
          element.setAccessibilityValue(String(lines.content(index)))
          rowElements[index] = element
        }
        unsafe element.setAccessibilityFrame(
          NSAccessibility.screenRect(fromView: sourceView, rect: rect))
        return element
      }
    }

    func sourceMenu(for event: NSEvent) -> NSMenu? {
      menu(at: sourceView.convert(event.locationInWindow, from: nil))
    }

    private func menu(at point: CGPoint) -> NSMenu? {
      guard let viewer, viewer.review != nil else { return nil }
      let location = sourceView.characterIndexForInsertion(at: point)
      guard let index = lines.index(at: location) else { return nil }
      let rect = lineRect(index)
      guard point.y >= rect.minY, point.y < rect.maxY else { return nil }
      let number = UInt64(index + 1)
      guard let commands = viewer.reviewCommands(for: number) else { return nil }
      let menu = NSMenu()
      if let messages = comments[number], messages.count > 1 {
        let title = String(localized: "Show Comment", locale: locale)
        let choices = NSMenu(title: title)
        for message in messages {
          choices.addItem(WorkspaceMenuItem(title: message.body) { viewer.showComment(message.id) })
        }
        let group = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        group.submenu = choices
        menu.addItem(group)
        menu.addItem(.separator())
      }
      for command in commands.actions {
        let item = WorkspaceMenuItem(
          title: String(localized: command.title, locale: locale),
          symbol: command.symbol, identifier: command.id, perform: command.perform)
        let help = String(localized: command.help, locale: locale)
        item.toolTip = help
        item.setAccessibilityHelp(help)
        menu.addItem(item)
      }
      if !commands.actions.isEmpty { menu.addItem(.separator()) }
      menu.addItem(
        WorkspaceMenuItem(
          title: String(localized: "Copy Line", locale: locale),
          symbol: "doc.on.doc"
        ) { Pasteboard.copy(commands.span.text) })
      return menu
    }

    func showComment(_ id: String) { viewer?.showComment(id) }
  }

  private final class SourceView: NSTextView {
    weak var owner: MacSourceScrollView?
    var markedRect: CGRect?
    var markedColor = NSColor.clear
    override func draw(_ dirtyRect: NSRect) {
      if let markedRect, markedRect.intersects(dirtyRect) {
        markedColor.setFill()
        dirtyRect.intersection(
          CGRect(
            x: dirtyRect.minX, y: markedRect.minY, width: dirtyRect.width, height: markedRect.height
          )
        ).fill()
      }
      super.draw(dirtyRect)
    }
    override func accessibilityChildren() -> [Any] {
      (super.accessibilityChildren() ?? []) + (owner?.accessibleLines() ?? [])
    }

    override func menu(for event: NSEvent) -> NSMenu? {
      owner?.sourceMenu(for: event) ?? super.menu(for: event)
    }
  }
#endif
