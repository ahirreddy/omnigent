#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
#else
  import UIKit
#endif

/// A heading, paragraph, link, list number, task, code block or table read by VoiceOver.
/// Bullets, quote bars and rules are decorative.
nonisolated struct MessageTextAccessibilityItem: Equatable {
  enum Role: Equatable {
    case heading(level: Int)
    case text
    case link(URL)
    case image
    /// A code block, by its block; its controls go between its label and its code.
    case codeBlock(block: Int)
    /// A table and its native toolbar share a block identifier.
    case table(block: Int)
  }

  var role: Role
  var label: String?
  var value: String?
  /// Where it is in the text, for its frame.
  var range: NSRange
  var children: [Self] = []

  /// The elements of `text`, in reading order; `chrome` names each code block's language.
  static func items(in text: NSAttributedString, chrome: [Int: MessageTextChrome])
    -> [Self]
  {
    var items: [Self] = []
    for paragraph in paragraphs(in: text) {
      // Nothing reads the effective range back.
      let mark =
        unsafe text.attribute(.messageBlock, at: paragraph.location, effectiveRange: nil)
        as? MessageBlockMark
      switch mark?.role {
      case .codeHeader:
        let language = mark.flatMap { chrome[$0.block] }.flatMap { chrome -> String? in
          if case .code(_, let language) = chrome { return CodeLanguageName.label(for: language) }
          return nil
        }
        items.append(
          Self(
            role: .codeBlock(block: mark?.block ?? 0), label: "Code block, \(language ?? "")",
            range: paragraph,
            children: [
              Self(role: .text, value: language, range: paragraph)
            ]))
      case .codeLine:
        guard var block = items.last, case .codeBlock = block.role else { continue }
        let line = text.messageCopyText(in: paragraph)
        if block.children.count < 2 {
          block.children.append(
            Self(role: .text, value: line, range: paragraph))
        } else {
          block.children[1].value = (block.children[1].value ?? "") + "\n" + line
          block.children[1].range = NSUnionRange(block.children[1].range, paragraph)
        }
        block.range = NSUnionRange(block.range, paragraph)
        items[items.count - 1] = block
      case .tableRow:
        let cells = Self.cells(in: paragraph, of: text)
        if let block = mark?.block, var table = items.last, table.role == .table(block: block) {
          table.children += cells
          table.range = NSUnionRange(table.range, paragraph)
          items[items.count - 1] = table
        } else {
          items.append(
            Self(
              role: .table(block: mark?.block ?? 0), range: paragraph, children: cells))
        }
      case .tableToolbar, .rule:
        continue
      case nil:
        items += prose(in: paragraph, of: text)
      }
    }
    return items
  }

  /// Each paragraph's range in `text`, without its line break.
  private static func paragraphs(in text: NSAttributedString) -> [NSRange] {
    var ranges: [NSRange] = []
    var start = 0
    for (offset, unit) in text.string.utf16.enumerated() where unit == 0x0A {
      ranges.append(NSRange(location: start, length: offset - start))
      start = offset + 1
    }
    if start < text.length { ranges.append(NSRange(location: start, length: text.length - start)) }
    return ranges
  }

  /// A paragraph or heading, after its list marker if it has one.
  private static func prose(in paragraph: NSRange, of text: NSAttributedString)
    -> [Self]
  {
    var items: [Self] = []
    var content = paragraph
    let string = text.attributedSubstring(from: paragraph).string
    if string.hasPrefix("\t"), let second = string.dropFirst().firstIndex(of: "\t") {
      let markerLength = string.utf16.distance(from: string.startIndex, to: second) - 1
      let marker = NSRange(location: paragraph.location + 1, length: markerLength)
      // Nothing reads the effective range back.
      let mark =
        unsafe text.attribute(.messageAccessibility, at: marker.location, effectiveRange: nil)
        as? MessageAccessibilityMark
      switch mark?.kind {
      case .number(let number):
        items.append(Self(role: .text, value: number, range: marker))
      case .task(let label):
        items.append(Self(role: .image, label: label, range: marker))
      case .bullet, .heading, nil:
        break
      }
      let skipped = markerLength + 2
      content = NSRange(location: paragraph.location + skipped, length: paragraph.length - skipped)
    }
    let value = text.messageCopyText(in: content)
    guard !value.trimmingCharacters(in: .whitespaces).isEmpty else { return items }
    // Nothing reads the effective range back.
    let heading =
      unsafe text.attribute(.messageAccessibility, at: content.location, effectiveRange: nil)
      as? MessageAccessibilityMark
    if case .heading(let level)? = heading?.kind {
      items.append(
        Self(
          role: .heading(level: level), label: value, value: value, range: content))
      return items
    }
    let links = MessageTextDocument.links(in: text.attributedSubstring(from: content)).map {
      Self(
        role: .link($0.url), label: text.messageCopyText(in: shifted($0.range, by: content)),
        range: shifted($0.range, by: content))
    }
    items.append(
      Self(role: .text, value: value, range: content, children: links))
    return items
  }

  private static func shifted(_ range: NSRange, by base: NSRange) -> NSRange {
    NSRange(location: base.location + range.location, length: range.length)
  }

  /// A table row's cells, split at its tabs; an empty cell reads as nothing.
  private static func cells(in row: NSRange, of text: NSAttributedString)
    -> [Self]
  {
    let units = Array(text.attributedSubstring(from: row).string.utf16)
    // A row whose first column isn't leading starts with a tab to it.
    var start = units.first == 0x09 ? 1 : 0
    var cells: [Self] = []
    for index in start...units.count where index == units.count || units[index] == 0x09 {
      let cell = NSRange(location: row.location + start, length: index - start)
      if cell.length > 0 {
        cells.append(
          Self(
            role: .text, value: text.messageCopyText(in: cell), range: cell))
      }
      start = index + 1
    }
    return cells
  }
}

