import CoreGraphics
import Foundation
import IOSurface
import OmnigentCoreFFI
import Synchronization

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

nonisolated enum MessageTextSurface: String, Sendable {
  case textKit = "textkit"
  case raster

  static let key = "omnigent:message-text-surface"
  static let launchValue = Self(defaults: .standard)

  init(defaults: UserDefaults) {
    self = defaults.string(forKey: Self.key).flatMap(Self.init(rawValue:)) ?? .raster
  }
}

nonisolated struct MessageTextSize: Equatable, Sendable {
  var height: CGFloat
  var usedWidth: CGFloat
}

nonisolated struct MessageTextLinkArea: Equatable, Sendable {
  var rect: CGRect
  var url: URL
}

nonisolated struct MessageTextFileArea: Sendable {
  var rect: CGRect
  var path: String
}

nonisolated final class MessageTextRaster: @unchecked Sendable {
  let width: CGFloat
  let scale: CGFloat
  let size: MessageTextSize
  let topInset: CGFloat
  let surface: IOSurface?
  let links: [MessageTextLinkArea]
  let fileAreas: [MessageTextFileArea]
  let chromeFrames: [Int: CGRect]
  let overflows: Bool
  let drawnChrome: Set<Int>

  var byteCount: Int { surface?.allocationSize ?? 0 }

  private init(
    width: CGFloat, scale: CGFloat, size: MessageTextSize, topInset: CGFloat, surface: IOSurface?,
    links: [MessageTextLinkArea], fileAreas: [MessageTextFileArea], chromeFrames: [Int: CGRect],
    overflows: Bool, drawnChrome: Set<Int>
  ) {
    self.width = width
    self.scale = scale
    self.size = size
    self.topInset = topInset
    self.surface = surface
    self.links = links
    self.fileAreas = fileAreas
    self.chromeFrames = chromeFrames
    self.overflows = overflows
    self.drawnChrome = drawnChrome
  }

  func withoutBitmap() -> MessageTextRaster {
    MessageTextRaster(
      width: width, scale: scale, size: size, topInset: topInset, surface: nil, links: links,
      fileAreas: fileAreas, chromeFrames: chromeFrames, overflows: overflows,
      drawnChrome: drawnChrome)
  }

  init(
    _ run: MessageTextRun, manager: NSTextLayoutManager, width: CGFloat, scale: CGFloat,
    style: MessageTextRasterStyle
  ) {
    self.width = width
    self.scale = scale
    topInset = run.topInset
    let collected = MessageTextSize.collect(
      manager, width: width, topInset: run.topInset, captureFragments: true)
    let collector = collected.collector
    size = collected.size
    chromeFrames = collector.chromeFrames
    overflows = run.needsHorizontalScroll(width: width, wrapsCode: true)
    links = Self.areas(run.links, in: manager, make: MessageTextLinkArea.init)
    fileAreas = Self.areas(run.fileCitations, in: manager, make: MessageTextFileArea.init)
    var stamps: [(CGRect, MessageTextChromeStamp)] = []
    var drawn: Set<Int> = []
    for (block, frame) in collector.chromeFrames {
      guard let kind = run.chrome[block], let stamp = style.stamp(for: kind) else { continue }
      stamps.append((frame, stamp))
      drawn.insert(block)
    }
    drawnChrome = drawn
    surface = Self.draw(
      Drawing(fragments: collected.fragments, shapes: collector.shapes, stamps: stamps),
      size: CGSize(width: width, height: size.height - run.topInset), scale: scale, style: style)
  }

  static func make(
    _ run: MessageTextRun, width: CGFloat, scale: CGFloat, style: MessageTextRasterStyle
  ) -> MessageTextRaster {
    let stack = MessageTextKit2.makeStack(
      text: linksStyled(run.text(for: width), links: run.links, style: style), width: width)
    return withExtendedLifetime(stack.storage) {
      MessageTextRaster(run, manager: stack.manager, width: width, scale: scale, style: style)
    }
  }

  static func linksStyled(
    _ text: NSAttributedString, links: [(range: NSRange, url: URL)], style: MessageTextRasterStyle
  ) -> NSAttributedString {
    guard !links.isEmpty else { return text }
    let color = platformLinkColor(style.link)
    let styled = NSMutableAttributedString(attributedString: text)
    for link in links {
      styled.removeAttribute(.link, range: link.range)
      styled.addAttributes(
        [.foregroundColor: color, .underlineStyle: NSUnderlineStyle.single.rawValue],
        range: link.range)
    }
    return styled
  }

  func link(at point: CGPoint) -> URL? { links.first { $0.rect.contains(point) }?.url }

  static func areas<Value, Area>(
    _ spans: [(NSRange, Value)], in manager: NSTextLayoutManager, make: (CGRect, Value) -> Area
  ) -> [Area] {
    guard let content = manager.textContentManager else { return [] }
    var areas: [Area] = []
    for (span, value) in spans {
      guard
        let start = content.location(content.documentRange.location, offsetBy: span.location),
        let end = content.location(start, offsetBy: span.length),
        let range = NSTextRange(location: start, end: end)
      else { continue }
      manager.enumerateTextSegments(in: range, type: .standard) { _, frame, _, _ in
        areas.append(make(frame, value))
        return true
      }
    }
    return areas
  }

  private static let pixelFormat: UInt32 = 0x4247_5241

  private struct Drawing {
    var fragments: [NSTextLayoutFragment]
    var shapes: [MessageTextShape]
    var stamps: [(CGRect, MessageTextChromeStamp)]
  }

  private static func draw(
    _ drawing: Drawing, size: CGSize, scale: CGFloat, style: MessageTextRasterStyle
  ) -> IOSurface? {
    let pixelWidth = Int((size.width * scale).rounded(.up))
    let pixelHeight = Int((size.height * scale).rounded(.up))
    guard pixelWidth > 0, pixelHeight > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
      let surface = IOSurface(properties: [
        IOSurfacePropertyKey(rawValue: "IOSurfaceWidth"): pixelWidth,
        IOSurfacePropertyKey(rawValue: "IOSurfaceHeight"): pixelHeight,
        IOSurfacePropertyKey(rawValue: "IOSurfaceBytesPerElement"): 4,
        IOSurfacePropertyKey(rawValue: "IOSurfacePixelFormat"): pixelFormat,
      ])
    else { return nil }
    if let profile = space.copyICCData() as Data? {
      surface.setAttachment(profile, forKey: "IOSurfaceColorSpace")
    }
    _ = unsafe surface.lock(options: [], seed: nil)
    defer { _ = unsafe surface.unlock(options: [], seed: nil) }
    guard
      let context = unsafe CGContext(
        data: surface.baseAddress, width: pixelWidth, height: pixelHeight, bitsPerComponent: 8,
        bytesPerRow: surface.bytesPerRow, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
          | CGBitmapInfo.byteOrder32Little.rawValue)
    else { return nil }
    context.clear(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
    context.translateBy(x: 0, y: CGFloat(pixelHeight))
    context.scaleBy(x: scale, y: -scale)
    context.setShouldSmoothFonts(false)
    for shape in drawing.shapes { fill(shape, in: context, style: style) }
    withPlatformGraphicsContext(context) {
      for fragment in drawing.fragments {
        fragment.draw(at: fragment.layoutFragmentFrame.origin, in: context)
      }
      for (frame, stamp) in drawing.stamps {
        context.saveGState()
        context.clip(to: frame)
        drawImage(stamp.image, in: stamp.frame(in: frame), context: context)
        context.restoreGState()
      }
    }
    context.flush()
    return surface
  }

  static func drawImage(_ image: CGImage, in rect: CGRect, context: CGContext) {
    context.saveGState()
    context.translateBy(x: rect.minX, y: rect.maxY)
    context.scaleBy(x: 1, y: -1)
    context.draw(image, in: CGRect(origin: .zero, size: rect.size))
    context.restoreGState()
  }

  private static func roundedPath(_ rect: CGRect, radius: CGFloat) -> CGPath {
    let path = CGMutablePath()
    path.addRoundedRect(in: rect, cornerWidth: radius, cornerHeight: radius)
    return path
  }

  private static func fill(
    _ shape: MessageTextShape, in context: CGContext, style: MessageTextRasterStyle
  ) {
    switch shape {
    case .codeBlock(let rect):
      context.saveGState()
      context.addPath(roundedPath(rect, radius: style.codeRadius))
      context.clip()
      context.setFillColor(style.codeSurface)
      context.fill(rect)
      let header = MessageTextMetrics.codeHeaderHeight
      context.setFillColor(style.codeHeader)
      context.fill(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: header))
      context.setFillColor(style.separator)
      context.fill(CGRect(x: rect.minX, y: rect.minY + header, width: rect.width, height: 1))
      context.restoreGState()
      context.addPath(roundedPath(rect.insetBy(dx: 0.5, dy: 0.5), radius: style.codeRadius - 0.5))
      context.setStrokeColor(style.border)
      context.setLineWidth(1)
      context.strokePath()
    case .table(let table): table.draw(in: context)
    case .image(let image, let rect): drawImage(image, in: rect, context: context)
    case .fill(let rect, let fill):
      switch fill {
      case .separator: context.setFillColor(style.separator)
      case .border: context.setFillColor(style.border)
      case .hover: context.setFillColor(style.codeHeader)
      case .quoteBar: context.setFillColor(style.quoteBar)
      }
      if case .quoteBar = fill {
        context.addPath(roundedPath(rect, radius: 1.5))
        context.fillPath()
      } else {
        context.fill(rect)
      }
    }
  }
}

