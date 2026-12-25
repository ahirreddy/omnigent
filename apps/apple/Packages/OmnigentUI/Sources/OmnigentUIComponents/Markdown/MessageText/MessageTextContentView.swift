#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
#else
  import UIKit
#endif

nonisolated struct MessageTextAccessibilityItem: Equatable {
  enum Role: Equatable {
    case heading(level: Int)
    case text
    case link(URL)
    case image
    case codeBlock(block: Int)
    case table(block: Int)
  }

  var role: Role
  var label: String?
  var value: String?
  var range: NSRange
  var children: [Self] = []

  static func items(in text: NSAttributedString, chrome: [Int: MessageTextChrome]) -> [Self] {
    var items: [Self] = []
    for paragraph in paragraphs(in: text) {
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
            range: paragraph, children: [Self(role: .text, value: language, range: paragraph)]))
      case .codeLine:
        guard var block = items.last, case .codeBlock = block.role else { continue }
        let line = text.messageCopyText(in: paragraph)
        if block.children.count < 2 {
          block.children.append(Self(role: .text, value: line, range: paragraph))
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
            Self(role: .table(block: mark?.block ?? 0), range: paragraph, children: cells))
        }
      case .tableToolbar, .rule: continue
      case nil: items += prose(in: paragraph, of: text)
      }
    }
    return items
  }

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

  private static func prose(in paragraph: NSRange, of text: NSAttributedString) -> [Self] {
    var items: [Self] = []
    var content = paragraph
    let string = text.attributedSubstring(from: paragraph).string
    if string.hasPrefix("\t"), let second = string.dropFirst().firstIndex(of: "\t") {
      let markerLength = string.utf16.distance(from: string.startIndex, to: second) - 1
      let marker = NSRange(location: paragraph.location + 1, length: markerLength)
      let mark =
        unsafe text.attribute(.messageAccessibility, at: marker.location, effectiveRange: nil)
        as? MessageAccessibilityMark
      switch mark?.kind {
      case .number(let number): items.append(Self(role: .text, value: number, range: marker))
      case .task(let label): items.append(Self(role: .image, label: label, range: marker))
      case .bullet, .heading, nil: break
      }
      let skipped = markerLength + 2
      content = NSRange(location: paragraph.location + skipped, length: paragraph.length - skipped)
    }
    let value = text.messageCopyText(in: content)
    guard !value.trimmingCharacters(in: .whitespaces).isEmpty else { return items }
    let heading =
      unsafe text.attribute(.messageAccessibility, at: content.location, effectiveRange: nil)
      as? MessageAccessibilityMark
    if case .heading(let level)? = heading?.kind {
      items.append(Self(role: .heading(level: level), label: value, value: value, range: content))
      return items
    }
    let links = MessageTextDocument.links(in: text.attributedSubstring(from: content)).map {
      let range = NSRange(location: content.location + $0.range.location, length: $0.range.length)
      return Self(role: .link($0.url), label: text.messageCopyText(in: range), range: range)
    }
    items.append(Self(role: .text, value: value, range: content, children: links))
    return items
  }

  private static func cells(in row: NSRange, of text: NSAttributedString) -> [Self] {
    let units = Array(text.attributedSubstring(from: row).string.utf16)
    var start = units.first == 0x09 ? 1 : 0
    var cells: [Self] = []
    for index in start...units.count where index == units.count || units[index] == 0x09 {
      let cell = NSRange(location: row.location + start, length: index - start)
      if cell.length > 0 {
        cells.append(Self(role: .text, value: text.messageCopyText(in: cell), range: cell))
      }
      start = index + 1
    }
    return cells
  }
}

