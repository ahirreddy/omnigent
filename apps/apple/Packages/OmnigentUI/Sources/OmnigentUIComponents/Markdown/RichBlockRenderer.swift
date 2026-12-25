import CoreGraphics
import Foundation
import OmnigentPlatform
import WebKit

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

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
  let scale: CGFloat
  let size: CGSize
  let baseline: CGFloat
}

nonisolated enum RichBlockError: LocalizedError, Equatable {
  case unavailable(String)
  case invalidSource(String)
  case malformedResult
  case loadFailed(String)

  var errorDescription: String? {
    switch self {
    case .unavailable(let what): "The \(what) renderer is not part of this build."
    case .invalidSource(let message): message
    case .malformedResult: "The renderer returned an unexpected result."
    case .loadFailed(let reason): "The renderer page did not load: \(reason)"
    }
  }
}

@MainActor
final class RichBlockRenderer: NSObject, WKNavigationDelegate {
  static let shared = RichBlockRenderer()
  private static let pageWidth: CGFloat = 4096
  private static let maxHeight: CGFloat = 8192

  private let resources: Bundle
  private var page: Task<WKWebView, any Error>?
  private var pageLoad: CheckedContinuation<Void, any Error>?
  private var mermaidLoad: Task<Void, any Error>?
  private var queue: Task<Void, Never>?
  private var inFlight: [RichBlockRequest: Task<RenderedRichBlock, any Error>] = [:]
  private var cache = BoundedCache<RichBlockRequest, RenderedRichBlock>(limit: 160)

  init(resources: Bundle = .module) {
    self.resources = resources
    super.init()
  }

  func cached(_ request: RichBlockRequest) -> RenderedRichBlock? { cache.cached(request) }

  func render(_ request: RichBlockRequest) async throws -> RenderedRichBlock {
    if let hit = cache.cached(request) { return hit }
    if let running = inFlight[request] { return try await running.value }
    let previous = queue
    let task = Task { @MainActor in
      _ = await previous?.value
      return try await self.draw(request)
    }
    (queue, inFlight[request]) = (Task { _ = await task.result }, task)
    defer { inFlight[request] = nil }
    let rendered = try await task.value
    return cache.value(for: request) { rendered }
  }

  private func draw(_ request: RichBlockRequest) async throws -> RenderedRichBlock {
    let view = try await loadedPage()
    view.frame = CGRect(x: 0, y: 0, width: Self.pageWidth, height: 1024)
    let result: Any?
    switch request.kind {
    case .math(let display, let size):
      result = try await view.callAsyncJavaScript(
        "return await omnigentRender.math(source, display, size)",
        arguments: ["source": request.source, "display": display, "size": size], contentWorld: .page)
    case .mermaid(let dark):
      try await loadMermaid(into: view)
      result = try await view.callAsyncJavaScript(
        "return await omnigentRender.mermaid(source, dark)",
        arguments: ["source": request.source, "dark": dark], contentWorld: .page)
    }
    guard let fields = result as? [String: Any] else { throw RichBlockError.malformedResult }
    if let message = fields["error"] as? String { throw RichBlockError.invalidSource(message) }
    guard let width = fields["width"] as? Double, let height = fields["height"] as? Double,
      width > 0, height > 0
    else { throw RichBlockError.malformedResult }
    let size = CGSize(width: min(width, Self.pageWidth), height: min(height, Self.maxHeight))
    view.frame = CGRect(x: 0, y: 0, width: Self.pageWidth, height: max(size.height, 1024))
    let configuration = WKSnapshotConfiguration()
    configuration.rect = CGRect(origin: .zero, size: size)
    let (image, scale) = try Self.cgImage(
      try await view.takeSnapshot(configuration: configuration), points: size)
    return RenderedRichBlock(
      image: image, scale: scale, size: size, baseline: fields["baseline"] as? Double ?? size.height
    )
  }

  private func loadedPage() async throws -> WKWebView {
    if let page { return try await page.value }
    let task = Task { @MainActor in try await self.makePage() }
    page = task
    do { return try await task.value } catch {
      page = nil
      throw error
    }
  }

  private func makePage() async throws -> WKWebView {
    guard
      let url = resources.url(
        forResource: "render", withExtension: "html", subdirectory: "RichRender")
    else { throw RichBlockError.unavailable("math and diagram") }
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
    let view = WKWebView(
      frame: CGRect(x: 0, y: 0, width: Self.pageWidth, height: 1024), configuration: configuration)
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
    try await withCheckedThrowingContinuation { continuation in
      pageLoad = continuation
      view.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }
    return view
  }