#if os(macOS)
  /// One element of a message's text on the Mac, its frame where the text laid it out.
  nonisolated final class MessageTextAccessibilityElement: NSAccessibilityElement,
    NSAccessibilityElementProtocol
  {
    let item: MessageTextAccessibilityItem
    private weak var host: MessageTextContentView?
    private var rotorSearch: MessageTextLinkRotorSearch?

    @MainActor init(item: MessageTextAccessibilityItem, host: MessageTextContentView, parent: Any) {
      self.item = item
      self.host = host
      super.init()
      setAccessibilityParent(parent)
      setAccessibilityLabel(item.label)
      setAccessibilityValue(item.value)
      switch item.role {
      case .heading: setAccessibilityRole(NSAccessibility.Role(rawValue: "AXHeading"))
      case .text: setAccessibilityRole(.staticText)
      case .link:
        setAccessibilityRole(.link)
        setAccessibilitySubrole(NSAccessibility.Subrole(rawValue: "AXTextLink"))
      case .image: setAccessibilityRole(.image)
      case .codeBlock: setAccessibilityRole(.group)
      case .table: setAccessibilityRole(.scrollArea)
      }
    }

    // The element protocol, which a rotor's result needs, wants an identifier, if empty.
    override func accessibilityIdentifier() -> String {
      super.accessibilityIdentifier() ?? ""
    }

    // AppKit asks for its frame on the main thread, where the text lays out.
    override func accessibilityFrame() -> NSRect {
      let host = host
      let range = item.range
      return MainActor.assumeIsolated { host?.screenFrame(of: range) ?? .zero }
    }

    override func accessibilityPerformPress() -> Bool {
      guard case .link(let url) = item.role else { return false }
      let host = host
      return MainActor.assumeIsolated {
        guard let openURL = host?.openURL else { return false }
        openURL(url)
        return true
      }
    }

    /// Links the Link rotor can visit.
    func showLinks(_ links: [MessageTextAccessibilityElement]) {
      setAccessibilityChildren(links)
      guard !links.isEmpty else { return }
      let search = MessageTextLinkRotorSearch(links: links)
      rotorSearch = search
      setAccessibilityCustomRotors([
        NSAccessibilityCustomRotor(label: "Link", itemSearchDelegate: search)
      ])
    }
  }

  /// Finds the link before or after the rotor's current one.
  nonisolated final class MessageTextLinkRotorSearch: NSObject,
    NSAccessibilityCustomRotorItemSearchDelegate
  {
    private let links: [NSObject]

    init(links: [NSObject]) {
      self.links = links
    }

    func rotor(
      _ rotor: NSAccessibilityCustomRotor,
      resultFor searchParameters: NSAccessibilityCustomRotor.SearchParameters
    ) -> NSAccessibilityCustomRotor.ItemResult? {
      let current = searchParameters.currentItem?.targetElement as? NSObject
      let index = current.flatMap { current in links.firstIndex { $0 === current } }
      let next: Int
      switch searchParameters.searchDirection {
      case .next: next = (index ?? -1) + 1
      case .previous: next = (index ?? links.count) - 1
      @unknown default: return nil
      }
      guard links.indices.contains(next),
        let target = links[next] as? any NSAccessibilityElementProtocol
      else { return nil }
      return NSAccessibilityCustomRotor.ItemResult(targetElement: target)
    }
  }

  extension MessageTextContentView {
    override func isAccessibilityElement() -> Bool { false }

    // Interleave each block’s controls with the text in reading order.
    // swiftlint:disable:next discouraged_optional_collection
    override func accessibilityChildren() -> [Any]? {
      if accessibilityItemsAreBuilt { return accessibilityItems }
      let items = MessageTextAccessibilityItem.items(in: document.text, chrome: document.chrome)
      accessibilityItems = items.flatMap(accessibilityElements(for:))
      accessibilityItemsAreBuilt = true
      return accessibilityItems
    }

    private func accessibilityElements(for item: MessageTextAccessibilityItem) -> [Any] {
      let element = MessageTextAccessibilityElement(item: item, host: self, parent: self)
      let children = item.children.map {
        MessageTextAccessibilityElement(item: $0, host: self, parent: element)
      }
      switch item.role {
      case .codeBlock(let block):
        let header = chromeViews[block] as? MessageCodeHeaderView
        let controls: [NSView] =
          header.map { [$0.wrapButton, $0.downloadButton, $0.copyButton] } ?? []
        for control in controls { control.setAccessibilityParent(element) }
        // A control view is ignored; its cell is what an assistive client reads.
        let read = unsafe NSAccessibility.unignoredChildren(from: controls)
        element.setAccessibilityChildren(
          Array(children.prefix(1)) + read + Array(children.dropFirst()))
        return [element]
      case .table(let block):
        element.setAccessibilityChildren(children)
        let controls = (chromeViews[block] as? MessageTableControlsView)
        let read = unsafe NSAccessibility.unignoredChildren(
          from: controls?.subviews ?? [])
        return read + [element]
      case .text:
        element.showLinks(children)
        return [element]
      case .heading, .link, .image:
        return [element]
      }
    }

    /// Where `range` of the text is on screen.
    func screenFrame(of range: NSRange) -> CGRect {
      guard let layout = textView.textLayoutManager, let content = layout.textContentManager,
        let start = content.location(content.documentRange.location, offsetBy: range.location),
        let end = content.location(start, offsetBy: range.length),
        let textRange = NSTextRange(location: start, end: end),
        let window = unsafe window
      else { return .zero }
      var union: CGRect?
      layout.enumerateTextSegments(in: textRange, type: .standard) { _, frame, _, _ in
        union = union?.union(frame) ?? frame
        return true
      }
      guard let union else { return .zero }
      return window.convertToScreen(textView.convert(union, to: nil))
    }
  }