nonisolated struct MessageTextRasterKey: Hashable, Sendable {
  var document: UInt64
  var width: CGFloat
  var scale: CGFloat
}

nonisolated final class MessageTextRasters: Sendable {
  static let shared = MessageTextRasters(byteLimit: 256 << 20)

  private struct State {
    var entries: [MessageTextRasterKey: MessageTextRaster] = [:]
    var order: [MessageTextRasterKey] = []
    var bytes = 0
  }

  private let byteLimit: Int
  private let state = Mutex(State())
  init(byteLimit: Int) { self.byteLimit = byteLimit }

  func raster(for key: MessageTextRasterKey) -> MessageTextRaster? {
    state.withLock { state in
      guard let raster = state.entries[key] else { return nil }
      if state.order.last != key {
        state.order.removeAll { $0 == key }
        state.order.append(key)
      }
      return raster
    }
  }

  func contains(_ key: MessageTextRasterKey) -> Bool { state.withLock { $0.entries[key] != nil } }

  func store(_ raster: MessageTextRaster, for key: MessageTextRasterKey) {
    state.withLock { state in
      if let old = state.entries[key] {
        state.bytes -= old.byteCount
        state.order.removeAll { $0 == key }
      }
      state.entries[key] = raster
      state.order.append(key)
      state.bytes += raster.byteCount
      while state.bytes > byteLimit, state.order.count > 1 {
        let oldest = state.order.removeFirst()
        state.bytes -= state.entries.removeValue(forKey: oldest)?.byteCount ?? 0
      }
    }
  }

  var byteCount: Int { state.withLock { $0.bytes } }
}