  private func loadMermaid(into view: WKWebView) async throws {
    if let mermaidLoad {
      try await mermaidLoad.value
      return
    }
    let task = Task { @MainActor in
      guard
        let url = resources.url(
          forResource: "mermaid.min.js", withExtension: "lzma", subdirectory: "RichRender")
      else { throw RichBlockError.unavailable("diagram") }
      let source = try await Task.detached(priority: .userInitiated) {
        try Self.unpackMermaid(try Data(contentsOf: url))
      }.value
      _ = try await view.evaluateJavaScript(source + "\n;true")
    }
    mermaidLoad = task
    do { try await task.value } catch {
      mermaidLoad = nil
      throw error
    }
  }

  nonisolated static func unpackMermaid(_ packed: Data) throws -> String {
    // swiftlint:disable:next legacy_objc_type
    let script = try (packed as NSData).decompressed(using: .lzma) as Data
    guard let source = String(bytes: script, encoding: .utf8) else {
      throw RichBlockError.unavailable("diagram")
    }
    return source
  }

  static func cgImage(_ snapshot: NativeImage, points: CGSize) throws -> (CGImage, CGFloat) {
    #if os(macOS)
      guard let image = unsafe snapshot.cgImage(forProposedRect: nil, context: nil, hints: nil)
      else { throw RichBlockError.malformedResult }
    #else
      guard let image = snapshot.cgImage else { throw RichBlockError.malformedResult }
    #endif
    return (image, CGFloat(image.width) / max(points.width, 1))
  }

  func webView(
    _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
  ) {
    decisionHandler(
      navigationAction.request.url?.isFileURL == true && pageLoad != nil ? .allow : .cancel)
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) {
    pageLoad?.resume()
    pageLoad = nil
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation?, withError error: any Error)
  { failLoad(error) }

  func webView(
    _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation?,
    withError error: any Error
  ) { failLoad(error) }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    failLoad(RichBlockError.loadFailed("the web content process ended"))
    (page, mermaidLoad) = (nil, nil)
  }

  private func failLoad(_ error: any Error) {
    pageLoad?.resume(throwing: RichBlockError.loadFailed(error.localizedDescription))
    pageLoad = nil
  }
}

struct MathBlockView {
  let tex: String

  func makeView(in context: NativeViewContext) -> NativeView {
    let result = RichBlockContent(frame: .zero)
    result.show(
      RichBlockRequest(kind: .math(display: true, size: context.typeRamp.body), source: tex),
      in: context
    ) { typeset, failure in
      NativeScrollPane(
        content: EquationView(tex: tex, image: typeset, failure: failure, context: context),
        axis: .horizontal, centersShortContent: true)
    }
    return result
  }
}

final class RichBlockContent: NativeSlot {
  private var pending: Task<Void, Never>?
  isolated deinit { pending?.cancel() }

  func show(
    _ request: RichBlockRequest, in context: NativeViewContext,
    onRender: @escaping @MainActor () -> Void = {},
    build: @escaping @MainActor (RenderedRichBlock?, String?) -> NativeView
  ) {
    pending?.cancel()
    if context.markdownBlockIsOpen {
      content = build(nil, nil)
    } else if let image = RichBlockRenderer.shared.cached(request) {
      content = build(image, nil)
    } else {
      content = build(nil, nil)
      pending = Task { [weak self] in
        do {
          let result = try await RichBlockRenderer.shared.render(request)
          guard let self, !Task.isCancelled else { return }
          content = build(result, nil)
          onRender()
        } catch {
          if !Task.isCancelled { self?.content = build(nil, error.localizedDescription) }
        }
      }
    }
  }
}

private final class EquationView: NativeLayoutView {
  private let equation: NativeView
  private let size: CGSize

