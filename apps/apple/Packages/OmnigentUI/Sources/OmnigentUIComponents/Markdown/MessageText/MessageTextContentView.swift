import OmnigentPlatform

#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
#else
  import UIKit
#endif
private typealias Item = MessageTextAccessibilityItem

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
  var label, value: String?
  var range: NSRange
  var children: [Self] = []
  static func items(in text: AttrStr, chrome: [Int: MTChrome]) -> [Self] {
    var items: [Self] = []
    for para in MessageTextBuilder.lineRanges(in: text.string) where para.location < text.length {
      let mark =
        unsafe text.attribute(.messageBlock, at: para.location, effectiveRange: nil) as? MTMark
      switch mark?.role {
      case .codeHeader:
        let lang = mark.flatMap { chrome[$0.block] }.flatMap { item -> String? in
          if case .code(_, let lang) = item { CodeLanguageName.label(for: lang) } else { nil }
        }
        items.append(
          Self(
            role: .codeBlock(block: mark?.block ?? 0), label: "Code block, \(lang ?? "")",
            range: para, children: [Self(role: .text, value: lang, range: para)]))
      case .codeLine:
        guard var block = items.last, case .codeBlock = block.role else { continue }
        let line = text.messageCopyText(in: para)
        if block.children.count < 2 {
          block.children.append(Self(role: .text, value: line, range: para))
        } else {
          block.children[1].value = (block.children[1].value ?? "") + "\n" + line
          block.children[1].range = NSUnionRange(block.children[1].range, para)
        }
        block.range = NSUnionRange(block.range, para)
        items[items.count - 1] = block
      case .tableRow:
        let cells = Self.cells(in: para, of: text)
        if let block = mark?.block, var table = items.last, table.role == .table(block: block) {
          (table.children, table.range) = (table.children + cells, NSUnionRange(table.range, para))
          items[items.count - 1] = table
        } else {
          items.append(Self(role: .table(block: mark?.block ?? 0), range: para, children: cells))
        }
      case .tableToolbar, .rule: continue
      case nil: items += prose(in: para, of: text)
      }
    }
    return items
  }
  private static func prose(in para: NSRange, of text: AttrStr) -> [Self] {
    var (items, content) = ([] as [Self], para)
    let str = text.attributedSubstring(from: para).string
    if str.hasPrefix("\t"), let second = str.dropFirst().firstIndex(of: "\t") {
      let len = str.utf16.distance(from: str.startIndex, to: second) - 1
      let marker = nsRange(para.location + 1, len)
      let mark =
        unsafe text.attribute(.messageAccessibility, at: marker.location, effectiveRange: nil)
        as? MessageAccessibilityMark
      switch mark?.kind {
      case .number(let num): items.append(Self(role: .text, value: num, range: marker))
      case .task(let label): items.append(Self(role: .image, label: label, range: marker))
      case .bullet, .heading, nil: break
      }
      content = nsRange(para.location + len + 2, para.length - len - 2)
    }
    let val = text.messageCopyText(in: content)
    guard !val.trimmedSpaces.isEmpty else { return items }
    let heading =
      unsafe text.attribute(.messageAccessibility, at: content.location, effectiveRange: nil)
      as? MessageAccessibilityMark
    if case .heading(let level) = heading?.kind {
      return items + [Self(role: .heading(level: level), label: val, value: val, range: content)]
    }
    let links = MsgDoc.links(in: text.attributedSubstring(from: content)).map {
      let rng = nsRange(content.location + $0.range.location, $0.range.length)
      return Self(role: .link($0.url), label: text.messageCopyText(in: rng), range: rng)
    }
    return items + [Self(role: .text, value: val, range: content, children: links)]
  }
  private static func cells(in row: NSRange, of text: AttrStr) -> [Self] {
    let units = Array(text.attributedSubstring(from: row).string.utf16)
    var (start, cells) = (units.first == 0x09 ? 1 : 0, [] as [Self])
    for idx in start...units.count where idx == units.count || units[idx] == 0x09 {
      let cell = nsRange(row.location + start, idx - start)
      if cell.length > 0 {
        cells.append(Self(role: .text, value: text.messageCopyText(in: cell), range: cell))
      }
      start = idx + 1
    }
    return cells
  }
}
#if os(macOS)
  private typealias Elem = MessageTextAccessibilityElement
  private typealias A11yProto = NSAccessibilityElementProtocol
  private typealias RotorDelegate = NSAccessibilityCustomRotorItemSearchDelegate
  nonisolated final class MessageTextAccessibilityElement: NSAccessibilityElement, A11yProto {
    let item: MessageTextAccessibilityItem
    private weak var host: MTContent?
    private var rotorSearch: MessageTextLinkRotorSearch?
    @MainActor init(item: MessageTextAccessibilityItem, host: MTContent, parent: Any) {
      (self.item, self.host) = (item, host)
      super.init()
      setAccessibilityParent(parent)
      setAccessibilityLabel(item.label)
      setAccessibilityValue(item.value)
      switch item.role {
      case .heading: setAccessibilityRole(.init(rawValue: "AXHeading"))
      case .text: setAccessibilityRole(.staticText)
      case .link:
        setAccessibilityRole(.link)
        setAccessibilitySubrole(.init(rawValue: "AXTextLink"))
      case .image: setAccessibilityRole(.image)
      case .codeBlock: setAccessibilityRole(.group)
      case .table: setAccessibilityRole(.scrollArea)
      }
    }
    override func accessibilityIdentifier() -> String { super.accessibilityIdentifier() ?? "" }
    override func accessibilityFrame() -> NSRect {
      let (host, rng) = (host, item.range)
      return MainActor.assumeIsolated { host?.screenFrame(of: rng) ?? .zero }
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
      setAccessibilityCustomRotors([.init(label: "Link", itemSearchDelegate: search)])
    }
  }
  nonisolated final class MessageTextLinkRotorSearch: NSObject, RotorDelegate {
    private let links: [NSObject]
    init(links: [NSObject]) { self.links = links }
    func rotor(
      _ rotor: NSAccessibilityCustomRotor,
      resultFor params: NSAccessibilityCustomRotor.SearchParameters
    ) -> NSAccessibilityCustomRotor.ItemResult? {
      let cur = params.currentItem?.targetElement as? NSObject
      let idx = cur.flatMap { cur in links.firstIndex { $0 === cur } }
      let next =
        params.searchDirection == .next
        ? (idx ?? -1) + 1 : params.searchDirection == .previous ? (idx ?? links.count) - 1 : -1
      guard links.indices.contains(next), let target = links[next] as? any A11yProto else {
        return nil
      }
      return .init(targetElement: target)
    }
  }
  final class MessageTextContentView: NSView, NSTextViewDelegate {
    typealias Measurement = MessageTextSize
    var copyFileCitation: (@MainActor (String) -> Void)? {
      didSet { for view in overflows.values { view.copyFileCitation = copyFileCitation } }
    }
    private(set) var document: MsgDoc
    private(set) var isStreaming: Bool
    let textView: MessageTextKitView
    private let prepared: MessageTextPreparedLayout?
    private let layers = MessageTextLayersView()
    private(set) var chromeViews: [Int: NSView] = [:]
    private var (measurements, huggedWidth) = ([:] as [CGFloat: Measurement], nil as CGFloat?)
    private(set) var fragmentFit = MessageTextFragmentFit()
    private(set) var laidOutWidth: CGFloat?
    private(set) var layoutPasses = 0
    private var (foundLinkRects, linkRectsAreFound) = ([] as [MessageTextLinkArea], false)
    private var unwrapped: Set<Int> = []
    var (openURL, wrappingChanged) = (nil as (@MainActor (URL) -> Void)?, nil as (() -> Void)?)
    lazy var spans = MTSpan.spans(in: document.text)
    var (hiddenBlocks, overflows) = (Set<Int>(), [:] as [Int: MessageTextOverflowView])
    private var (accessibilityItems, accessibilityItemsAreBuilt) = ([] as [Any], false)
    static let (minimumWidth, unconstrainedWidth): (CGFloat, CGFloat) = (40, 10_000)
    override var isFlipped: Bool { true }
    init(document: MsgDoc, isStreaming: Bool = false) {
      (self.document, self.isStreaming) = (document, isStreaming)
      prepared = document.takePreparedLayout()
      textView =
        prepared.map { .init(frame: cgRect(0, 0, $0.width, 0), textContainer: $0.container) }
        ?? .init(usingTextLayoutManager: true)
      super.init(frame: .zero)
      textView.configureForMessage(palette: document.palette)
      textView.delegate = self
      textView.fileMenu = { [weak self] in self?.fileMenu(at: $0) }
      textView.linkAt = { [weak self] in self?.link(at: $0) }
      if prepared == nil {
        textView.textLayoutManager?.textContainer?.configureForMessageText()
        textView.textContentStorage?.textStorage?.setAttributedString(document.text)
      }
      addSubviews([layers, textView])
      textView.setAccessibilityElement(false)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    override func isAccessibilityElement() -> Bool { false }
    // swiftlint:disable:next discouraged_optional_collection
    override func accessibilityChildren() -> [Any]? {
      if !accessibilityItemsAreBuilt {
        let items = Item.items(in: document.text, chrome: document.chrome)
        accessibilityItems = items.flatMap(accessibilityElements(for:))
        accessibilityItemsAreBuilt = true
      }
      return accessibilityItems
    }
    private func accessibilityElements(for item: Item) -> [Any] {
      let elem = Elem(item: item, host: self, parent: self)
      let children = item.children.map { Elem(item: $0, host: self, parent: elem) }
      switch item.role {
      case .codeBlock(let block):
        let ctrls: [NSView] =
          (chromeViews[block] as? CodeHdr).map {
            [$0.wrapButton, $0.downloadButton, $0.copyButton]
          }
          ?? []
        for ctrl in ctrls { ctrl.setAccessibilityParent(elem) }
        elem.setAccessibilityChildren(
          Array(children.prefix(1)) + (unsafe NSAccessibility.unignoredChildren(from: ctrls))
            + Array(children.dropFirst()))
        return [elem]
      case .table(let block):
        elem.setAccessibilityChildren(children)
        let btns = (chromeViews[block] as? TableCtrls)?.subviews ?? []
        return (unsafe NSAccessibility.unignoredChildren(from: btns)) + [elem]
      case .text:
        elem.showLinks(children)
        return [elem]
      case .heading, .link, .image: return [elem]
      }
    }
    func screenFrame(of range: NSRange) -> CGRect {
      guard let layout = textView.textLayoutManager, let win = unsafe window,
        let union = MTKit2.boundingRect(of: range, in: layout)
      else { return .zero }
      return win.convertToScreen(textView.convert(union, to: nil))
    }
    func fittingSize(for proposed: CGFloat?, fillsWidth: Bool) -> CGSize {
      guard let proposed, proposed.isFinite else {
        let fit = measurement(for: laidOutWidth ?? Self.unconstrainedWidth)
        return cgSize(fit.usedWidth, fit.height)
      }
      guard proposed >= Self.minimumWidth else {
        return cgSize(max(proposed, 0), measurements.values.first?.height ?? 0)
      }
      let measured = measurement(for: proposed)
      if fillsWidth || document.hasWideBlocks {
        huggedWidth = nil
        return cgSize(proposed, measured.height)
      }
      huggedWidth = proposed
      return cgSize(min(proposed, measured.usedWidth), measured.height)
    }
    func measurement(for width: CGFloat) -> Measurement {
      measurements[width] ?? layOut(width: width)
    }
    override func layout() {
      super.layout()
      let wid = bounds.width
      guard wid >= Self.minimumWidth else { return }
      let hugged = huggedWidth.flatMap {
        measurements[$0]?.usedWidth ?? .infinity <= wid + 0.5 ? $0 : nil
      }
      let layoutW = hugged ?? wid
      let measured =
        (laidOutWidth == layoutW ? measurements[layoutW] : nil) ?? layOut(width: layoutW)
      let frame = cgRect(
        0, document.topInset, wid, max(bounds.height, measured.height) - document.topInset)
      textView.place(in: frame)
      layers.place(in: frame)
    }
    private func layOut(width: CGFloat) -> Measurement {
      guard let layout = textView.textLayoutManager, let container = layout.textContainer else {
        return Measurement(height: 0, usedWidth: 0)
      }
      layoutPasses += 1
      let overflowing = Set(
        spans.compactMap {
          $0.value.overflows(width: width, wraps: !unwrapped.contains($0.key)) ? $0.key : nil
        })
      hideText(of: overflowing)
      let size = cgSize(width, MTKit2.unlimitedHeight)
      if container.size != size { container.size = size }
      let fit = fragmentFit.measure(
        layout, width: width, closedThrough: isStreaming ? document.tailStart : 0)
      let col = fit.collector
      layers.show(col.shapes, palette: document.palette)
      for (block, frame) in col.chrome {
        guard let chrome = document.chrome[block] else { continue }
        let view: NSView
        if let cur = chromeViews[block] {
          view = cur
        } else {
          accessibilityItemsAreBuilt = false
          let made = chrome.makeView(palette: document.palette, wraps: !unwrapped.contains(block)) {
            [weak self] in self?.setWraps($0, block: block)
          }
          chromeViews[block] = made
          addSubview(made)
          view = made
        }
        view.place(in: frame.offsetBy(dx: 0, dy: document.topInset))
      }
      placeOverflows(overflowing, collector: col, width: width)
      (linkRectsAreFound, laidOutWidth) = (false, width)
      let measured = Measurement(
        height: (max(fit.height, col.bottom) + document.topInset).rounded(.up),
        usedWidth: fit.usedWidth.rounded(.up))
      if measurements.count >= 4 { measurements.removeAll() }
      measurements[width] = measured
      return measured
    }
    func setWraps(_ wraps: Bool, block: Int) {
      guard wraps == unwrapped.contains(block) else { return }
      unwrapped.setMember(block, present: !wraps)
      forgetLayout()
      wrappingChanged?()
    }
    private func forgetLayout(unchangedThrough: Int = 0) {
      fragmentFit.keep(through: unchangedThrough)
      measurements.removeAll()
      (laidOutWidth, linkRectsAreFound, accessibilityItemsAreBuilt) = (nil, false, false)
      needsLayout = true
      invalidateIntrinsicContentSize()
      unsafe superview?.invalidateIntrinsicContentSize()
    }
    private func visibleSpans<Value>(_ entries: [(range: NSRange, Value)]) -> [(NSRange, Value)] {
      let hidden = hiddenBlocks.compactMap { spans[$0]?.range }
      return entries.filter { entry in
        !hidden.contains { NSIntersectionRange($0, entry.range).length > 0 }
      }
    }
    var linkRects: [MessageTextLinkArea] {
      if linkRectsAreFound { return foundLinkRects }
      guard let layout = textView.textLayoutManager else { return [] }
      foundLinkRects = MTRaster.areas(
        visibleSpans(document.links), in: layout, deduplicated: true, make: MessageTextLinkArea.init
      )
      linkRectsAreFound = true
      return foundLinkRects
    }
    func fileMenu(at textPoint: CGPoint) -> NSMenu? {
      guard !document.fileCitations.isEmpty, let layout = textView.textLayoutManager,
        let copyFileCitation
      else { return nil }
      return MTRaster.fileMenu(
        in: visibleSpans(document.fileCitations), at: textPoint, layout: layout,
        copy: copyFileCitation)
    }
    func link(at point: CGPoint) -> URL? { linkRects.first { $0.rect.contains(point) }?.url }
    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
      guard let openURL, let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:))
      else { return false }
      openURL(url)
      return true
    }
    func show(_ next: MsgDoc, isStreaming streaming: Bool, continuesStream: Bool = true) {
      guard next !== document, let store = textView.textContentStorage?.textStorage else { return }
      let same =
        streaming && continuesStream && next.endsOpen == document.endsOpen
        && next.text.length == document.text.length && next.text.isEqual(to: document.text)
      if same {
        document = next
        return
      }
      let start =
        streaming && continuesStream
        ? MsgDoc.unchangedPrefix(of: document, and: next, upTo: store.length) : 0
      let changed = Set(spans.compactMap { NSMaxRange($0.value.range) > start ? $0.key : nil })
      for block in changed {
        chromeViews.removeValue(forKey: block)?.removeFromSuperview()
        overflows.removeValue(forKey: block)?.removeFromSuperview()
      }
      hiddenBlocks.subtract(changed)
      unwrapped.subtract(changed)
      store.replaceTail(from: start, with: next.text)
      (document, isStreaming, spans) = (next, streaming, MTSpan.spans(in: next.text))
      forgetLayout(unchangedThrough: start)
    }
  }
#endif