nonisolated struct MessageTextRun: @unchecked Sendable {
  var text: NSAttributedString
  var topInset: CGFloat
  var links: [(range: NSRange, url: URL)]
  var fileCitations: [(range: NSRange, path: String)] = []
  var chrome: [Int: MessageTextRunChrome] = [:]

  func needsHorizontalScroll(width: CGFloat, wrapsCode: Bool) -> Bool {
    if !wrapsCode && chrome.values.contains(.code) { return true }
    guard chrome.values.contains(.table) else { return false }
    return MessageTextBlockSpan.spans(in: text).values.contains {
      $0.overflows(width: width, wraps: wrapsCode)
    }
  }
}

nonisolated enum MessageTextRunChrome: Hashable, Sendable { case code, table }

nonisolated extension MessageTextDocument {
  var run: MessageTextRun {
    MessageTextRun(
      text: text, topInset: topInset, links: links, fileCitations: fileCitations,
      chrome: chrome.mapValues {
        switch $0 {
        case .code: .code
        case .table: .table
        }
      })
  }
}

nonisolated struct MessageTextChromeStamp: @unchecked Sendable {
  var image: CGImage
  var size: CGSize
  var isTrailing: Bool

  func frame(in chrome: CGRect) -> CGRect {
    CGRect(
      x: isTrailing ? chrome.maxX - size.width : chrome.minX, y: chrome.minY, width: size.width,
      height: size.height)
  }
}