  init(tex: String, image: RenderedRichBlock?, failure: String?, context: NativeViewContext) {
    if let image {
      #if os(macOS)
        let pixels = NSImage(cgImage: image.image, size: image.size)
        pixels.isTemplate = true
        let view = NSImageView(image: pixels)
        view.contentTintColor = .labelColor
      #else
        let pixels = UIImage(cgImage: image.image, scale: image.scale, orientation: .up)
        let view = UIImageView(image: pixels.withRenderingMode(.alwaysTemplate))
        view.tintColor = .label
      #endif
      (size, equation) = (image.size, view)
    } else {
      let text = contentLabel(
        MathText.unicode(tex), font: .systemFont(ofSize: context.typeRamp.body * 1.1),
        lines: 1, selectable: true)
      (size, equation) = (text.contentSizeThatFits(), text)
    }
    super.init(frame: .zero)
    addSubview(equation)
    setToolTip(failure.map { tex + "\n\n" + $0 } ?? tex)
    configureAccessibility(
      label: "Math", value: tex, help: failure, role: .staticText, isElement: true)
    attachContextMenu {
      [NativeMenuItem(title: "Copy TeX", symbol: "doc.on.doc") { Pasteboard.copy(tex) }]
    }
    #if os(macOS)
      equation.menu = menu
    #else
      accessibilityCustomActions = [
        UIAccessibilityCustomAction(name: "Copy TeX") { _ in
          Pasteboard.copy(tex)
          return true
        }
      ]
    #endif
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: size.width, height: size.height + 2 * Theme.Spacing.small)
  }
  override func arrange(in rect: CGRect) {
    equation.place(in: rect.insetBy(dx: 0, dy: Theme.Spacing.small))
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

  func makeView(in context: NativeViewContext) -> NativeView {
    let result = RichBlockContent(frame: .zero)
    result.show(
      RichBlockRequest(kind: .mermaid(dark: context.isDark), source: source), in: context,
      onRender: { if let presentation, !presentation.showsCode { presentation.rendered() } },
      build: { diagram, failure in
        let card = DiagramContent(frame: .zero)
        card.show(
          self, in: context, diagram: diagram, failure: failure,
          code: presentation?.showsCode ?? false)
        return card
      })
    return result
  }
}

private final class DiagramContent: NativeSlot {
  func show(
    _ block: MermaidBlockView, in context: NativeViewContext, diagram: RenderedRichBlock?,
    failure: String?, code: Bool
  ) {
    let toggle: @MainActor () -> Void = { [weak self] in
      block.presentation?.setShowsCode(!code)
      self?.show(block, in: context, diagram: diagram, failure: failure, code: !code)
    }
    if let diagram, !code {
      #if os(macOS)
        content = MacMermaidCard(diagram: diagram, source: block.source, showCode: toggle)
          .makeView(in: context)
      #else
        content = makeMobileDiagramCard(diagram, source: block.source, context: context, toggle: toggle)
      #endif
      return
    }
    let stack = NativeStack(spacing: Theme.Spacing.small)
    if let failure {
      stack.append(
        contentLabel(
          "Mermaid couldn’t render this diagram", font: context.font(.callout),
          color: ThemeColor.failure.resolve(in: context)))
      stack.append(
        contentLabel(
          String(failure.prefix(while: { !$0.isNewline })), font: context.font(.callout),
          color: .secondaryText, selectable: true))
    }
    stack.append(CodeBlockView(code: block.source, language: "mermaid").makeView(in: context))
    if diagram != nil {
      let row = NativeStack(.horizontal)
      row.appendSpace()
      row.append(
        ContentAction(
          "Show Diagram", symbol: "point.3.connected.trianglepath.dotted", in: context, action: toggle
        ))
      stack.append(row)
    }
    content = stack
  }

  #if os(iOS)
    private func makeMobileDiagramCard(
      _ diagram: RenderedRichBlock, source: String, context: NativeViewContext,
      toggle: @escaping @MainActor () -> Void
    ) -> NativeView {
      let stack = NativeStack(spacing: 4, insets: ContentInsets(8))
      stack.backdrop = ThemeBackdrop(
        .card(tint: .codeSurface, stroke: .border), in: context, radius: Theme.Radius.large)
      let header = NativeStack(.horizontal, spacing: 4)
      header.append(
        contentLabel("Diagram", font: context.font(.caption1), color: .secondaryText), share: 1)
      header.append(
        ContentAction(
          "Show Code", symbol: "chevron.left.forwardslash.chevron.right", iconOnly: true,
          in: context, action: toggle))
      let image = UIImage(cgImage: diagram.image, scale: diagram.scale, orientation: .up)
      let enlarge: @MainActor () -> Void = { [weak self] in
        self?.containingController?.present(
          UINavigationController(
            rootViewController: MobileChatImageViewer(
              image: image, natural: diagram.size, title: "Diagram", document: nil)),
          animated: true)
      }
      header.append(
        ContentAction(
          "View Full Size", symbol: "arrow.up.left.and.arrow.down.right", iconOnly: true,
          in: context, action: enlarge))
      let copy = MobileToolCopyButton(frame: .zero)
      copy.show(label: "Copy code", sourceChanged: true) { source }
      header.append(copy, fixed: 40)
      stack.append(header)
      let picture = DiagramButton(frame: .zero)
      picture.natural = diagram.size
      picture.configureAccessibility(
        label: "Mermaid diagram", value: source, help: "Opens the diagram larger")
      picture.setImage(image.withRenderingMode(.alwaysOriginal), for: .normal)
      picture.imageView?.contentMode = .scaleAspectFit
      picture.addAction(UIAction { _ in enlarge() }, for: .primaryActionTriggered)
      stack.append(picture)
      return stack
    }
  #endif
}

