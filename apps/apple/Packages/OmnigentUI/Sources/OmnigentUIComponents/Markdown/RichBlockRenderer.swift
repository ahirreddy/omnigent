import CoreGraphics
import Foundation
import OmnigentPlatform
import WebKit

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
private typealias RichErr = RichBlockError

nonisolated enum RichBlockKind: Hashable, Sendable {
  case math(display: Bool, size: Double), mermaid(dark: Bool)
}
nonisolated struct RichBlockRequest: Hashable, Sendable {
  var kind: RichBlockKind
  var source: String
}
nonisolated struct RenderedRichBlock: Sendable {
  let image: CGImage
  let scale: CGFloat
  let size: CGSize
  let baseline: CGFloat
  var nativeImage: NativeImage {
    #if os(macOS)
      NSImage(cgImage: image, size: size)
    #else
      UIImage(cgImage: image, scale: scale, orientation: .up)
    #endif
  }
}
nonisolated enum RichBlockError: LocalizedError, Equatable {
  case unavailable(String), invalidSource(String), malformedResult, loadFailed(String)
  var errorDescription: String? {
    switch self {
    case .unavailable(let what): "The \(what) renderer is not part of this build."
    case .invalidSource(let msg): msg
    case .malformedResult: "The renderer returned an unexpected result."
    case .loadFailed(let reason): "The renderer page did not load: \(reason)"
    }
  }
}
@MainActor final class RichBlockRenderer: NSObject, WKNavigationDelegate {
  static let shared = RichBlockRenderer()
  private static let (pageWidth, maxHeight) = (CGFloat(4096), CGFloat(8192))
  private let resources: Bundle
  private var (page, pageLoad) = (nil as Task<WKWebView, any Error>?, nil as CheckedContinuation<Void, any Error>?)
  private var (mermaidLoad, queue) = (nil as Task<Void, any Error>?, nil as Task<Void, Never>?)
  private var inFlight: [RichReq: Task<RichImg, any Error>] = [:]
  private var cache = BoundedCache<RichReq, RichImg>(limit: 160)
  #if os(iOS)
    private var idleTeardown: Task<Void, Never>?
    private var lifecycleObservers: [any NSObjectProtocol] = []
  #endif
  init(resources: Bundle = .module) {
    self.resources = resources
    super.init()
    #if os(iOS)
      for name in [
        UIApplication.didEnterBackgroundNotification,
        UIApplication.didReceiveMemoryWarningNotification,
      ] {
        lifecycleObservers.append(
          NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.releaseIdleWebView() }
          })
      }
    #endif
  }
  func cached(_ req: RichReq) -> RichImg? { cache.cached(req) }
  func render(_ req: RichReq) async throws -> RichImg {
    if let hit = cache.cached(req) { return hit }
    if let running = inFlight[req] { return try await running.value }
    let prev = queue
    let task = Task { @MainActor in
      _ = await prev?.value
      return try await self.draw(req)
    }
    (queue, inFlight[req]) = (Task { _ = await task.result }, task)
    defer { inFlight[req] = nil }
    let rendered = try await task.value
    #if os(iOS)
      scheduleIdleTeardown()
    #endif
    return cache.value(for: req) { rendered }
  }
  #if os(iOS)
    private func scheduleIdleTeardown() {
      idleTeardown?.cancel()
      idleTeardown = Task { [weak self] in
        guard (try? await Task.sleep(for: .seconds(30))) != nil else { return }
        self?.releaseIdleWebView()
      }
    }
    private func releaseIdleWebView() {
      idleTeardown?.cancel()
      idleTeardown = nil
      guard inFlight.isEmpty, pageLoad == nil else { return }
      (page, mermaidLoad) = (nil, nil)
    }
  #endif
  private func singleFlight<Value>(
    _ slot: ReferenceWritableKeyPath<RichBlockRenderer, Task<Value, any Error>?>,
    make: @escaping @MainActor () async throws -> Value
  ) async throws -> Value {
    if let running = self[keyPath: slot] { return try await running.value }
    let task = Task { @MainActor in try await make() }
    self[keyPath: slot] = task
    do { return try await task.value } catch {
      self[keyPath: slot] = nil
      throw error
    }
  }
  private func draw(_ req: RichReq) async throws -> RichImg {
    let view = try await singleFlight(\.page) { try await self.makePage() }
    view.frame = cgRect(0, 0, Self.pageWidth, 1024)
    let (script, args): (String, [String: Any])
    switch req.kind {
    case .math(let display, let size):
      (script, args) = ("return await omnigentRender.math(source, display, size)", ["source": req.source, "display": display, "size": size])
    case .mermaid(let dark):
      try await singleFlight(\.mermaidLoad) {
        let url = try self.asset("mermaid.min.js", "lzma", "diagram")
        let src = try await Task.detached(priority: .userInitiated) { try Self.unpackMermaid(try Data(contentsOf: url)) }.value
        _ = try await view.evaluateJavaScript(src + "\n;true")
      }
      (script, args) = ("return await omnigentRender.mermaid(source, dark)", ["source": req.source, "dark": dark])
    }
    let raw = try await view.callAsyncJavaScript(script, arguments: args, contentWorld: .page)
    guard let fields = raw as? [String: Any] else { throw RichErr.malformedResult }
    if let msg = fields["error"] as? String { throw RichErr.invalidSource(msg) }
    guard let wid = fields["width"] as? Double, let hgt = fields["height"] as? Double, wid > 0, hgt > 0 else { throw RichErr.malformedResult }
    let size = cgSize(min(wid, Self.pageWidth), min(hgt, Self.maxHeight))
    view.frame = cgRect(0, 0, Self.pageWidth, max(size.height, 1024))
    let cfg = WKSnapshotConfiguration()
    cfg.rect = CGRect(origin: .zero, size: size)
    let (img, scale) = try Self.cgImage(try await view.takeSnapshot(configuration: cfg), points: size)
    return RichImg(image: img, scale: scale, size: size, baseline: fields["baseline"] as? Double ?? size.height)
  }
  private func asset(_ name: String, _ ext: String, _ what: String) throws -> URL {
    guard let url = resources.url(forResource: name, withExtension: ext, subdirectory: "RichRender") else { throw RichErr.unavailable(what) }
    return url
  }
  private func makePage() async throws -> WKWebView {
    let (url, cfg) = (try asset("render", "html", "math and diagram"), WKWebViewConfiguration())
    (cfg.websiteDataStore, cfg.preferences.javaScriptCanOpenWindowsAutomatically) = (.nonPersistent(), false)
    let view = WKWebView(frame: cgRect(0, 0, Self.pageWidth, 1024), configuration: cfg)
    #if os(macOS)
      if view.responds(to: NSSelectorFromString("_setDrawsBackground:")) { view.setValue(false, forKey: "drawsBackground") }
    #else
      (view.isOpaque, view.backgroundColor, view.scrollView.backgroundColor) = (false, .clear, .clear)
    #endif
    view.navigationDelegate = self
    try await withCheckedThrowingContinuation { cont in
      pageLoad = cont
      view.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }
    return view
  }
  nonisolated static func unpackMermaid(_ packed: Data) throws -> String {
    // swiftlint:disable:next legacy_objc_type
    let script = try (packed as NSData).decompressed(using: .lzma) as Data
    guard let source = String(bytes: script, encoding: .utf8) else { throw RichErr.unavailable("diagram") }
    return source
  }
  static func cgImage(_ snapshot: NativeImage, points: CGSize) throws -> (CGImage, CGFloat) {
    #if os(macOS)
      guard let img = unsafe snapshot.cgImage(forProposedRect: nil, context: nil, hints: nil) else { throw RichErr.malformedResult }
    #else
      guard let img = snapshot.cgImage else { throw RichErr.malformedResult }
    #endif
    return (img, CGFloat(img.width) / max(points.width, 1))
  }
  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
    decisionHandler(action.request.url?.isFileURL == true && pageLoad != nil ? .allow : .cancel)
  }
  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) {
    pageLoad?.resume()
    pageLoad = nil
  }
  func webView(_ webView: WKWebView, didFail nav: WKNavigation?, withError err: any Error) { failLoad(err) }
  func webView(_ webView: WKWebView, didFailProvisionalNavigation nav: WKNavigation?, withError err: any Error) { failLoad(err) }
  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    failLoad(RichErr.loadFailed("the web content process ended"))
    (page, mermaidLoad) = (nil, nil)
  }
  private func failLoad(_ error: any Error) {
    pageLoad?.resume(throwing: RichErr.loadFailed(error.localizedDescription))
    pageLoad = nil
  }
}
struct MathBlockView {
  let tex: String
  func makeView(in ctx: TabCtx) -> NativeView {
    let result = RichBlockContent(frame: .zero)
    result.show(RichReq(kind: .math(display: true, size: ctx.typeRamp.body), source: tex), in: ctx) { typeset, failure in
      let equation: NativeView
      if let typeset {
        #if os(macOS)
          let pix = typeset.nativeImage
          pix.isTemplate = true
          let view = NSImageView(image: pix)
          view.contentTintColor = .labelColor
        #else
          let view = UIImageView(image: typeset.nativeImage.withRenderingMode(.alwaysTemplate))
          view.tintColor = .label
        #endif
        equation = view
      } else {
        equation = contentLabel(MathText.unicode(tex), font: .systemFont(ofSize: ctx.typeRamp.body * 1.1), lines: 1, selectable: true)
      }
      let box = NativeStack(insets: .edges(0, Gap.small))
      box.append(equation, share: 1)
      box.setToolTip(failure.map { tex + "\n\n" + $0 } ?? tex)
      box.configureAccessibility(label: "Math", value: tex, help: failure, role: .staticText, isElement: true)
      box.attachContextMenu { [NativeMenuItem(title: "Copy TeX", symbol: "doc.on.doc") { Pasteboard.copy(tex) }] }
      #if os(macOS)
        equation.menu = box.menu
      #else
        box.setCustomAccessibilityActions([copyAccessibilityAction("Copy TeX", tex)])
      #endif
      return NativeScrollPane(content: box, axis: .horizontal, centersShortContent: true)
    }
    return result
  }
}
final class RichBlockContent: NativeSlot {
  private var pending: Task<Void, Never>?
  isolated deinit { pending?.cancel() }
  func show(_ req: RichReq, in ctx: TabCtx, onRender: @escaping @MainActor () -> Void = {}, build: @escaping @MainActor (RichImg?, String?) -> NativeView) {
    cancelTask(&pending)
    if !ctx.markdownBlockIsOpen, let img = RichBlockRenderer.shared.cached(req) {
      content = build(img, nil)
      return
    }
    content = build(nil, nil)
    guard !ctx.markdownBlockIsOpen else { return }
    pending = Task { [weak self] in
      do {
        let res = try await RichBlockRenderer.shared.render(req)
        guard let self, !Task.isCancelled else { return }
        content = build(res, nil)
        onRender()
      } catch { if !Task.isCancelled { self?.content = build(nil, error.localizedDescription) } }
    }
  }
}
struct MermaidBlockView {
  struct Presentation {
    let key: String
    let showsCode: Bool
    let setShowsCode: (Bool) -> Void
    let rendered: () -> Void
  }
  let source: String
  var presentation: Presentation?
  func makeView(in ctx: TabCtx) -> NativeView {
    RichBlockContent(frame: .zero).tabWith { result in
      result.show(
        RichReq(kind: .mermaid(dark: ctx.isDark), source: source), in: ctx,
        onRender: { if let presentation, !presentation.showsCode { presentation.rendered() } },
        build: { diagram, failure in
          DiagramContent(frame: .zero).tabWith {
            $0.show(self, in: ctx, diagram: diagram, failure: failure, code: presentation?.showsCode ?? false)
          }
        })
    }
  }
}
private final class DiagramContent: NativeSlot {
  func show(_ block: MermaidBlockView, in ctx: TabCtx, diagram: RichImg?, failure: String?, code: Bool) {
    let toggle: @MainActor () -> Void = { [weak self] in
      block.presentation?.setShowsCode(!code)
      self?.show(block, in: ctx, diagram: diagram, failure: failure, code: !code)
    }
    if let diagram, !code {
      let card = (content as? MermaidCardView) ?? MermaidCardView(frame: .zero)
      card.show(diagram: diagram, source: block.source, showCode: toggle, in: ctx)
      content = card
      return
    }
    let stack = vCol(Gap.small)
    if let failure {
      stack.append(contentLabel("Mermaid couldn’t render this diagram", font: ctx.font(.callout), color: ctx.tint(.failure)))
      stack.append(contentLabel(String(failure.prefix(while: { !$0.isNewline })), font: ctx.font(.callout), color: .secondaryText, selectable: true))
    }
    stack.append(CodeBlockView(code: block.source, language: "mermaid").makeView(in: ctx))
    if diagram != nil {
      let row = NativeStack(.horizontal)
      row.appendSpace()
      row.append(ContentAction("Show Diagram", symbol: "point.3.connected.trianglepath.dotted", in: ctx, action: toggle))
      stack.append(row)
    }
    content = stack
  }
}
class MermaidCardView: NativeSlot {
  fileprivate static let (headerH, pad) = (platformValue(mac: Theme.Control.target + 2 * Gap.extraSmall, ios: CGFloat(40)), platformValue(mac: Gap.large, ios: CGFloat(8)))
  fileprivate var (diagram, scale) = (nil as RichImg?, CGFloat(1))
  private var shown: (source: String, enabled: Bool, appearance: TabThemeAppearance)?
  private var showCode: () -> Void = {}
  #if os(macOS)
    private var sheet: MacChatImagePanel?
    override func viewWillMove(toWindow newWindow: NSWindow?) {
      super.viewWillMove(toWindow: newWindow)
      if newWindow == nil { closePreview() }
    }
    func closePreview() { MacSheetPanel.dismiss(&sheet) }
  #endif
  func show(diagram next: RichImg, source: String, showCode: @escaping () -> Void, in env: TabCtx) {
    let key = (source: source, enabled: env.isEnabled, appearance: TabThemeAppearance(env))
    (self.showCode, scale) = (showCode, max(1, env.displayScale))
    guard diagram?.image !== next.image || shown.map({ $0 != key }) ?? true else { return }
    #if os(macOS)
      if diagram?.image !== next.image { closePreview() }
    #endif
    (diagram, shown) = (next, key)
    let enlarge: @MainActor () -> Void = { [weak self] in self?.presentPreview() }
    let copy = NativeToolCopyButton(showsLabel: platformValue(mac: true, ios: false)).tabWith {
      $0.show(label: sloc("Copy code"), enabled: env.isEnabled, sourceChanged: true) { source }
    }
    let code = ContentAction(sloc("Show Code"), symbol: "chevron.left.forwardslash.chevron.right", iconOnly: true, in: env) { [weak self] in self?.showCode() }
    let full = ContentAction(sloc("View Full Size"), symbol: "arrow.up.left.and.arrow.down.right", iconOnly: true, in: env, action: enlarge)
    code.setToolTip(sloc("Show the diagram’s source"))
    full.setToolTip(sloc("View full size"))
    let lbl = contentLabel(sloc("Diagram"), font: env.font(.caption1, weight: .medium), color: .secondaryText, lines: 1)
    let hdr = NativeStack.spread(
      lbl, [code, full], spacing: platformValue(mac: Gap.small, ios: CGFloat(4)),
      insets: platformValue(mac: ContentInsets(horizontal: Gap.medium, vertical: Gap.extraSmall), ios: .zero))
    hdr.append(copy, fixed: platformValue(mac: nil as CGFloat?, ios: 40))
    let pic = ContentAction(sloc("Mermaid diagram"), in: env, action: enlarge)
    pic.a11y(label: sloc("Mermaid diagram"), value: source, help: sloc("Opens the diagram larger"))
    let box = vCol(platformValue(mac: CGFloat(0), ios: 4), insets: platformValue(mac: ContentInsets.zero, ios: ContentInsets(8)))
    box.append(hdr, fixed: Self.headerH)
    #if os(macOS)
      for btn in [code, full] { btn.setButtonTint(.secondaryLabelColor) }
      (hdr.userInterfaceLayoutDirection, copy.font) = (env.layoutDirection, lbl.font)
      hdr.setSurface(background: env.tint(.hover))
      (pic.title, pic.imagePosition, pic.imageScaling, pic.contentTintColor, pic.image) = ("", .imageOnly, .scaleProportionallyDown, nil, next.nativeImage)
      pic.setToolTip(sloc("Click to enlarge"))
      let body = NativeStack(insets: ContentInsets(Self.pad))
      body.append(pic, share: 1)
      box.append(NativeRule(), fixed: 1 / scale)
      box.append(body, share: 1)
      box.setSurface(background: env.tint(.codeSurface), border: env.tint(.border), borderWidth: 1, cornerRadius: Theme.Radius.large, continuous: false)
      box.backingLayer?.masksToBounds = true
      content = box
    #else
      pic.configuration = nil
      pic.setImage(next.nativeImage.withRenderingMode(.alwaysOriginal), for: .normal)
      pic.imageView?.contentMode = .scaleAspectFit
      box.append(pic, share: 1)
      content = box.card(.card(tint: .codeSurface, stroke: .border), radius: Theme.Radius.large, in: env)
    #endif
  }
  static func size(for natural: CGSize, width: CGFloat, scale: CGFloat, proposedHeight: CGFloat? = nil) -> CGSize {
    let extra = platformValue(mac: 1 / max(1, scale) + 2 * pad, ios: 4 + 2 * pad)
    let (chrome, cap) = (headerH + extra, min(640, natural.height))
    let ideal = ChatImageZoom.fitted(natural, in: cgSize(max(0, width - 2 * pad), cap))
    return cgSize(width, chrome + (proposedHeight.map { min(cap, max(0, $0 - chrome)) } ?? ideal.height))
  }
  override func preferredSize(in limit: CtrlLimit) -> CGSize {
    diagram.map { Self.size(for: $0.size, width: limit.width ?? $0.size.width + 2 * Self.pad, scale: scale, proposedHeight: limit.height) } ?? .zero
  }
  private func presentPreview() {
    guard let diagram else { return }
    let img = diagram.nativeImage
    #if os(macOS)
      sheet = MacChatImagePanel.present(image: img, natural: img.size, title: sloc("Diagram"), document: nil, from: self)
    #else
      containingController?.present(UINavigationController(rootViewController: MobileChatImageViewer(image: img, natural: diagram.size, title: "Diagram", document: nil)), animated: true)
    #endif
  }
}
#if os(macOS)
  struct MacMermaidCard {
    let diagram: RichImg
    let source: String
    let showCode: () -> Void
    static func request(for block: MDBlock, style: TTStyle) -> RichReq? {
      guard case .code(let lang, let source) = block, CodeHighlighting.fenceName(lang) == "mermaid",
        style.isEnabled, let vals = style.environment.values, !vals.markdownBlockIsOpen
      else { return nil }
      return RichReq(kind: .mermaid(dark: vals.isDark), source: source)
    }
    static func cachedHeight(for block: MDBlock, style: TTStyle, width: CGFloat) -> CGFloat? {
      guard let req = request(for: block, style: style), let diagram = RichBlockRenderer.shared.cached(req), let env = style.environment.values else { return nil }
      return Card.size(for: diagram.size, width: width, scale: env.displayScale).height.rounded(.up)
    }
    static func sourceKey(rowID: String, piece: Int) -> String { "mermaid-\(rowID)-\(piece)" }
    final class Card: MermaidCardView, TranscriptTableBlockSurface {
      var (piece, offeredWidth) = (-1, CGFloat(0))
      var markdownTable: MDTable? { nil }
      var sizeChanged: (() -> Void)?
      var idealHeight: CGFloat { diagram.map { Self.size(for: $0.size, width: offeredWidth, scale: scale).height.rounded(.up) } ?? 0 }
      func show(_ val: MacMermaidCard, in env: TabCtx) { show(diagram: val.diagram, source: val.source, showCode: val.showCode, in: env) }
    }
  }
#endif