nonisolated struct MessageTextRasterStyle: @unchecked Sendable {
  var codeSurface: CGColor
  var codeHeader: CGColor
  var separator: CGColor
  var border: CGColor
  var quoteBar: CGColor
  var link: CGColor
  var codeRadius: CGFloat
  var codeChrome: MessageTextChromeStamp?
  var tableChrome: MessageTextChromeStamp?

  func stamp(for chrome: MessageTextRunChrome) -> MessageTextChromeStamp? {
    switch chrome {
    case .code: codeChrome
    case .table: tableChrome
    }
  }
}

nonisolated enum MessageTextKit2 {
  static let unlimitedHeight: CGFloat = 10_000_000

  static func makeStack(text: NSAttributedString, width: CGFloat) -> (
    storage: NSTextContentStorage, manager: NSTextLayoutManager, container: NSTextContainer
  ) {
    let storage = NSTextContentStorage()
    let manager = NSTextLayoutManager()
    storage.addTextLayoutManager(manager)
    let container = NSTextContainer(size: CGSize(width: width, height: unlimitedHeight))
    container.lineFragmentPadding = 0
    container.widthTracksTextView = false
    container.heightTracksTextView = false
    manager.textContainer = container
    storage.textStorage?.setAttributedString(text)
    return (storage, manager, container)
  }

  static func boundingRect(of range: NSRange, in manager: NSTextLayoutManager) -> CGRect? {
    guard let content = manager.textContentManager,
      let start = content.location(content.documentRange.location, offsetBy: range.location),
      let end = content.location(start, offsetBy: range.length),
      let textRange = NSTextRange(location: start, end: end)
    else { return nil }
    var union: CGRect?
    manager.enumerateTextSegments(in: textRange, type: .standard) { _, frame, _, _ in
      union = union?.union(frame) ?? frame
      return true
    }
    return union
  }
}

nonisolated extension MessageTextSize {
  static func collect(
    _ manager: NSTextLayoutManager, width: CGFloat, topInset: CGFloat,
    captureFragments: Bool = false
  ) -> (size: Self, collector: MessageTextLayerCollector, fragments: [NSTextLayoutFragment]) {
    var collector = MessageTextLayerCollector(width: width)
    var fragments: [NSTextLayoutFragment] = []
    var height: CGFloat = 0
    var usedWidth: CGFloat = 0
    _ = manager.enumerateTextLayoutFragments(
      from: manager.documentRange.location, options: [.ensuresLayout]
    ) {
      fragment in
      let frame = fragment.layoutFragmentFrame
      height = max(height, frame.maxY)
      for line in fragment.textLineFragments {
        usedWidth = max(usedWidth, frame.minX + line.typographicBounds.maxX)
      }
      collector.add(fragment)
      if captureFragments { fragments.append(fragment) }
      return true
    }
    return (
      Self(
        height: (max(height, collector.bottom) + topInset).rounded(.up),
        usedWidth: usedWidth.rounded(.up)),
      collector, fragments
    )
  }

  static func measure(_ manager: NSTextLayoutManager, width: CGFloat, topInset: CGFloat) -> Self {
    collect(manager, width: width, topInset: topInset).size
  }
}

nonisolated final class MessageTextTypesetMath: Sendable {
  static let shared = MessageTextTypesetMath(limit: 512)
  private let entries: Mutex<BoundedCache<RichBlockRequest, RenderedRichBlock>>
  init(limit: Int) { entries = Mutex(BoundedCache(limit: limit)) }
  func image(for request: RichBlockRequest) -> RenderedRichBlock? {
    entries.withLock { $0.cached(request) }
  }
  func store(_ image: RenderedRichBlock, for request: RichBlockRequest) {
    entries.withLock { $0.store(image, for: request) }
  }
}

nonisolated final class MessageTextSizes: Sendable {
  static let shared = MessageTextSizes(limit: 4096)
  private struct Key: Hashable {
    var document: UInt64
    var width: CGFloat
  }
  private let entries: Mutex<BoundedCache<Key, MessageTextSize>>
  init(limit: Int) { entries = Mutex(BoundedCache(limit: limit)) }

  func size(document: UInt64, width: CGFloat) -> MessageTextSize? {
    entries.withLock { $0.cached(Key(document: document, width: width)) }
  }

  func store(_ size: MessageTextSize, document: UInt64, width: CGFloat) {
    entries.withLock { $0.store(size, for: Key(document: document, width: width)) }
  }
}