#if os(macOS)
  struct MacMermaidCard: NativeControlConfiguration {
    typealias Control = Card
    typealias Coordinator = Void
    let diagram: RenderedRichBlock
    let source: String
    let showCode: () -> Void

    static func request(for block: MarkdownBlock, style: TranscriptTableTextStyle)
      -> RichBlockRequest?
    {
      guard case .code(let language, let source) = block,
        CodeHighlighting.fenceName(language) == "mermaid", style.isEnabled,
        let values = style.environment.values, !values.markdownBlockIsOpen
      else { return nil }
      return RichBlockRequest(kind: .mermaid(dark: values.colorScheme == .dark), source: source)
    }

    static func cachedHeight(
      for block: MarkdownBlock, style: TranscriptTableTextStyle, width: CGFloat
    ) -> CGFloat? {
      guard let request = request(for: block, style: style),
        let diagram = RichBlockRenderer.shared.cached(request),
        let environment = style.environment.values
      else { return nil }
      return Card.size(for: diagram.size, width: width, scale: environment.displayScale).height
        .rounded(.up)
    }

    static func sourceKey(rowID: String, piece: Int) -> String { "mermaid-\(rowID)-\(piece)" }
    func makeControl(context: Context) -> Card { Card(frame: .zero) }
    func refresh(_ view: Card, context: Context) { view.show(self, in: context.environment) }
    static func releaseControl(_ view: Card, coordinator: Void) { view.closePreview() }
    func measure(_ proposal: ControlSizeLimit, control nsView: Card, context: Context) -> CGSize? {
      Card.size(
        for: diagram.size, width: proposal.width ?? diagram.size.width + 2 * Theme.Spacing.large,
        scale: context.environment.displayScale, proposedHeight: proposal.height)
    }

    final class Card: NativeLayoutView, TranscriptTableBlockSurface {
      var piece = -1
      var offeredWidth: CGFloat = 0
      var markdownTable: MarkdownTable? { nil }
      var sizeChanged: (() -> Void)?
      var idealHeight: CGFloat {
        card.map {
          Self.size(for: $0.diagram.size, width: offeredWidth, scale: scale).height.rounded(.up)
        } ?? 0
      }

      private let header = NativeView(frame: .zero)
      private let divider = NativeRule()
      private let label = NativeLabel(String(localized: "Diagram"), secondary: true, lines: 1)
      private let code = MacPressButton()
      private let enlarge = MacPressButton()
      private let copy = MacToolCopyButton(showsLabel: true)
      private let picture = NSImageView()
      private let preview = MacPressButton()
      private var card: MacMermaidCard?
      private var sheet: MacChatImagePanel?
      private var scale: CGFloat = 1
      private var rightToLeft = false
      private static let headerHeight = Theme.Control.target + 2 * Theme.Spacing.extraSmall

      override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        (label.font, label.lineBreakMode) = (
          .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium), .byTruncatingTail
        )
        copy.font = label.font
        for (button, title, icon, tip, action) in [
          (
            code, String(localized: "Show Code"),
            "chevron.left.forwardslash.chevron.right" as String?,
            String(localized: "Show the diagram’s source"), #selector(showSource)
          ),
          (
            enlarge, String(localized: "View Full Size"), "arrow.up.left.and.arrow.down.right",
            String(localized: "View full size"), #selector(showPreview)
          ),
          (
            preview, String(localized: "Mermaid diagram"), nil,
            String(localized: "Click to enlarge"), #selector(showPreview)
          ),
        ] {
          (
            button.cell, button.isBordered, button.title, button.imagePosition,
            button.contentTintColor, button.target, button.action
          ) = (
            MacPressButton.AccessibleCell(), false, "", .imageOnly, .secondaryLabelColor, self,
            action
          )
          if let icon {
            button.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
          }
          button.configureAccessibility(label: title)
          button.setToolTip(tip)
        }
        preview.configureAccessibility(help: String(localized: "Opens the diagram larger"))
        picture.imageScaling = .scaleProportionallyDown
        picture.setAccessibilityElement(false)
        for view in [header, divider, label, code, enlarge, copy, picture, preview] as [NSView] {
          addSubview(view)
        }
      }

      func show(_ value: MacMermaidCard, in environment: NativeViewContext) {
        if card?.diagram.image !== value.diagram.image {
          closePreview()
          picture.image = NSImage(cgImage: value.diagram.image, size: value.diagram.size)
        }
        let enabled = environment.isEnabled
        (
          card, scale, rightToLeft, label.alignment, code.isEnabled, enlarge.isEnabled,
          preview.isEnabled
        ) = (
          value, max(1, environment.displayScale), environment.layoutDirection == .rightToLeft,
          environment.layoutDirection == .rightToLeft ? .right : .left, enabled, enabled, enabled
        )
        preview.configureAccessibility(value: value.source)
        copy.show(label: String(localized: "Copy code"), enabled: enabled) { value.source }
        setSurface(
          background: ThemeColor.codeSurface.resolve(in: environment),
          border: ThemeColor.border.resolve(in: environment), borderWidth: 1,
          cornerRadius: Theme.Radius.large, continuous: false)
        header.setSurface(background: ThemeColor.hover.resolve(in: environment))
        requestLayout()
      }

      static func size(
        for natural: CGSize, width: CGFloat, scale: CGFloat, proposedHeight: CGFloat? = nil
      ) -> CGSize {
        let chrome = headerHeight + 1 / max(1, scale) + 2 * Theme.Spacing.large
        let cap = min(640, natural.height)
        let ideal = ChatImageZoom.fitted(
          natural, in: CGSize(width: max(0, width - 2 * Theme.Spacing.large), height: cap))
        return CGSize(
          width: width,
          height: chrome + (proposedHeight.map { min(cap, max(0, $0 - chrome)) } ?? ideal.height))
      }

      override func arrange(in rect: CGRect) {
        let (fullWidth, height, border) = (rect.width, Self.headerHeight, 1 / scale)
        header.place(x: 0, y: 0, width: fullWidth, height: height)
        divider.place(x: 0, y: height, width: fullWidth, height: border)
        let (pad, gap, target) = (Theme.Spacing.medium, Theme.Spacing.small, Theme.Control.target)
        let caption =
          copy.attributedTitle.size().width + (copy.image?.size.width ?? 0)
          + Theme.Spacing.extraSmall
        let copyWidth =
          fullWidth >= 2 * pad + label.intrinsicContentSize.width + 3 * gap + 2 * target + caption
          ? max(target, caption) : target
        copy.imagePosition = copyWidth > target ? .imageLeading : .imageOnly
        var edge = fullWidth - pad
        for (button, width) in [(copy as NSButton, copyWidth), (enlarge, target), (code, target)] {
          button.place(
            x: rightToLeft ? fullWidth - edge : edge - width, y: Theme.Spacing.extraSmall,
            width: width, height: target)
          edge -= width + gap
        }
        let labelHeight = label.intrinsicContentSize.height
        label.place(
          x: rightToLeft ? fullWidth - edge : pad, y: (height - labelHeight) / 2,
          width: max(0, edge - pad), height: labelHeight)
        preview.place(
          x: 0, y: height + border, width: fullWidth,
          height: max(0, rect.height - height - border))
        picture.place(in: preview.frame.insetBy(dx: Theme.Spacing.large, dy: Theme.Spacing.large))
      }

      @objc private func showSource() { card?.showCode() }
      @objc private func showPreview() {
        guard let image = picture.image, let parent = unsafe window, parent.attachedSheet == nil
        else { return }
        let panel = MacChatImagePanel(
          image: image, natural: image.size, title: String(localized: "Diagram"), document: nil,
          owner: parent)
        sheet = panel
        parent.beginSheet(panel)
      }

      override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { closePreview() }
      }

      func closePreview() {
        if let sheet { sheet.sheetParent?.endSheet(sheet) }
        sheet = nil
      }
    }
  }
#else
  private final class DiagramButton: TouchPrimaryActionButton, NativeMeasuring {
    var natural: CGSize = .zero
    func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      let width = min(natural.width, limit.width ?? natural.width)
      return CGSize(width: width, height: min(640, natural.height * width / max(1, natural.width)))
    }
  }
#endif
