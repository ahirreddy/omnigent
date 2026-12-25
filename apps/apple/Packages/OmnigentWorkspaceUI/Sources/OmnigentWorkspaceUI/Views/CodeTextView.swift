public import Foundation
public import Observation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif
struct CodeTextView: SurfaceScreen {
  let preview: TextPreview, markedLine: UInt64?
  var path = "", review: FileReviewContext?, selectedCommentID: String?
  var comment: (FileTextSpan) -> Void = { _ in }, showComment: (String) -> Void = { _ in }
  var lines: [Substring] {
    var lines = preview.text.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map(Substring.init)
    if preview.text.unicodeScalars.last == "\n" { lines.removeLast() }
    return lines
  }
  var highlighter: SyntaxHighlighter? { preview.skipHighlighting ? nil : preview.language.map(SyntaxHighlighter.init(language:)) }
  func markedIndex(lineCount: Int) -> Int? { markedLine.flatMap(Int.init(exactly:)).flatMap { $0 > 0 && $0 <= lineCount ? $0 - 1 : nil } }
  static func backgroundColor(_ scheme: InterfaceScheme) -> NativeColor { scheme == .dark ? NativeColor.black.withAlphaComponent(0.15) : .white }
  func render(in surface: SourcePane) { surface.show(self) }
  func reviewMenuItems(for number: UInt64, comments: [FileCommentLine], locale: Locale = .current) -> [NativeMenuItem] {
    var items: [NativeMenuItem] = comments.count > 1 ? [
      NativeMenuItem(title: String(localized: "Show Comment", locale: locale),
        children: comments.map { message in NativeMenuItem(title: message.body) { showComment(message.id) } }),
    ] : []
    guard let review, let span = FileTextSpan.line(number, in: preview.text, path: path) else { return items }
    let actions = FileSpanCommand.available(for: span, review: review, comment: comment)
    for (index, command) in actions.enumerated() {
      items.append(NativeMenuItem(title: String(localized: command.title, locale: locale), symbol: command.symbol,
        identifier: command.id, help: String(localized: command.help, locale: locale), separatorBefore: index == 0 && !items.isEmpty, perform: command.perform))
    }
    items.append(NativeMenuItem(title: String(localized: "Copy Line", locale: locale), symbol: "doc.on.doc", separatorBefore: !actions.isEmpty) { Pasteboard.copy(span.text) })
    return items
  }
}
final class SourcePane: WorkspaceSurface {
  private let source = PlatformSourceView()
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(source)
  }
  func show(_ viewer: CodeTextView) {
    source.show(viewer, font: WorkspaceTheme.code, gutterFont: WorkspaceTheme.gutter, lineHeight: WorkspaceTheme.lineHeight, scheme: context.colorScheme, locale: context.locale)
  }
}
/// Persisted code font size, family, and weight for code blocks, files, and diffs.
@Observable public final class CodeTypography {
  /// UserDefaults key for code font size in points.
  public static let sizeKey = "omnigent:code-font-size"
  /// UserDefaults key for code font family name.
  public static let familyKey = "omnigent:code-font-family"
  /// UserDefaults key for code font weight (400 or 500).
  public static let weightKey = "omnigent:code-font-weight"
  /// Default code font size in points.
  public static let defaultSize: Double = 13
  /// Supported code font size range.
  public static let sizes: ClosedRange<Double> = 10...24
  /// Shared device preferences instance.
  public static let shared = CodeTypography()
  /// Code font size in points.
  public var size: Double { didSet { if size != oldValue, !isReloading { defaults.set(size, forKey: Self.sizeKey) } } }
  /// Custom font family name, or empty for the system monospaced font.
  public var family: String {
    didSet {
      guard family != oldValue, !isReloading else { return }
      if family.isEmpty { defaults.removeObject(forKey: Self.familyKey) } else { defaults.set(family, forKey: Self.familyKey) }
    }
  }
  /// Uses medium instead of regular font weight when true.
  public var isHeavier: Bool { didSet { if isHeavier != oldValue, !isReloading { defaults.set(isHeavier ? 500 : 400, forKey: Self.weightKey) } } }
  /// Relative scale compared to `defaultSize`.
  public var scale: Double { size / Self.defaultSize }
  private let defaults: UserDefaults
  @ObservationIgnored private var isReloading = false
  /// Loads persisted code typography preferences from `defaults`.
  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    let stored = defaults.double(forKey: Self.sizeKey)
    (size, family, isHeavier) = (
      Self.sizes.contains(stored) ? stored : Self.defaultSize,
      defaults.string(forKey: Self.familyKey)?.trimmingCharacters(in: .whitespaces) ?? "",
      defaults.integer(forKey: Self.weightKey) == 500)
  }
  /// Reloads preferences from UserDefaults.
  public func reload() {
    let stored = CodeTypography(defaults: defaults)
    isReloading = true
    defer { isReloading = false }
    if size != stored.size { size = stored.size }
    if family != stored.family { family = stored.family }
    if isHeavier != stored.isHeavier { isHeavier = stored.isHeavier }
  }
  /// Returns a platform font matching these preferences at `base` size.
  public func nativeFont(size base: CGFloat) -> NativeFont {
    let points = (base * scale).rounded()
    if !family.isEmpty, let custom = NativeFont(name: family, size: points) { return custom }
    return .monospacedSystemFont(ofSize: points, weight: isHeavier ? .medium : .regular)
  }
}
struct SourceLines {
  var text: [Substring] = [], offsets: [Int] = []
  init(_ lines: [Substring] = []) {
    text = lines
    var offset = 0
    offsets.reserveCapacity(lines.count)
    for line in lines {
      offsets.append(offset)
      offset += line.utf16.count + 1
    }
  }
  func index(at offset: Int) -> Int? { offsets.isEmpty ? nil : offsets.edgeIndex(for: offset) }
  func content(_ index: Int) -> Substring {
    let line = text[index]
    return line.hasSuffix("\r") ? line.dropLast() : line
  }
  func range(of index: Int) -> NSRange { NSRange(location: offsets[index], length: content(index).utf16.count) }
  func range(for mark: SourceCommentMark, on index: Int) -> NSRange? {
    let line = content(index), scalars = line.unicodeScalars
    guard let start = scalars.index(scalars.startIndex, offsetBy: mark.columns.lowerBound, limitedBy: scalars.endIndex),
      let end = scalars.index(start, offsetBy: mark.columns.count, limitedBy: scalars.endIndex) else { return nil }
    return NSRange(location: offsets[index] + line[..<start].utf16.count, length: line[start..<end].utf16.count)
  }
}
struct SourceCommentMark: Equatable {
  let id: String, columns: Range<Int>
  private static let scheme = "workspace-comment"
  static func lines(_ lines: [Substring], comments: [FileCommentLine], selected: String?) -> [Int: [Self]] {
    let positioned = comments.filter { ($0.isOpen || $0.id == selected) && $0.sourceRange != nil }
    guard !positioned.isEmpty else { return [:] }
    var offset: UInt64 = 0, marks: [Int: [Self]] = [:]
    let bounds = lines.map { line in
      let end = offset + UInt64(line.unicodeScalars.count)
      defer { offset = end + 1 }
      return offset..<(line.hasSuffix("\r") ? end - 1 : end)
    }
    for comment in positioned {
      guard let range = comment.sourceRange, let line = comment.line, line > 0, let first = Int(exactly: line - 1), first < lines.count else { continue }
      for index in first..<bounds.count {
        let lineBounds = bounds[index]
        if lineBounds.lowerBound >= range.upperBound { break }
        let visible = range.clamped(to: lineBounds)
        guard !visible.isEmpty else { continue }
        marks[index, default: []].append(Self(id: comment.id, columns: Int(visible.lowerBound - lineBounds.lowerBound)..<Int(visible.upperBound - lineBounds.lowerBound)))
      }
    }
    return marks
  }
  static func link(at index: Int) -> URL? { URL(string: "\(scheme):\(index)") }
  static func comment(for url: URL, in marks: [Self]) -> String? {
    let (prefix, reference) = (scheme + ":", url.absoluteString)
    guard reference.hasPrefix(prefix), let index = Int(reference.dropFirst(prefix.count)), marks.indices.contains(index), reference == "\(prefix)\(index)" else { return nil }
    return marks[index].id
  }
  static func highlightColor(selected: Bool) -> NativeColor { NativeColor.systemYellow.withAlphaComponent(selected ? 0.35 : 0.16) }
  static func apply(_ marks: [Self], to text: inout AttributedString, selected: String?) {
    for (index, mark) in marks.enumerated().reversed() {
      let scalars = text.unicodeScalars
      guard let start = scalars.index(scalars.startIndex, offsetBy: mark.columns.lowerBound, limitedBy: scalars.endIndex),
        let end = scalars.index(start, offsetBy: mark.columns.count, limitedBy: scalars.endIndex) else { continue }
      text[start..<end].link = link(at: index)
      text[start..<end].backgroundColor = highlightColor(selected: mark.id == selected)
    }
  }
}
#if os(macOS)
  typealias PlatformSourceView = MacSourceScrollView
  private final class SourceGutter: NSRulerView {
    weak var owner: MacSourceScrollView?
    var font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular), markedRect: CGRect?, markedColor = NSColor.clear
    private var numbers: [(Int, CGRect)] = [], buttons: [Int: NSButton] = [:], commentIDs: [Int: String] = [:]
    func show(_ numbers: [(Int, CGRect)], badges: [(line: Int, rect: CGRect, comments: [FileCommentLine])]) {
      self.numbers = numbers
      let visible = Set(badges.map(\.line))
      for key in buttons.keys where !visible.contains(key) {
        buttons.removeValue(forKey: key)?.removeFromSuperview()
        commentIDs.removeValue(forKey: key)
      }
      for (line, rect, comments) in badges {
        guard let first = comments.first else { continue }
        let button = buttons[line] ?? {
          let created = NSButton(title: String(line), target: self, action: #selector(openComment(_:)))
          created.image = NSImage(systemSymbolName: "text.bubble.fill", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 9, weight: .regular))
          (created.imagePosition, created.alignment, created.isBordered, created.tag) = (.imageLeading, .right, false, line)
          addSubview(created)
          buttons[line] = created
          return created
        }()
        (button.font, button.frame, commentIDs[line]) = (font, CGRect(x: 0, y: rect.minY, width: ruleThickness - 10, height: rect.height), first.id)
        button.identify("workspace.code.comment.\(line)", label: "\(comments.count) comments on line \(line)")
      }
      needsDisplay = true
    }
    override func drawHashMarksAndLabels(in rect: NSRect) {
      if let markedRect {
        markedColor.setFill()
        rect.intersection(CGRect(x: 0, y: markedRect.minY, width: ruleThickness, height: markedRect.height)).fill()
      }
      let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.tertiaryLabelColor]
      for (number, row) in numbers where row.intersects(rect) {
        let label = NSAttributedString(string: String(number), attributes: attrs), size = label.size()
        label.draw(at: CGPoint(x: ruleThickness - 10 - ceil(size.width), y: row.midY - ceil(size.height) / 2))
      }
    }
    override func menu(for event: NSEvent) -> NSMenu? { owner?.sourceMenu(for: event) }
    @objc private func openComment(_ sender: NSButton) { if let id = commentIDs[sender.tag] { owner?.showComment(id) } }
  }
  final class MacSourceScrollView: NSScrollView, NSTextViewDelegate {
    var locale = Locale.current
    private let storage = NSTextStorage(), layoutEngine = NSLayoutManager(), sourceView: SourceView
    private let container = NSTextContainer(size: CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
    private var viewer: CodeTextView?, lines = SourceLines(), colors: [SyntaxToken: NSColor] = [:]
    private var highlighter: SyntaxHighlighter?, styled = IndexSet(), scheme: InterfaceScheme?, font: NSFont?
    private var comments: [UInt64: [FileCommentLine]] = [:], linkIDs: [URL: String] = [:], marked: Int?
    private var minimumDocumentHeight: CGFloat = 0, pendingReveal = false, updatePending = false
    private var visibleLines = 0..<0, rowElements: [Int: NSAccessibilityElement] = [:], gutter: SourceGutter?
    override init(frame: NSRect) {
      storage.addLayoutManager(layoutEngine)
      layoutEngine.addTextContainer(container)
      layoutEngine.allowsNonContiguousLayout = true
      (container.widthTracksTextView, container.heightTracksTextView, container.lineFragmentPadding) = (false, false, 0)
      sourceView = SourceView(frame: .zero, textContainer: container)
      super.init(frame: frame)
      (hasVerticalScroller, hasHorizontalScroller, autohidesScrollers, borderType) = (true, true, true, .noBorder)
      (sourceView.isEditable, sourceView.isSelectable, sourceView.isRichText, sourceView.isAutomaticLinkDetectionEnabled,
        sourceView.importsGraphics, sourceView.drawsBackground, sourceView.isHorizontallyResizable, sourceView.isVerticallyResizable,
        sourceView.textContainerInset, sourceView.maxSize, sourceView.delegate, sourceView.linkTextAttributes, sourceView.owner, documentView) = (
        false, true, true, false, false, false, true, true, CGSize(width: 0, height: 6),
        CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude), self, [:], self, sourceView)
      sourceView.setAccessibilityLabel("Source code")
      let ruler = SourceGutter(scrollView: self, orientation: .verticalRuler)
      (ruler.owner, ruler.clientView, gutter, verticalRulerView, hasVerticalRuler, hasHorizontalRuler, rulersVisible) = (self, sourceView, ruler, ruler, true, false, true)
      contentView.postsBoundsChangedNotifications = true
      NotificationCenter.default.addObserver(self, selector: #selector(viewportChanged), name: NSView.boundsDidChangeNotification, object: contentView)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    func show(_ viewer: CodeTextView, font nextFont: NSFont, gutterFont: NSFont, lineHeight: CGFloat, scheme: InterfaceScheme, locale: Locale = .current) {
      let previous = self.viewer, newText = previous?.preview.text != viewer.preview.text
      (self.locale, self.viewer) = (locale, viewer)
      let styleChanged = newText || self.scheme != scheme || font != nextFont
        || previous?.preview.language != viewer.preview.language || previous?.preview.skipHighlighting != viewer.preview.skipHighlighting
      if newText {
        visibleLines = 0..<0
        rowElements.removeAll()
        lines = SourceLines(viewer.lines)
      }
      if styleChanged { applyStyle(viewer, font: nextFont, gutterFont: gutterFont, lineHeight: lineHeight, scheme: scheme, newText: newText) }
      if styleChanged || previous?.review?.comments != viewer.review?.comments || previous?.selectedCommentID != viewer.selectedCommentID {
        comments = viewer.review?.commentsByLine ?? [:]
        updateLinks(for: viewer)
      }
      if newText || previous?.markedLine != viewer.markedLine {
        marked = viewer.markedIndex(lineCount: lines.text.count)
        pendingReveal = marked != nil
      }
      viewportChanged()
    }
    private func applyStyle(_ viewer: CodeTextView, font nextFont: NSFont, gutterFont: NSFont, lineHeight: CGFloat, scheme: InterfaceScheme, newText: Bool) {
      (self.scheme, font, highlighter, backgroundColor) = (scheme, nextFont, viewer.highlighter, CodeTextView.backgroundColor(scheme))
      styled.removeAll()
      colors.removeAll()
      if let gutter { (gutter.font, gutter.ruleThickness) = (gutterFont, CGFloat(max(2, String(lines.text.count).count)) * 7.5 + 22) }
      let paragraph = NSMutableParagraphStyle()
      paragraph.minimumLineHeight = lineHeight
      minimumDocumentHeight = CGFloat(lines.text.count) * lineHeight + 2 * sourceView.textContainerInset.height
      let attrs: [NSAttributedString.Key: Any] = [.font: nextFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph]
      if newText { storage.setAttributedString(NSAttributedString(string: viewer.preview.text, attributes: attrs)) }
      else { storage.setAttributes(attrs, range: NSRange(location: 0, length: storage.length)) }
      layoutEngine.removeTemporaryAttribute(.foregroundColor, forCharacterRange: NSRange(location: 0, length: storage.length))
    }
    private func updateLinks(for viewer: CodeTextView) {
      let whole = NSRange(location: 0, length: storage.length)
      storage.beginEditing()
      if !linkIDs.isEmpty {
        storage.removeAttribute(.link, range: whole)
        storage.removeAttribute(.backgroundColor, range: whole)
      }
      linkIDs.removeAll()
      for (index, rowMarks) in SourceCommentMark.lines(lines.text, comments: viewer.review?.comments ?? [], selected: viewer.selectedCommentID) {
        for (ordinal, mark) in rowMarks.enumerated().reversed() {
          guard let range = lines.range(for: mark, on: index), let url = URL(string: "workspace-comment:\(index)/\(ordinal)") else { continue }
          linkIDs[url] = mark.id
          storage.addAttributes([.link: url, .backgroundColor: SourceCommentMark.highlightColor(selected: mark.id == viewer.selectedCommentID)], range: range)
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
    private func updateViewport() {
      updatePending = false
      guard contentSize.width > 0, contentSize.height > 0 else { return }
      let minimumSize = CGSize(width: contentSize.width, height: max(contentSize.height, minimumDocumentHeight))
      if sourceView.minSize != minimumSize { sourceView.minSize = minimumSize }
      revealMarkedLineIfNeeded()
      let origin = sourceView.textContainerOrigin
      var visible = sourceView.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
      (visible.size.width, visible.origin.x) = (max(1, visible.maxX), 0)
      let range = unsafe layoutEngine.characterRange(forGlyphRange: layoutEngine.glyphRange(forBoundingRect: visible, in: container), actualGlyphRange: nil)
      guard let start = lines.index(at: range.location), let end = lines.index(at: NSMaxRange(range)) else { return }
      visibleLines = start..<(end + 1)
      if !rowElements.isEmpty { rowElements = rowElements.filter { visibleLines.contains($0.key) } }
      var (badges, numbers): ([(Int, CGRect, [FileCommentLine])], [(Int, CGRect)]) = ([], [])
      for index in start...end {
        styleLine(index)
        if let gutter {
          let converted = gutter.convert(lineRect(index), from: sourceView)
          let position = CGRect(x: 0, y: converted.minY, width: gutter.ruleThickness, height: converted.height)
          if let entries = comments[UInt64(index + 1)] { badges.append((index + 1, position, entries)) } else { numbers.append((index + 1, position)) }
        }
      }
      sourceView.markedRect = marked.flatMap { visibleLines.contains($0) ? lineRect($0) : nil }
      if let scheme { sourceView.markedColor = WorkspaceTheme.matchBackground(scheme) }
      if let gutter {
        (gutter.markedRect, gutter.markedColor) = (sourceView.markedRect.map { gutter.convert($0, from: sourceView) }, sourceView.markedColor)
        gutter.show(numbers, badges: badges)
      }
      sourceView.needsDisplay = true
    }
    private func revealMarkedLineIfNeeded() {
      guard pendingReveal, let marked else { return }
      pendingReveal = false
      layoutEngine.ensureLayout(forCharacterRange: NSRange(location: 0, length: min(storage.length, lines.offsets[marked] + 1)))
      let (rect, current) = (lineRect(marked), contentView.bounds)
      contentView.scroll(to: contentView.constrainBoundsRect(CGRect(origin: CGPoint(x: current.minX, y: rect.midY - current.height / 2), size: current.size)).origin)
      reflectScrolledClipView(contentView)
    }
    private func lineRect(_ index: Int) -> CGRect {
      let (offset, origin) = (lines.offsets[index], sourceView.textContainerOrigin)
      let rect = offset >= storage.length ? layoutEngine.extraLineFragmentRect
        : unsafe layoutEngine.lineFragmentRect(forGlyphAt: layoutEngine.glyphIndexForCharacter(at: offset), effectiveRange: nil)
      return rect.offsetBy(dx: origin.x, dy: origin.y)
    }
    private func styleLine(_ index: Int) {
      guard let highlighter, let scheme, !styled.contains(index) else { return }
      styled.insert(index)
      let lineRange = lines.range(of: index)
      for span in highlighter.spans(in: String(lines.content(index))) where span.range.lowerBound >= 0 && span.range.upperBound <= lineRange.length {
        let color = colors[span.token] ?? WorkspaceTheme.tokenColor(span.token, scheme)
        colors[span.token] = color
        layoutEngine.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: NSRange(location: lineRange.location + span.range.lowerBound, length: span.range.count))
      }
    }
    fileprivate func accessibleLines() -> [NSAccessibilityElement] {
      visibleLines.compactMap { index in
        let rect = lineRect(index).intersection(sourceView.visibleRect)
        guard !rect.isEmpty else { return nil }
        let element = rowElements[index] ?? {
          let created = NSAccessibilityElement()
          created.setAccessibilityRole(.staticText)
          created.setAccessibilityParent(sourceView)
          created.setAccessibilityIdentifier("workspace.code.line.\(index + 1)")
          created.setAccessibilityValue(String(lines.content(index)))
          rowElements[index] = created
          return created
        }()
        unsafe element.setAccessibilityFrame(NSAccessibility.screenRect(fromView: sourceView, rect: rect))
        return element
      }
    }
    func sourceMenu(for event: NSEvent) -> NSMenu? {
      guard let viewer, viewer.review != nil else { return nil }
      let point = sourceView.convert(event.locationInWindow, from: nil)
      guard let index = lines.index(at: sourceView.characterIndexForInsertion(at: point)) else { return nil }
      let rect = lineRect(index)
      guard point.y >= rect.minY, point.y < rect.maxY else { return nil }
      let number = UInt64(index + 1), items = viewer.reviewMenuItems(for: number, comments: comments[number] ?? [], locale: locale)
      return items.isEmpty ? nil : NativeMenu.makeNSMenu(items)
    }
    func showComment(_ id: String) { viewer?.showComment(id) }
  }
  private final class SourceView: NSTextView {
    weak var owner: MacSourceScrollView?
    var markedRect: CGRect?, markedColor = NSColor.clear
    override func draw(_ dirtyRect: NSRect) {
      if let markedRect, markedRect.intersects(dirtyRect) {
        markedColor.setFill()
        dirtyRect.intersection(CGRect(x: dirtyRect.minX, y: markedRect.minY, width: dirtyRect.width, height: markedRect.height)).fill()
      }
      super.draw(dirtyRect)
    }
    override func accessibilityChildren() -> [Any] { (super.accessibilityChildren() ?? []) + (owner?.accessibleLines() ?? []) }
    override func menu(for event: NSEvent) -> NSMenu? { owner?.sourceMenu(for: event) ?? super.menu(for: event) }
  }
#endif