#if os(macOS)
  nonisolated extension MessageTextRaster {
    fileprivate static func platformLinkColor(_ cgColor: CGColor) -> PlatformColor {
      NSColor(cgColor: cgColor) ?? .linkColor
    }

    fileprivate static func withPlatformGraphicsContext(_ context: CGContext, _ body: () -> Void) {
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
      defer { NSGraphicsContext.restoreGraphicsState() }
      body()
    }
  }

  nonisolated extension MessageTextRun {
    func text(for width: CGFloat) -> NSAttributedString { text }
  }

  final class MessageTextRasterView: NSView {
    let document: MessageTextDocument
    private(set) var raster: MessageTextRaster
    private(set) var isReleased = false
    private let image = MessageTextImageView()
    private(set) var chromeViews: [Int: NSView] = [:]
    private(set) var live: MessageTextContentView?
    var copyFileCitation: (@MainActor (String) -> Void)?
    var openURL: (@MainActor (URL) -> Void)?
    var wrapChanged: ((Int, Bool) -> Void)?
    private var pointerArea: NSTrackingArea?
    private var pressedLink: URL?

    init(document: MessageTextDocument, raster: MessageTextRaster) {
      self.document = document
      self.raster = raster
      super.init(frame: .zero)
      addSubview(image)
      show(raster)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    var key: MessageTextRasterKey {
      MessageTextRasterKey(document: document.serial, width: raster.width, scale: raster.scale)
    }

    func show(_ raster: MessageTextRaster) {
      self.raster = raster
      isReleased = false
      image.show(raster.surface, scale: raster.scale)
      for block in raster.chromeFrames.keys where !raster.drawnChrome.contains(block) {
        makeChrome(block)
      }
      needsLayout = true
    }

    func releaseBitmap() {
      guard !isReleased, live == nil else { return }
      raster = raster.withoutBitmap()
      isReleased = true
      image.show(nil, scale: raster.scale)
    }

    override func layout() {
      super.layout()
      let frame = CGRect(
        x: 0, y: raster.topInset, width: raster.width,
        height: max(0, raster.size.height - raster.topInset))
      if image.frame != frame { image.frame = frame }
      for (block, view) in chromeViews {
        if let chromeFrame = raster.chromeFrames[block] {
          view.frame = chromeFrame.offsetBy(dx: 0, dy: raster.topInset)
        }
      }
      if let live, live.frame != bounds { live.frame = bounds }
    }

    @discardableResult
    func makeChrome(_ block: Int) -> NSView? {
      if let made = chromeViews[block] { return made }
      guard let chrome = document.chrome[block], let frame = raster.chromeFrames[block] else {
        return nil
      }
      let view: NSView
      switch chrome {
      case .code(let code, let language):
        let header = MessageCodeHeaderView(
          language: language, code: code, palette: document.palette)
        header.wrapChanged = { [weak self] wraps in self?.wrapChanged?(block, wraps) }
        view = header
      case .table(let table):
        view = MessageTableControlsView(table: table, palette: document.palette)
      }
      view.frame = frame.offsetBy(dx: 0, dy: raster.topInset)
      view.isHidden = live != nil
      chromeViews[block] = view
      addSubview(view)
      return view
    }

    private func chromeBlock(at point: CGPoint) -> Int? {
      let text = CGPoint(x: point.x, y: point.y - raster.topInset)
      return raster.chromeFrames.first { $0.value.contains(text) }?.key
    }

    private func textPoint(_ event: NSEvent) -> CGPoint {
      let point = convert(event.locationInWindow, from: nil)
      return CGPoint(x: point.x, y: point.y - raster.topInset)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
      guard let copyFileCitation,
        let path = raster.fileAreas.first(where: { $0.rect.contains(textPoint(event)) })?.path
      else { return super.menu(for: event) }
      return FileCitationMenu.menu { copyFileCitation(path) }
    }

    override func mouseDown(with event: NSEvent) {
      let point = convert(event.locationInWindow, from: nil)
      if live == nil, let block = chromeBlock(at: point), let view = makeChrome(block) {
        view.layoutSubtreeIfNeeded()
        if let target = view.hitTest(point), target !== view {
          target.mouseDown(with: event)
          return
        }
      }
      if let url = raster.link(at: textPoint(event)) {
        pressedLink = url
        return
      }
      activate().textView.mouseDown(with: event)
    }

    override func mouseUp(with event: NSEvent) {
      defer { pressedLink = nil }
      guard let url = pressedLink, raster.link(at: textPoint(event)) == url else { return }
      openURL?(url)
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      guard pointerArea == nil else { return }
      let area = NSTrackingArea(
        rect: .zero, options: [.mouseMoved, .cursorUpdate, .activeInActiveApp, .inVisibleRect],
        owner: self)
      addTrackingArea(area)
      pointerArea = area
    }

    override func mouseMoved(with event: NSEvent) {
      super.mouseMoved(with: event)
      if live == nil, let block = chromeBlock(at: convert(event.locationInWindow, from: nil)) {
        makeChrome(block)
      }
      setCursor(for: event)
    }

    override func cursorUpdate(with event: NSEvent) { setCursor(for: event) }

    private func setCursor(for event: NSEvent) {
      guard live == nil else { return }
      if chromeBlock(at: convert(event.locationInWindow, from: nil)) != nil {
        NSCursor.arrow.set()
        return
      }
      (raster.link(at: textPoint(event)) != nil ? NSCursor.pointingHand : NSCursor.iBeam).set()
    }

    @objc var drawnText: String? { live == nil ? document.text.string : nil }
    override func isAccessibilityElement() -> Bool { false }

    // swiftlint:disable:next discouraged_optional_collection
    override func accessibilityChildren() -> [Any]? { activate().accessibilityChildren() }

    @discardableResult
    func activate() -> MessageTextContentView {
      if let live { return live }
      let view = MessageTextViews.shared.checkOut(document)
      view.openURL = openURL
      view.copyFileCitation = copyFileCitation
      view.frame = bounds
      view.textView.resigned = { [weak self] in
        MainRunLoop.perform { MainActor.assumeIsolated { self?.deactivate() } }
      }
      addSubview(view)
      live = view
      image.isHidden = true
      for chrome in chromeViews.values { chrome.isHidden = true }
      return view
    }

    func deactivate() {
      guard let live, unsafe window?.firstResponder !== live.textView else { return }
      live.textView.resigned = nil
      live.removeFromSuperview()
      MessageTextViews.shared.checkIn(live)
      self.live = nil
      image.isHidden = false
      for chrome in chromeViews.values { chrome.isHidden = false }
    }
  }

  final class MessageTextImageView: NSView {
    private var image: IOSurface?
    private var scale: CGFloat = 1

    init() {
      super.init(frame: .zero)
      wantsLayer = true
      layerContentsRedrawPolicy = .never
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var wantsUpdateLayer: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ image: IOSurface?, scale: CGFloat) {
      self.image = image
      self.scale = scale
      updateLayer()
    }

    override func updateLayer() {
      guard let layer else { return }
      if (layer.contents as AnyObject?) !== (image as AnyObject?) { layer.contents = image }
      if layer.contentsScale != scale { layer.contentsScale = scale }
    }
  }
#else
  nonisolated extension MessageTextRaster {
    fileprivate static func platformLinkColor(_ cgColor: CGColor) -> PlatformColor {
      UIColor(cgColor: cgColor)
    }

    fileprivate static func withPlatformGraphicsContext(_ context: CGContext, _ body: () -> Void) {
      UIGraphicsPushContext(context)
      defer { UIGraphicsPopContext() }
      body()
    }
  }

  nonisolated extension MessageTextRun {
    func text(for width: CGFloat) -> NSAttributedString {
      guard chrome.values.contains(.table) else { return text }
      var result: NSMutableAttributedString?
      var stops: [Int: [NSTextTab]] = [:]
      unsafe text.enumerateAttribute(.messageBlock, in: NSRange(location: 0, length: text.length)) {
        value, range, _ in
        guard let mark = value as? MessageBlockMark, let columns = mark.tableColumns,
          let style = unsafe text.attribute(
            .paragraphStyle, at: range.location, effectiveRange: nil)
            as? NSParagraphStyle,
          let replacement = style.mutableCopy() as? NSMutableParagraphStyle
        else { return }
        let tabs = stops[mark.block] ?? columns.tabs(filling: width)
        stops[mark.block] = tabs
        replacement.tabStops = tabs
        if result == nil { result = NSMutableAttributedString(attributedString: text) }
        result?.addAttribute(.paragraphStyle, value: replacement, range: range)
      }
      return result ?? text
    }
  }
#endif