#endif

#if os(macOS)
  /// One document's text view, the layers behind its code blocks, tables, quotes and rules, and
  /// the controls over them. It lays out once per width and keeps that layout, so showing it
  /// again draws without typesetting. Table cells and Markdown rows measure it with
  /// ``fittingSize(for:fillsWidth:)``.
  final class MessageTextContentView: NSView, NSTextViewDelegate {
    var copyFileCitation: (@MainActor (String) -> Void)? {
      didSet { for view in overflows.values { view.copyFileCitation = copyFileCitation } }
    }
    private(set) var document: MessageTextDocument
    /// The answer is still streaming: its text changes in place, and its view isn't kept for a
    /// row shown again.
    private(set) var isStreaming: Bool
    let textView: MessageTextKitView
    /// The stack laid out off the main actor that the text view shows, kept alive with it.
    private let prepared: MessageTextPreparedLayout?
    private let layers = MessageTextLayersView()
    /// Each block's control, by block.
    private(set) var chromeViews: [Int: NSView] = [:]
    private var measurements: [CGFloat: Measurement] = [:]
    private(set) var fragmentFit = MessageTextFragmentFit()
    /// The width the text is laid out at.
    private(set) var laidOutWidth: CGFloat?
    /// The width a bubble that hugs its text was measured at, kept while the bubble is narrower.
    private var huggedWidth: CGFloat?
    /// Layout passes run, for tests.
    private(set) var layoutPasses = 0
    private var foundLinkRects: [MessageTextLinkRect] = []
    private var linkRectsAreFound = false
    var openURL: (@MainActor (URL) -> Void)?
    /// Each code block's and table's paragraphs.
    lazy var spans = MessageTextBlockSpan.spans(in: document.text)
    /// Code blocks whose long lines scroll sideways instead of wrapping.
    private var unwrapped: Set<Int> = []
    var wrappingChanged: (() -> Void)?
    /// Blocks whose text is hidden here, drawn by a copy that scrolls sideways.
    var hiddenBlocks: Set<Int> = []
    /// The copies drawing blocks that scroll sideways, by block.
    var overflows: [Int: MessageTextOverflowView] = [:]
    /// The elements accessibility reads, once built (``accessibilityChildren()``).
    var accessibilityItems: [Any] = []
    var accessibilityItemsAreBuilt = false

    /// A size at one width: how tall the text is and how wide its widest line.
    struct Measurement: Equatable {
      var height: CGFloat
      var usedWidth: CGFloat
    }

    /// Below this a proposed width only asks for a minimum; nothing is laid out.
    static let minimumWidth: CGFloat = 40
    /// The width an unconstrained proposal lays out at.
    static let unconstrainedWidth: CGFloat = 10_000
    init(document: MessageTextDocument, isStreaming: Bool = false) {
      self.document = document
      self.isStreaming = isStreaming
      // Text laid out off the main actor comes with its layout; anything else lays out here.
      prepared = document.takePreparedLayout()
      if let prepared {
        let frame = CGRect(x: 0, y: 0, width: prepared.width, height: 0)
        textView = MessageTextKitView(frame: frame, textContainer: prepared.container)
      } else {
        textView = MessageTextKitView(usingTextLayoutManager: true)
      }
      super.init(frame: .zero)
      configureTextView()
      addSubview(layers)
      addSubview(textView)
      // VoiceOver steps through individual blocks, links and controls.
      textView.setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    private func configureTextView() {
      textView.configureForMessage(palette: document.palette)
      textView.delegate = self
      textView.fileMenu = { [weak self] in self?.fileMenu(at: $0) }
      textView.linkAt = { [weak self] point in self?.link(at: point) }
      guard prepared == nil else { return }
      if let container = textView.textLayoutManager?.textContainer {
        container.lineFragmentPadding = 0
        container.widthTracksTextView = false
        container.heightTracksTextView = false
      }
      textView.textContentStorage?.textStorage?.setAttributedString(document.text)
    }

    // MARK: Size

    /// The size to show at a proposed width: the column's width (or the text's, for a bubble
    /// that hugs it) and the text's height there. Each width lays out once.
    func fittingSize(for proposed: CGFloat?, fillsWidth: Bool) -> CGSize {
      guard let proposed, proposed.isFinite else {
        // An ideal size: the text unwrapped, or as last laid out.
        let measured = measurement(for: laidOutWidth ?? Self.unconstrainedWidth)
        return CGSize(width: measured.usedWidth, height: measured.height)
      }
      guard proposed >= Self.minimumWidth else {
        return CGSize(width: max(proposed, 0), height: measurements.values.first?.height ?? 0)
      }
      let measured = measurement(for: proposed)
      if fillsWidth || document.hasWideBlocks {
        huggedWidth = nil
        return CGSize(width: proposed, height: measured.height)
      }
      huggedWidth = proposed
      return CGSize(width: min(proposed, measured.usedWidth), height: measured.height)
    }

    /// The text's size at `width`, laid out on first ask.
    func measurement(for width: CGFloat) -> Measurement {
      if let measured = measurements[width] { return measured }
      return layOut(width: width)
    }

    override func layout() {
      super.layout()
      let width = bounds.width
      guard width >= Self.minimumWidth else { return }
      // A bubble narrower than its measured width keeps that layout: its lines already fit.
      var layoutWidth = width
      if let huggedWidth, let measured = measurements[huggedWidth],
        measured.usedWidth <= width + 0.5
      {
        layoutWidth = huggedWidth
      }
      let measured: Measurement
      if laidOutWidth == layoutWidth, let kept = measurements[layoutWidth] {
        measured = kept
      } else {
        measured = layOut(width: layoutWidth)
      }
      let inset = document.topInset
      let frame = CGRect(
        x: 0, y: inset, width: width, height: max(bounds.height, measured.height) - inset)
      if textView.frame != frame { textView.frame = frame }
      if layers.frame != frame { layers.frame = frame }
    }

    /// Lays the whole text out `width` wide, then places its layers and controls.
    private func layOut(width: CGFloat) -> Measurement {
      guard let layout = textView.textLayoutManager, let container = layout.textContainer else {
        return Measurement(height: 0, usedWidth: 0)
      }
      layoutPasses += 1
      let overflowing = Set(
        spans.compactMap { block, span in
          span.overflows(width: width, wraps: !unwrapped.contains(block)) ? block : nil
        })
      hideText(of: overflowing)
      // The same size again would throw away a layout made off the main actor.
      let size = CGSize(width: width, height: MessageTextPreparedLayout.unlimitedHeight)
      if container.size != size { container.size = size }
      let fit = fragmentFit.measure(
        layout, width: width, closedThrough: isStreaming ? document.tailStart : 0)
      let collector = fit.collector
      let shapes = collector.shapes
      layers.show(shapes, palette: document.palette)
      placeChrome(collector.chromeFrames)
      placeOverflows(overflowing, collector: collector, width: width)
      linkRectsAreFound = false
      laidOutWidth = width
      let measured = Measurement(
        height: (max(fit.height, collector.bottom) + document.topInset).rounded(.up),
        usedWidth: fit.usedWidth.rounded(.up))
      if measurements.count >= 4 { measurements.removeAll() }
      measurements[width] = measured
      return measured
    }

    private func placeChrome(_ frames: [Int: CGRect]) {
      for (block, frame) in frames {
        guard let chrome = document.chrome[block] else { continue }
        let view: NSView
        if let made = chromeViews[block] {
          view = made
        } else {
          view = makeChrome(chrome, block: block)
          chromeViews[block] = view
          addSubview(view)
          // The elements read a block's controls with its text.
          accessibilityItemsAreBuilt = false
        }
        view.frame = frame.offsetBy(dx: 0, dy: document.topInset)
      }
    }

    private func makeChrome(_ chrome: MessageTextChrome, block: Int) -> NSView {
      switch chrome {
      case .code(let code, let language):
        let header = MessageCodeHeaderView(
          language: language, code: code, palette: document.palette)
        header.wrapsLines = !unwrapped.contains(block)
        header.wrapChanged = { [weak self] wraps in self?.setWraps(wraps, block: block) }
        return header
      case .table(let table):
        return MessageTableControlsView(table: table, palette: document.palette)
      }
    }

    // MARK: Blocks that scroll sideways

    /// Wraps a code block's long lines, or has them scroll sideways; the text's height changes.
    func setWraps(_ wraps: Bool, block: Int) {
      guard wraps == unwrapped.contains(block) else { return }
      if wraps { unwrapped.remove(block) } else { unwrapped.insert(block) }
      forgetLayout()
      wrappingChanged?()
    }

    /// Forgets every width's layout, after the text or its wrapping changed; whoever hosts the
    /// view asks its size again.
    private func forgetLayout(unchangedThrough: Int = 0) {
      fragmentFit.keep(through: unchangedThrough)
      measurements.removeAll()
      laidOutWidth = nil
      linkRectsAreFound = false
      accessibilityItemsAreBuilt = false
      needsLayout = true
      invalidateIntrinsicContentSize()
      // AppKit declares `superview` unowned(unsafe); it is only messaged here.
      unsafe superview?.invalidateIntrinsicContentSize()
    }

    // MARK: Links

    /// Each link's rectangle on each line, found once per layout when the pointer first asks.
    /// A link in a block drawn by a copy that scrolls is the copy's.
    var linkRects: [MessageTextLinkRect] {
      if linkRectsAreFound { return foundLinkRects }
      guard let layout = textView.textLayoutManager else { return [] }
      let hiddenRanges = hiddenBlocks.compactMap { spans[$0]?.range }
      let shown = document.links.filter { link in
        !hiddenRanges.contains { NSIntersectionRange($0, link.range).length > 0 }
      }
      foundLinkRects = MessageTextLinkRect.rects(in: layout, links: shown)
      linkRectsAreFound = true
      return foundLinkRects
    }

    func fileMenu(at textPoint: CGPoint) -> NSMenu? {
      guard !document.fileCitations.isEmpty, let layout = textView.textLayoutManager,
        let copyFileCitation
      else { return nil }
      let hidden = hiddenBlocks.compactMap { spans[$0]?.range }
      let visible = document.fileCitations.filter { citation in
        !hidden.contains { NSIntersectionRange($0, citation.range).length > 0 }
      }
      let areas = MessageTextRaster.areas(visible, in: layout, make: MessageTextFileArea.init)
      guard let path = areas.first(where: { $0.rect.contains(textPoint) })?.path else { return nil }
      return FileCitationMenu.menu { copyFileCitation(path) }
    }

    /// The link at `point`, in the text view's coordinates.
    func link(at point: CGPoint) -> URL? {
      linkRects.first { $0.rect.contains(point) }?.url
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
      guard let openURL,
        let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:))
      else { return false }
      openURL(url)
      return true
    }

  }

  extension MessageTextContentView {
    /// Shows `next`, the same answer further on, without making a new view: while it streams,
    /// only the text from the last block on changes, as the parser leaves closed blocks alone;
    /// once it settles, its links and math may change anywhere, so all of it is set again.
    func show(
      _ next: MessageTextDocument, isStreaming streaming: Bool, continuesStream: Bool = true
    ) {
      guard next !== document, let storage = textView.textContentStorage?.textStorage else {
        return
      }
      // A run that didn't change keeps its layout.
      if streaming, continuesStream, next.endsOpen == document.endsOpen,
        next.text.length == document.text.length,
        next.text.isEqual(to: document.text)
      {
        document = next
        return
      }
      let start =
        streaming && continuesStream
        ? MessageTextDocument.unchangedPrefix(of: document, and: next, upTo: storage.length) : 0
      let changed = Set(
        spans.compactMap { block, span in NSMaxRange(span.range) > start ? block : nil })
      for block in changed {
        chromeViews.removeValue(forKey: block)?.removeFromSuperview()
        overflows.removeValue(forKey: block)?.removeFromSuperview()
      }
      hiddenBlocks.subtract(changed)
      unwrapped.subtract(changed)
      let tail = NSRange(location: start, length: next.text.length - start)
      storage.beginEditing()
      storage.replaceCharacters(
        in: NSRange(location: start, length: storage.length - start),
        with: next.text.attributedSubstring(from: tail))
      storage.endEditing()
      document = next
      isStreaming = streaming
      spans = MessageTextBlockSpan.spans(in: next.text)
      forgetLayout(unchangedThrough: start)
    }

  }

  /// A link's rectangle on one line.
  struct MessageTextLinkRect: Equatable {
    var rect: CGRect
    var url: URL

    /// Each of `links`' rectangles on each line, as `layout` laid them out.
    static func rects(in layout: NSTextLayoutManager, links: [(range: NSRange, url: URL)])
      -> [Self]
    {
      guard let content = layout.textContentManager else { return [] }
      var rects: [Self] = []
      for link in links {
        guard
          let start = content.location(
            content.documentRange.location, offsetBy: link.range.location),
          let end = content.location(start, offsetBy: link.range.length),
          let range = NSTextRange(location: start, end: end)
        else { continue }
        layout.enumerateTextSegments(in: range, type: .standard) { _, frame, _, _ in
          // TextKit can repeat the final segment at the document boundary.
          let segment = Self(rect: frame, url: link.url)
          if rects.last != segment { rects.append(segment) }
          return true
        }
      }
      return rects
    }
  }
#endif
