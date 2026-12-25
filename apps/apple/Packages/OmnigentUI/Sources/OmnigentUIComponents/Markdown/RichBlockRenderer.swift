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
  case math(display: Bool, size: Double)
  case mermaid(dark: Bool)
}
nonisolated struct RichBlockRequest: Hashable, Sendable {
  var kind: RichBlockKind
  var source: String
}
nonisolated struct RenderedRichBlock: Sendable {
  let image: CGImage
  let scale, baseline: CGFloat
  let size: CGSize
  init(image: CGImage, scale: CGFloat, size: CGSize, baseline: CGFloat) {
    (self.image, self.scale, self.size, self.baseline) = (image, scale, size, baseline)
  }
}
nonisolated enum RichBlockError: LocalizedError, Equatable {
  case unavailable(String)
  case invalidSource(String)
  case malformedResult
  case loadFailed(String)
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
  private var page: Task<WKWebView, any Error>?
  private var pageLoad: CheckedContinuation<Void, any Error>?
  private var (mermaidLoad, queue) = (nil as Task<Void, any Error>?, nil as Task<Void, Never>?)
  private var inFlight: [RichReq: Task<RichImg, any Error>] = [:]
  private var cache = BoundedCache<RichReq, RichImg>(limit: 160)
  init(resources: Bundle = .module) {
    self.resources = resources
    super.init()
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
    return cache.value(for: req) { rendered }
  }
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
      script = "return await omnigentRender.math(source, display, size)"
      args = ["source": req.source, "display": display, "size": size]
    case .mermaid(let dark):
      try await singleFlight(\.mermaidLoad) {
        let url = try self.asset("mermaid.min.js", "lzma", "diagram")
        let src = try await Task.detached(priority: .userInitiated) {
          try Self.unpackMermaid(try Data(contentsOf: url))
        }.value
        _ = try await view.evaluateJavaScript(src + "\n;true")
      }
      script = "return await omnigentRender.mermaid(source, dark)"
      args = ["source": req.source, "dark": dark]
    }
    let raw = try await view.callAsyncJavaScript(script, arguments: args, contentWorld: .page)
    guard let fields = raw as? [String: Any] else { throw RichErr.malformedResult }
    if let msg = fields["error"] as? String { throw RichErr.invalidSource(msg) }
    guard let wid = fields["width"] as? Double, let hgt = fields["height"] as? Double,
      wid > 0, hgt > 0
    else { throw RichErr.malformedResult }
    let size = cgSize(min(wid, Self.pageWidth), min(hgt, Self.maxHeight))
    view.frame = cgRect(0, 0, Self.pageWidth, max(size.height, 1024))
    let cfg = WKSnapshotConfiguration()
    cfg.rect = CGRect(origin: .zero, size: size)
    let (img, scale) = try Self.cgImage(
      try await view.takeSnapshot(configuration: cfg), points: size)
    return RichImg(
      image: img, scale: scale, size: size, baseline: fields["baseline"] as? Double ?? size.height)
  }
  private func asset(_ name: String, _ ext: String, _ what: String) throws -> URL {
    guard let url = resources.url(forResource: name, withExtension: ext, subdirectory: "RichRender")
    else { throw RichErr.unavailable(what) }
    return url
  }
  private func makePage() async throws -> WKWebView {
    let (url, cfg) = (try asset("render", "html", "math and diagram"), WKWebViewConfiguration())
    cfg.websiteDataStore = .nonPersistent()
    cfg.preferences.javaScriptCanOpenWindowsAutomatically = false
    let view = WKWebView(frame: cgRect(0, 0, Self.pageWidth, 1024), configuration: cfg)
    #if os(macOS)
      if view.responds(to: NSSelectorFromString("_setDrawsBackground:")) {
        view.setValue(false, forKey: "drawsBackground")
      }
    #else
      (view.isOpaque, view.backgroundColor, view.scrollView.backgroundColor) = (
        false, .clear, .clear
      )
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
    guard let source = String(bytes: script, encoding: .utf8) else {
      throw RichErr.unavailable("diagram")
    }
    return source
  }
  static func cgImage(_ snapshot: NativeImage, points: CGSize) throws -> (CGImage, CGFloat) {
    #if os(macOS)
      guard let img = unsafe snapshot.cgImage(forProposedRect: nil, context: nil, hints: nil)
      else { throw RichErr.malformedResult }
    #else
      guard let img = snapshot.cgImage else { throw RichErr.malformedResult }
    #endif
    return (img, CGFloat(img.width) / max(points.width, 1))
  }
  func webView(
    _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
    decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
  ) { decisionHandler(action.request.url?.isFileURL == true && pageLoad != nil ? .allow : .cancel) }
  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) {
    pageLoad?.resume()
    pageLoad = nil
  }
  func webView(_ webView: WKWebView, didFail nav: WKNavigation?, withError err: any Error) {
    failLoad(err)
  }
  func webView(
    _ webView: WKWebView, didFailProvisionalNavigation nav: WKNavigation?, withError err: any Error
  ) { failLoad(err) }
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
    let req = RichReq(kind: .math(display: true, size: ctx.typeRamp.body), source: tex)
    result.show(req, in: ctx) { typeset, failure in
      let equation: NativeView
      if let typeset {
        #if os(macOS)
          let pix = NSImage(cgImage: typeset.image, size: typeset.size)
          pix.isTemplate = true
          let view = NSImageView(image: pix)
          view.contentTintColor = .labelColor
        #else
          let pix = UIImage(cgImage: typeset.image, scale: typeset.scale, orientation: .up)
          let view = UIImageView(image: pix.withRenderingMode(.alwaysTemplate))
          view.tintColor = .label
        #endif
        equation = view
      } else {
        equation = contentLabel(
          MathText.unicode(tex), font: .systemFont(ofSize: ctx.typeRamp.body * 1.1), lines: 1,
          selectable: true)
      }
      let box = NativeStack(insets: .edges(0, Gap.small))
      box.append(equation, share: 1)
      box.setToolTip(failure.map { tex + "\n\n" + $0 } ?? tex)
      box.configureAccessibility(
        label: "Math", value: tex, help: failure, role: .staticText, isElement: true)
      box.attachContextMenu {
        [NativeMenuItem(title: "Copy TeX", symbol: "doc.on.doc") { Pasteboard.copy(tex) }]
      }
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
  func show(
    _ req: RichReq, in ctx: TabCtx, onRender: @escaping @MainActor () -> Void = {},
    build: @escaping @MainActor (RichImg?, String?) -> NativeView
  ) {
    pending?.cancel()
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
            $0.show(
              self, in: ctx, diagram: diagram, failure: failure,
              code: presentation?.showsCode ?? false)
          }
        })
    }
  }
}
private final class DiagramContent: NativeSlot {
  func show(
    _ block: MermaidBlockView, in ctx: TabCtx, diagram: RichImg?, failure: String?, code: Bool
  ) {
    let toggle: @MainActor () -> Void = { [weak self] in
      block.presentation?.setShowsCode(!code)
      self?.show(block, in: ctx, diagram: diagram, failure: failure, code: !code)
    }
    if let diagram, !code {
      #if os(macOS)
        content = MacMermaidCard.Card(frame: .zero).tabWith {
          $0.show(MacMermaidCard(diagram: diagram, source: block.source, showCode: toggle), in: ctx)
        }
      #else
        let img = UIImage(cgImage: diagram.image, scale: diagram.scale, orientation: .up)
        let enlarge: @MainActor () -> Void = { [weak self] in
          let viewer = MobileChatImageViewer(
            image: img, natural: diagram.size, title: "Diagram", document: nil)
          self?.containingController?.present(
            UINavigationController(rootViewController: viewer), animated: true)
        }
        let copy = NativeToolCopyButton(frame: .zero).tabWith {
          $0.show(label: "Copy code", sourceChanged: true) { block.source }
        }
        let header = NativeStack.spread(
          ctx.muted("Diagram", style: .caption1),
          [
            ContentAction(
              "Show Code", symbol: "chevron.left.forwardslash.chevron.right", iconOnly: true,
              in: ctx,
              action: toggle),
            ContentAction(
              "View Full Size", symbol: "arrow.up.left.and.arrow.down.right", iconOnly: true,
              in: ctx,
              action: enlarge),
          ], spacing: 4)
        header.append(copy, fixed: 40)
        let pic = DiagramButton(frame: .zero)
        pic.natural = diagram.size
        pic.a11y(label: "Mermaid diagram", value: block.source, help: "Opens the diagram larger")
        pic.setImage(img.withRenderingMode(.alwaysOriginal), for: .normal)
        pic.imageView?.contentMode = .scaleAspectFit
        pic.addAction(.init { _ in enlarge() }, for: .primaryActionTriggered)
        content = vCol(4, insets: ContentInsets(8), [header, pic]).card(
          .card(tint: .codeSurface, stroke: .border), radius: Theme.Radius.large, in: ctx)
      #endif
      return
    }
    let stack = vCol(Gap.small)
    if let failure {
      stack.append(
        contentLabel(
          "Mermaid couldn’t render this diagram", font: ctx.font(.callout),
          color: ctx.tint(.failure)))
      stack.append(
        contentLabel(
          String(failure.prefix(while: { !$0.isNewline })), font: ctx.font(.callout),
          color: .secondaryText, selectable: true))
    }
    stack.append(CodeBlockView(code: block.source, language: "mermaid").makeView(in: ctx))
    if diagram != nil {
      let row = NativeStack(.horizontal)
      row.appendSpace()
      row.append(
        ContentAction(
          "Show Diagram", symbol: "point.3.connected.trianglepath.dotted", in: ctx, action: toggle))
      stack.append(row)
    }
    content = stack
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
      guard let req = request(for: block, style: style),
        let diagram = RichBlockRenderer.shared.cached(req), let env = style.environment.values
      else { return nil }
      return Card.size(for: diagram.size, width: width, scale: env.displayScale).height.rounded(.up)
    }
    static func sourceKey(rowID: String, piece: Int) -> String { "mermaid-\(rowID)-\(piece)" }
    final class Card: NativeLayoutView, TranscriptTableBlockSurface {
      var (piece, offeredWidth) = (-1, CGFloat(0))
      var markdownTable: MDTable? { nil }
      var sizeChanged: (() -> Void)?
      var idealHeight: CGFloat {
        card.map {
          Self.size(for: $0.diagram.size, width: offeredWidth, scale: scale).height.rounded(.up)
        }
          ?? 0
      }
      private let (header, divider) = (NativeView(frame: .zero), NativeRule())
      private let label = NativeLabel(String(localized: "Diagram"), secondary: true, lines: 1)
      private let (code, enlarge, preview) = (MacPressButton(), MacPressButton(), MacPressButton())
      private let (copy, picture) = (NativeToolCopyButton(showsLabel: true), NSImageView())
      private var (card, sheet) = (nil as MacMermaidCard?, nil as MacChatImagePanel?)
      private var (scale, rightToLeft) = (CGFloat(1), false)
      private static let headerHeight = Theme.Control.target + 2 * Gap.extraSmall
      override init(frame: CGRect) {
        super.init(frame: frame)
        backingLayer?.masksToBounds = true
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        (label.lineBreakMode, copy.font) = (.byTruncatingTail, label.font)
        func icon(_ btn: NSButton, _ sym: String?, _ lbl: String, _ tip: String, _ act: Selector) {
          btn.configureIcon(
            sym, label: lbl, tip: tip, accessibleCell: true, target: self, action: act)
        }
        icon(
          code, "chevron.left.forwardslash.chevron.right", String(localized: "Show Code"),
          String(localized: "Show the diagram’s source"), #selector(showSource))
        icon(
          enlarge, "arrow.up.left.and.arrow.down.right", String(localized: "View Full Size"),
          String(localized: "View full size"), #selector(showPreview))
        icon(
          preview, nil, String(localized: "Mermaid diagram"), String(localized: "Click to enlarge"),
          #selector(showPreview))
        preview.a11y(help: String(localized: "Opens the diagram larger"))
        picture.imageScaling = .scaleProportionallyDown
        picture.setAccessibilityElement(false)
        addSubviews([header, divider, label, code, enlarge, copy, picture, preview])
      }
      func show(_ val: MacMermaidCard, in env: TabCtx) {
        if card?.diagram.image !== val.diagram.image {
          closePreview()
          picture.image = NSImage(cgImage: val.diagram.image, size: val.diagram.size)
        }
        let (enabled, rtl) = (env.isEnabled, env.isRightToLeft)
        (card, scale, rightToLeft) = (val, max(1, env.displayScale), rtl)
        label.alignRTL(rtl)
        (code.isEnabled, enlarge.isEnabled, preview.isEnabled) = (enabled, enabled, enabled)
        preview.a11y(value: val.source)
        copy.show(label: String(localized: "Copy code"), enabled: enabled) { val.source }
        setSurface(
          background: env.tint(.codeSurface), border: env.tint(.border), borderWidth: 1,
          cornerRadius: Theme.Radius.large, continuous: false)
        header.setSurface(background: env.tint(.hover))
        requestLayout()
      }
      override func preferredSize(in limit: CtrlLimit) -> CGSize {
        guard let card else { return .zero }
        return Self.size(
          for: card.diagram.size, width: limit.width ?? card.diagram.size.width + 2 * Gap.large,
          scale: scale, proposedHeight: limit.height)
      }
      static func size(
        for natural: CGSize, width: CGFloat, scale: CGFloat, proposedHeight: CGFloat? = nil
      ) -> CGSize {
        let chrome = headerHeight + 1 / max(1, scale) + 2 * Gap.large
        let cap = min(640, natural.height)
        let ideal = ChatImageZoom.fitted(natural, in: cgSize(max(0, width - 2 * Gap.large), cap))
        return cgSize(
          width, chrome + (proposedHeight.map { min(cap, max(0, $0 - chrome)) } ?? ideal.height))
      }
      override func arrange(in rect: CGRect) {
        let (fullW, hgt, border) = (rect.width, Self.headerHeight, 1 / scale)
        header.place(x: 0, y: 0, width: fullW, height: hgt)
        divider.place(x: 0, y: hgt, width: fullW, height: border)
        let target = Theme.Control.target
        let caption =
          copy.attributedTitle.size().width + (copy.image?.size.width ?? 0) + Gap.extraSmall
        let copyW =
          fullW >= 2 * Gap.medium + label.intrinsicContentSize.width + 3 * Gap.small + 2 * target
            + caption ? max(target, caption) : target
        copy.imagePosition = copyW > target ? .imageLeading : .imageOnly
        let labelH = label.intrinsicContentSize.height
        placeHeaderBar(
          width: fullW, top: Gap.extraSmall,
          trailing: [(copy, copyW), (enlarge, target), (code, target)],
          label: label, labelY: (hgt - labelH) / 2, labelHeight: labelH, rtl: rightToLeft)
        preview.place(
          x: 0, y: hgt + border, width: fullW, height: max(0, rect.height - hgt - border))
        picture.place(in: preview.frame.insetBy(dx: Gap.large, dy: Gap.large))
      }
      @objc private func showSource() { card?.showCode() }
      @objc private func showPreview() {
        guard let img = picture.image else { return }
        sheet = MacChatImagePanel.present(
          image: img, natural: img.size, title: String(localized: "Diagram"), document: nil,
          from: self)
      }
      override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { closePreview() }
      }
      func closePreview() {
        let win = sheet
        sheet = nil
        if let win { win.sheetParent?.endSheet(win) }
      }
    }
  }
#else
  private final class DiagramButton: TouchPrimaryActionButton, NativeMeasuring {
    var natural = CGSize.zero
    func preferredSize(in limit: CtrlLimit) -> CGSize {
      let wid = min(natural.width, limit.width ?? natural.width)
      return cgSize(wid, min(640, natural.height * wid / max(1, natural.width)))
    }
  }
#endif