#if os(macOS)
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

    override func accessibilityIdentifier() -> String { super.accessibilityIdentifier() ?? "" }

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

  nonisolated final class MessageTextLinkRotorSearch: NSObject,
    NSAccessibilityCustomRotorItemSearchDelegate
  {
    private let links: [NSObject]
    init(links: [NSObject]) { self.links = links }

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

  final class MessageTextContentView: NSView, NSTextViewDelegate {
    var copyFileCitation: (@MainActor (String) -> Void)? {
      didSet { for view in overflows.values { view.copyFileCitation = copyFileCitation } }
    }
    private(set) var document: MessageTextDocument
    private(set) var isStreaming: Bool
    let textView: MessageTextKitView
    private let prepared: MessageTextPreparedLayout?
    private let layers = MessageTextLayersView()
    private(set) var chromeViews: [Int: NSView] = [:]
    private var measurements: [CGFloat: Measurement] = [:]
    private(set) var fragmentFit = MessageTextFragmentFit()
    private(set) var laidOutWidth: CGFloat?
    private var huggedWidth: CGFloat?
    private(set) var layoutPasses = 0
    private var foundLinkRects: [MessageTextLinkRect] = []
    private var linkRectsAreFound = false
    var openURL: (@MainActor (URL) -> Void)?
    lazy var spans = MessageTextBlockSpan.spans(in: document.text)
    private var unwrapped: Set<Int> = []
    var wrappingChanged: (() -> Void)?
    var hiddenBlocks: Set<Int> = []
    var overflows: [Int: MessageTextOverflowView] = [:]
    var accessibilityItems: [Any] = []
    var accessibilityItemsAreBuilt = false

    struct Measurement: Equatable {
      var height: CGFloat
      var usedWidth: CGFloat
    }

    static let minimumWidth: CGFloat = 40
    static let unconstrainedWidth: CGFloat = 10_000

    init(document: MessageTextDocument, isStreaming: Bool = false) {
      self.document = document
      self.isStreaming = isStreaming
      prepared = document.takePreparedLayout()
      if let prepared {
        textView = MessageTextKitView(
          frame: CGRect(x: 0, y: 0, width: prepared.width, height: 0),
          textContainer: prepared.container)
      } else {
        textView = MessageTextKitView(usingTextLayoutManager: true)
      }
      super.init(frame: .zero)
      configureTextView()
      addSubview(layers)
      addSubview(textView)
      textView.setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func isAccessibilityElement() -> Bool { false }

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
        let read = unsafe NSAccessibility.unignoredChildren(from: controls)
        element.setAccessibilityChildren(
          Array(children.prefix(1)) + read + Array(children.dropFirst()))
        return [element]
      case .table(let block):
        element.setAccessibilityChildren(children)
        let controls = chromeViews[block] as? MessageTableControlsView
        return unsafe NSAccessibility.unignoredChildren(from: controls?.subviews ?? []) + [element]
      case .text:
        element.showLinks(children)
        return [element]
      case .heading, .link, .image:
        return [element]
      }
    }

    func screenFrame(of range: NSRange) -> CGRect {
      guard let layout = textView.textLayoutManager, let window = unsafe window,
        let union = MessageTextKit2.boundingRect(of: range, in: layout)
      else { return .zero }
      return window.convertToScreen(textView.convert(union, to: nil))
    }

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

    func fittingSize(for proposed: CGFloat?, fillsWidth: Bool) -> CGSize {
      guard let proposed, proposed.isFinite else {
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

    func measurement(for width: CGFloat) -> Measurement {
      measurements[width] ?? layOut(width: width)
    }

    override func layout() {
      super.layout()
      let width = bounds.width
      guard width >= Self.minimumWidth else { return }
      var layoutWidth = width
      if let huggedWidth, let measured = measurements[huggedWidth],
        measured.usedWidth <= width + 0.5
      {
        layoutWidth = huggedWidth
      }
      let measured =
        (laidOutWidth == layoutWidth ? measurements[layoutWidth] : nil)
        ?? layOut(width: layoutWidth)
      let inset = document.topInset
      let frame = CGRect(
        x: 0, y: inset, width: width, height: max(bounds.height, measured.height) - inset)
      if textView.frame != frame { textView.frame = frame }
      if layers.frame != frame { layers.frame = frame }
    }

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
      let size = CGSize(width: width, height: MessageTextPreparedLayout.unlimitedHeight)
      if container.size != size { container.size = size }
      let fit = fragmentFit.measure(
        layout, width: width, closedThrough: isStreaming ? document.tailStart : 0)
      let collector = fit.collector
      layers.show(collector.shapes, palette: document.palette)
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

    func setWraps(_ wraps: Bool, block: Int) {
      guard wraps == unwrapped.contains(block) else { return }
      if wraps { unwrapped.remove(block) } else { unwrapped.insert(block) }
      forgetLayout()
      wrappingChanged?()
    }

    private func forgetLayout(unchangedThrough: Int = 0) {
      fragmentFit.keep(through: unchangedThrough)
      measurements.removeAll()
      laidOutWidth = nil
      linkRectsAreFound = false
      accessibilityItemsAreBuilt = false
      needsLayout = true
      invalidateIntrinsicContentSize()
      unsafe superview?.invalidateIntrinsicContentSize()
    }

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

    func link(at point: CGPoint) -> URL? { linkRects.first { $0.rect.contains(point) }?.url }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
      guard let openURL,
        let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:))
      else { return false }
      openURL(url)
      return true
    }

    func show(
      _ next: MessageTextDocument, isStreaming streaming: Bool, continuesStream: Bool = true
    ) {
      guard next !== document, let storage = textView.textContentStorage?.textStorage else {
        return
      }
      if streaming, continuesStream, next.endsOpen == document.endsOpen,
        next.text.length == document.text.length, next.text.isEqual(to: document.text)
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

  struct MessageTextLinkRect: Equatable {
    var rect: CGRect
    var url: URL

    static func rects(in layout: NSTextLayoutManager, links: [(range: NSRange, url: URL)]) -> [Self]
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
          let segment = Self(rect: frame, url: link.url)
          if rects.last != segment { rects.append(segment) }
          return true
        }
      }
      return rects
    }
  }
#endif
