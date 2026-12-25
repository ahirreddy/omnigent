import CoreGraphics
import Foundation
import IOSurface
import OmnigentCoreFFI
import OmnigentPlatform
import Synchronization

#if os(macOS)
  import AppKit
#else
  import UIKit
  typealias MessageTextRunImageView = MessageTextImageView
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
nonisolated struct MessageTextSize: Equatable, Sendable { var height, usedWidth: CGFloat }
nonisolated struct MessageTextLinkArea: Equatable, Sendable {
  var rect: CGRect
  var url: URL
}
nonisolated struct MessageTextFileArea: Equatable, Sendable {
  var rect: CGRect
  var path: String
}
nonisolated final class MessageTextRaster: @unchecked Sendable {
  let width, scale, topInset: CGFloat
  let size: MessageTextSize
  let surface: IOSurface?
  let links: [MessageTextLinkArea]
  let fileAreas: [MessageTextFileArea]
  let chromeFrames: [Int: CGRect]
  let overflows: Bool
  let drawnChrome: Set<Int>
  var byteCount: Int { surface?.allocationSize ?? 0 }
  @MainActor func placeChrome(_ views: [Int: NativeView], image: NativeView) {
    image.place(in: cgRect(0, topInset, width, max(0, size.height - topInset)))
    for (blk, view) in views {
      if let frame = chromeFrames[blk] { view.place(in: frame.offsetBy(dx: 0, dy: topInset)) }
    }
  }
  private init(copying other: MTRaster, surface: IOSurface?) {
    (width, scale, size, topInset) = (other.width, other.scale, other.size, other.topInset)
    (self.surface, links, fileAreas) = (surface, other.links, other.fileAreas)
    (chromeFrames, overflows, drawnChrome) = (
      other.chromeFrames, other.overflows, other.drawnChrome
    )
  }
  func withoutBitmap() -> MTRaster { MTRaster(copying: self, surface: nil) }
  init(_ run: MTRun, manager: LayoutMgr, width: CGFloat, scale: CGFloat, style: MTRasterStyle) {
    let res = MessageTextSize.collect(
      manager, width: width, topInset: run.topInset, captureFragments: true)
    let col = res.collector
    (self.width, self.scale, topInset, size, chromeFrames) = (
      width, scale, run.topInset, res.size, col.chrome
    )
    overflows = run.needsHorizontalScroll(width: width, wrapsCode: true)
    links = Self.areas(run.links, in: manager, make: MessageTextLinkArea.init)
    fileAreas = Self.areas(run.fileCitations, in: manager, make: MessageTextFileArea.init)
    var (stamps, drawn) = ([] as [(CGRect, MTStamp)], Set<Int>())
    for (blk, frame) in col.chrome {
      guard let kind = run.chrome[blk], let stamp = style.stamp(for: kind) else { continue }
      stamps.append((frame, stamp))
      drawn.insert(blk)
    }
    drawnChrome = drawn
    surface = Self.draw(
      fragments: res.fragments, shapes: col.shapes, stamps: stamps,
      size: cgSize(width, size.height - run.topInset), scale: scale, style: style)
  }
  static func make(_ run: MTRun, width: CGFloat, scale: CGFloat, style: MTRasterStyle) -> MTRaster {
    let text = run.text(for: width)
    let shown: AttrStr
    if run.links.isEmpty {
      shown = text
    } else {
      #if os(macOS)
        let color: PlatformColor = NSColor(cgColor: style.link) ?? .linkColor
      #else
        let color: PlatformColor = UIColor(cgColor: style.link)
      #endif
      let styled = MutAttrStr(attributedString: text)
      for link in run.links {
        styled.removeAttribute(.link, range: link.range)
        let attrs: AttrMap = [.foregroundColor: color, .underlineStyle: singleUnderline]
        styled.addAttributes(attrs, range: link.range)
      }
      shown = styled
    }
    let stk = MTKit2.makeStack(text: shown, width: width)
    return withExtendedLifetime(stk.storage) {
      MTRaster(run, manager: stk.manager, width: width, scale: scale, style: style)
    }
  }
  func link(at pos: CGPoint) -> URL? { links.first { $0.rect.contains(pos) }?.url }
  static func areas<Value, Area: Equatable>(
    _ spans: [(NSRange, Value)], in manager: LayoutMgr, deduplicated: Bool = false,
    make: (CGRect, Value) -> Area
  ) -> [Area] {
    var areas: [Area] = []
    for (span, val) in spans {
      guard let rng = MTKit2.textRange(for: span, in: manager) else { continue }
      manager.enumerateTextSegments(in: rng, type: .standard) { _, frame, _, _ in
        let seg = make(frame, val)
        if !deduplicated || areas.last != seg { areas.append(seg) }
        return true
      }
    }
    return areas
  }
  private static func draw(
    fragments: [LayoutFrag], shapes: [MTShape], stamps: [(CGRect, MTStamp)], size: CGSize,
    scale: CGFloat, style: MTRasterStyle
  ) -> IOSurface? {
    let (pxW, pxH) = (
      Int((size.width * scale).rounded(.up)), Int((size.height * scale).rounded(.up))
    )
    guard pxW > 0, pxH > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
      let surface = IOSurface(properties: [
        .init(rawValue: "IOSurfaceWidth"): pxW, .init(rawValue: "IOSurfaceHeight"): pxH,
        .init(rawValue: "IOSurfaceBytesPerElement"): 4,
        .init(rawValue: "IOSurfacePixelFormat"): UInt32(0x4247_5241),
      ])
    else { return nil }
    if let profile = space.copyICCData() as Data? {
      surface.setAttachment(profile, forKey: "IOSurfaceColorSpace")
    }
    _ = unsafe surface.lock(options: [], seed: nil)
    defer { _ = unsafe surface.unlock(options: [], seed: nil) }
    let info =
      CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    guard
      let ctx = unsafe CGContext(
        data: surface.baseAddress, width: pxW, height: pxH, bitsPerComponent: 8,
        bytesPerRow: surface.bytesPerRow, space: space, bitmapInfo: info)
    else { return nil }
    ctx.clear(cgRect(0, 0, CGFloat(pxW), CGFloat(pxH)))
    ctx.translateBy(x: 0, y: CGFloat(pxH))
    ctx.scaleBy(x: scale, y: -scale)
    ctx.setShouldSmoothFonts(false)
    for shape in shapes { fill(shape, in: ctx, style: style) }
    #if os(macOS)
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
      defer { NSGraphicsContext.restoreGraphicsState() }
    #else
      UIGraphicsPushContext(ctx)
      defer { UIGraphicsPopContext() }
    #endif
    for frag in fragments { frag.draw(at: frag.layoutFragmentFrame.origin, in: ctx) }
    for (frame, stamp) in stamps {
      ctx.saveGState()
      ctx.clip(to: frame)
      drawImage(stamp.image, in: stamp.frame(in: frame), context: ctx)
      ctx.restoreGState()
    }
    ctx.flush()
    return surface
  }
  static func drawImage(_ image: CGImage, in rect: CGRect, context ctx: CGContext) {
    ctx.saveGState()
    ctx.translateBy(x: rect.minX, y: rect.maxY)
    ctx.scaleBy(x: 1, y: -1)
    ctx.draw(image, in: CGRect(origin: .zero, size: rect.size))
    ctx.restoreGState()
  }
  private static func fill(_ shape: MTShape, in ctx: CGContext, style: MTRasterStyle) {
    switch shape {
    case .codeBlock(let rect):
      ctx.fillRoundedPanel(
        rect, radius: style.codeRadius, fill: style.codeSurface,
        headerHeight: MTMetrics.codeHeaderHeight, headerFill: style.codeHeader,
        separator: style.separator, border: style.border)
    case .table(let tbl): tbl.draw(in: ctx)
    case .image(let img, let rect): drawImage(img, in: rect, context: ctx)
    case .fill(let rect, let kind):
      ctx.setFillColor(kind.pick(style.separator, style.border, style.codeHeader, style.quoteBar))
      if kind == .quoteBar {
        ctx.addPath(
          unsafe CGPath(roundedRect: rect, cornerWidth: 1.5, cornerHeight: 1.5, transform: nil))
        ctx.fillPath()
      } else {
        ctx.fill(rect)
      }
    }
  }
}
nonisolated struct MessageTextRasterKey: Hashable, Sendable {
  var document: UInt64
  var width, scale: CGFloat
}
nonisolated final class MessageTextRasters: Sendable {
  static let shared = MessageTextRasters(byteLimit: 256 << 20)
  private struct State {
    var (entries, order, bytes) = ([:] as [MTRasterKey: MTRaster], [] as [MTRasterKey], 0)
  }
  private let byteLimit: Int
  private let state = Mutex(State())
  init(byteLimit: Int) { self.byteLimit = byteLimit }
  func raster(for key: MTRasterKey) -> MTRaster? {
    state.withLock { state in
      guard let raster = state.entries[key] else { return nil }
      if state.order.last != key {
        state.order.removeAll { $0 == key }
        state.order.append(key)
      }
      return raster
    }
  }
  func contains(_ key: MTRasterKey) -> Bool { state.withLock { $0.entries[key] != nil } }
  func store(_ raster: MTRaster, for key: MTRasterKey) {
    state.withLock { state in
      if let old = state.entries[key] {
        state.bytes -= old.byteCount
        state.order.removeAll { $0 == key }
      }
      (state.entries[key], state.bytes) = (raster, state.bytes + raster.byteCount)
      state.order.append(key)
      while state.bytes > byteLimit, state.order.count > 1 {
        state.bytes -= state.entries.removeValue(forKey: state.order.removeFirst())?.byteCount ?? 0
      }
    }
  }
  var byteCount: Int { state.withLock { $0.bytes } }
}
nonisolated struct MessageTextRun: @unchecked Sendable {
  var text: AttrStr
  var topInset: CGFloat
  var links: [(range: NSRange, url: URL)]
  var fileCitations: [(range: NSRange, path: String)] = []
  var chrome: [Int: MessageTextRunChrome] = [:]
  func needsHorizontalScroll(width: CGFloat, wrapsCode: Bool) -> Bool {
    if !wrapsCode && chrome.values.contains(.code) { return true }
    guard chrome.values.contains(.table) else { return false }
    return MTSpan.spans(in: text).values.contains { $0.overflows(width: width, wraps: wrapsCode) }
  }
  func text(for width: CGFloat) -> AttrStr {
    #if os(macOS)
      return text
    #else
      guard chrome.values.contains(.table) else { return text }
      var (res, stops) = (nil as MutAttrStr?, [:] as [Int: [NSTextTab]])
      for (rng, mark) in text.collect(.messageBlock, { $0 as? MTMark }) {
        guard let cols = mark.tableColumns,
          let style = unsafe text.attribute(.paragraphStyle, at: rng.location, effectiveRange: nil)
            as? NSParagraphStyle,
          let copy = style.mutableCopy() as? MutPara
        else { continue }
        let tabs = stops[mark.block] ?? cols.tabs(filling: width)
        (stops[mark.block], copy.tabStops) = (tabs, tabs)
        if res == nil { res = MutAttrStr(attributedString: text) }
        res?.addAttribute(.paragraphStyle, value: copy, range: rng)
      }
      return res ?? text
    #endif
  }
}
nonisolated enum MessageTextRunChrome: Hashable, Sendable { case code, table }
nonisolated extension MessageTextDocument {
  var run: MTRun {
    .init(
      text: text, topInset: topInset, links: links, fileCitations: fileCitations,
      chrome: chrome.mapValues { if case .code = $0 { .code } else { .table } })
  }
}
nonisolated struct MessageTextChromeStamp: @unchecked Sendable {
  var image: CGImage
  var size: CGSize
  var isTrailing: Bool
  func frame(in chrome: CGRect) -> CGRect {
    cgRect(
      isTrailing ? chrome.maxX - size.width : chrome.minX, chrome.minY, size.width, size.height)
  }
}
nonisolated struct MessageTextRasterStyle: @unchecked Sendable {
  var codeSurface, codeHeader, separator, border, quoteBar, link: CGColor
  var codeRadius: CGFloat
  var codeChrome, tableChrome: MTStamp?
  func stamp(for chrome: MessageTextRunChrome) -> MTStamp? {
    chrome == .code ? codeChrome : tableChrome
  }
}
nonisolated enum MessageTextKit2 {
  static let unlimitedHeight: CGFloat = 10_000_000
  static func makeStack(text: AttrStr, width: CGFloat) -> (
    storage: NSTextContentStorage, manager: LayoutMgr, container: NSTextContainer
  ) {
    let (storage, manager, container) = (NSTextContentStorage(), LayoutMgr(), NSTextContainer())
    storage.addTextLayoutManager(manager)
    container.configureForMessageText(width: width)
    manager.textContainer = container
    storage.textStorage?.setAttributedString(text)
    return (storage, manager, container)
  }
  static func textRange(for range: NSRange, in manager: LayoutMgr) -> NSTextRange? {
    guard let content = manager.textContentManager,
      let start = content.location(content.documentRange.location, offsetBy: range.location),
      let end = content.location(start, offsetBy: range.length)
    else { return nil }
    return NSTextRange(location: start, end: end)
  }
  static func boundingRect(of range: NSRange, in manager: LayoutMgr) -> CGRect? {
    guard let textRange = textRange(for: range, in: manager) else { return nil }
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
    _ manager: LayoutMgr, width: CGFloat, topInset: CGFloat, captureFragments: Bool = false
  ) -> (size: Self, collector: MTCollector, fragments: [LayoutFrag]) {
    var geo = MessageTextFragmentFit.Geometry(collector: .init(width: width))
    var frags: [LayoutFrag] = []
    _ = manager.enumerateTextLayoutFragments(
      from: manager.documentRange.location, options: [.ensuresLayout]
    ) { frag in
      geo.add(frag)
      if captureFragments { frags.append(frag) }
      return true
    }
    let size = Self(
      height: (max(geo.height, geo.collector.bottom) + topInset).rounded(.up),
      usedWidth: geo.usedWidth.rounded(.up))
    return (size, geo.collector, frags)
  }
  static func measure(_ manager: LayoutMgr, width: CGFloat, topInset: CGFloat) -> Self {
    collect(manager, width: width, topInset: topInset).size
  }
}
nonisolated final class MessageTextTypesetMath: Sendable {
  static let shared = MessageTextTypesetMath(limit: 512)
  private let cache: LockedCache<RichReq, RichImg>
  init(limit: Int) { cache = .init(limit: limit) }
  func image(for req: RichReq) -> RichImg? { cache.cached(req) }
  func store(_ img: RichImg, for req: RichReq) { cache.store(img, for: req) }
}
nonisolated final class MessageTextSizes: Sendable {
  static let shared = MessageTextSizes(limit: 4096)
  private let cache: LockedCache<KeyPair<UInt64, CGFloat>, MessageTextSize>
  init(limit: Int) { cache = .init(limit: limit) }
  func size(document: UInt64, width: CGFloat) -> MessageTextSize? {
    cache.cached(.init(first: document, second: width))
  }
  func store(_ size: MessageTextSize, document: UInt64, width: CGFloat) {
    cache.store(size, for: .init(first: document, second: width))
  }
}
final class MessageTextImageView: NativeView {
  #if os(macOS)
    private var (image, scale) = (nil as IOSurface?, CGFloat(1))
    init() {
      super.init(frame: .zero)
      (wantsLayer, layerContentsRedrawPolicy) = (true, .never)
    }
    override var wantsUpdateLayer: Bool { true }
    override func hitTest(_ pos: NSPoint) -> NSView? { nil }
    func show(_ image: IOSurface?, scale: CGFloat) {
      (self.image, self.scale) = (image, scale)
      updateLayer()
    }
    override func updateLayer() {
      guard let layer else { return }
      if (layer.contents as AnyObject?) !== (image as AnyObject?) { layer.contents = image }
      if layer.contentsScale != scale { layer.contentsScale = scale }
    }
  #else
    override init(frame: CGRect) {
      super.init(frame: frame)
      (isUserInteractionEnabled, backgroundColor) = (false, .clear)
    }
    func show(_ surface: IOSurface?, scale: CGFloat) {
      (layer.contents, layer.contentsScale) = (surface, scale)
    }
  #endif
  @available(*, unavailable) required init?(coder: NSCoder) { nil }
}
#if os(macOS)
  extension MessageTextRaster {
    static func fileMenu(
      in citations: [(range: NSRange, path: String)], at pos: CGPoint, layout: LayoutMgr,
      copy: @escaping @MainActor (String) -> Void
    ) -> NSMenu? {
      areas(citations, in: layout, make: MessageTextFileArea.init)
        .first { $0.rect.contains(pos) }.map { item in FileCitationMenu.menu { copy(item.path) } }
    }
  }
  final class MessageTextRasterView: NSView {
    let document: MsgDoc
    private(set) var raster: MTRaster
    private(set) var isReleased = false
    private let image = MessageTextImageView()
    private(set) var chromeViews: [Int: NSView] = [:]
    private(set) var live: MTContent?
    var copyFileCitation: (@MainActor (String) -> Void)?
    var openURL: (@MainActor (URL) -> Void)?
    var wrapChanged: ((Int, Bool) -> Void)?
    private var (pointerArea, pressedLink) = (nil as NSTrackingArea?, nil as URL?)
    override var isFlipped: Bool { true }
    init(document: MsgDoc, raster: MTRaster) {
      (self.document, self.raster) = (document, raster)
      super.init(frame: .zero)
      addSubview(image)
      show(raster)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    var key: MTRasterKey {
      .init(document: document.serial, width: raster.width, scale: raster.scale)
    }
    func show(_ raster: MTRaster) {
      (self.raster, isReleased) = (raster, false)
      image.show(raster.surface, scale: raster.scale)
      for blk in raster.chromeFrames.keys where !raster.drawnChrome.contains(blk) {
        makeChrome(blk)
      }
      needsLayout = true
    }
    func releaseBitmap() {
      guard !isReleased, live == nil else { return }
      (raster, isReleased) = (raster.withoutBitmap(), true)
      image.show(nil, scale: raster.scale)
    }
    override func layout() {
      super.layout()
      raster.placeChrome(chromeViews, image: image)
      live?.place(in: bounds)
    }
    @discardableResult func makeChrome(_ blk: Int) -> NSView? {
      if let made = chromeViews[blk] { return made }
      guard let chrome = document.chrome[blk], let frame = raster.chromeFrames[blk] else {
        return nil
      }
      let view = chrome.makeView(palette: document.palette) { [weak self] wraps in
        self?.wrapChanged?(blk, wraps)
      }
      (view.frame, view.isHidden) = (frame.offsetBy(dx: 0, dy: raster.topInset), live != nil)
      chromeViews[blk] = view
      addSubview(view)
      return view
    }
    private func chromeBlock(at pos: CGPoint) -> Int? {
      let text = cgPoint(pos.x, pos.y - raster.topInset)
      return raster.chromeFrames.first { $0.value.contains(text) }?.key
    }
    private func textPoint(_ event: NSEvent) -> CGPoint {
      let pos = convert(event.locationInWindow, from: nil)
      return cgPoint(pos.x, pos.y - raster.topInset)
    }
    override func menu(for event: NSEvent) -> NSMenu? {
      guard let copyFileCitation,
        let path = raster.fileAreas.first(where: { $0.rect.contains(textPoint(event)) })?.path
      else { return super.menu(for: event) }
      return FileCitationMenu.menu { copyFileCitation(path) }
    }
    override func mouseDown(with event: NSEvent) {
      let pos = convert(event.locationInWindow, from: nil)
      if live == nil, let blk = chromeBlock(at: pos), let view = makeChrome(blk) {
        view.layoutSubtreeIfNeeded()
        if let target = view.hitTest(pos), target !== view {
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
      if let url = pressedLink, raster.link(at: textPoint(event)) == url { openURL?(url) }
    }
    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      let prev = pointerArea
      pointerArea = nil
      if let prev { removeTrackingArea(prev) }
      let area = NSTrackingArea(
        rect: .zero, options: [.mouseMoved, .cursorUpdate, .activeInActiveApp, .inVisibleRect],
        owner: self)
      pointerArea = area
      addTrackingArea(area)
    }
    override func mouseMoved(with event: NSEvent) {
      super.mouseMoved(with: event)
      if live == nil, let blk = chromeBlock(at: convert(event.locationInWindow, from: nil)) {
        makeChrome(blk)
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
    @discardableResult func activate() -> MTContent {
      if let live { return live }
      let view = MessageTextViews.shared.checkOut(document)
      (view.openURL, view.copyFileCitation, view.frame) = (openURL, copyFileCitation, bounds)
      view.textView.resigned = { [weak self] in
        MainRunLoop.perform { MainActor.assumeIsolated { self?.deactivate() } }
      }
      addSubview(view)
      (live, image.isHidden) = (view, true)
      for chrome in chromeViews.values { chrome.isHidden = true }
      return view
    }
    func deactivate() {
      guard let live, unsafe window?.firstResponder !== live.textView else { return }
      live.textView.resigned = nil
      live.removeFromSuperview()
      MessageTextViews.shared.checkIn(live)
      (self.live, image.isHidden) = (nil, false)
      for chrome in chromeViews.values { chrome.isHidden = false }
    }
  }
#endif
