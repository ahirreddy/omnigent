import CoreGraphics
import Foundation
import OmnigentPlatform
import WebKit

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// What ``RichBlockRenderer`` draws.
nonisolated enum RichBlockKind: Hashable, Sendable {
  /// TeX typeset by KaTeX in black on clear, so the view can tint it; `size` is the font size.
  case math(display: Bool, size: Double)
  /// A Mermaid diagram in the light or dark Mermaid theme, as the web picks it.
  case mermaid(dark: Bool)
}

/// One block to draw.
nonisolated struct RichBlockRequest: Hashable, Sendable {
  var kind: RichBlockKind
  var source: String
}

/// A drawn block: its snapshot and size in points, and its baseline from the top (inline math).
nonisolated struct RenderedRichBlock: Sendable {
  let image: CGImage
  let scale: CGFloat
  let size: CGSize
  let baseline: CGFloat
}

/// Why a block could not be drawn.
nonisolated enum RichBlockError: LocalizedError, Equatable {
  /// The bundled page or a library is missing from the app.
  case unavailable(String)
  /// KaTeX or Mermaid rejected the source; the library's message.
  case invalidSource(String)
  /// The page answered with something other than a size.
  case malformedResult
  /// The page did not load.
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

/// Typesets math (KaTeX) and draws Mermaid diagrams in one offscreen WebKit view, and hands
/// back snapshots the transcript shows as native images. KaTeX and Mermaid are package
/// resources (never a CDN), the view has a non-persistent data store and never navigates, and
/// requests run one at a time, deduplicated and cached, so scrolling redraws nothing.
@MainActor
final class RichBlockRenderer: NSObject {
  static let shared = RichBlockRenderer()

  /// Layout width of the page; wider diagrams are drawn at this width.
  private static let pageWidth: CGFloat = 4096
  /// Tallest block drawn.
  private static let maxHeight: CGFloat = 8192

  /// Holds the page and libraries.
  private let resources: Bundle
  private var page: Task<WKWebView, any Error>?
  private var pageLoad: CheckedContinuation<Void, any Error>?
  private var mermaidLoad: Task<Void, any Error>?
  private var queue: Task<Void, Never>?
  private var inFlight: [RichBlockRequest: Task<RenderedRichBlock, any Error>] = [:]
  private var cache = BoundedCache<RichBlockRequest, RenderedRichBlock>(limit: 160)

  /// A renderer drawing with the page and libraries in `resources`.
  init(resources: Bundle = .module) {
    self.resources = resources
    super.init()
  }

  /// The drawn block, when it is already cached.
  func cached(_ request: RichBlockRequest) -> RenderedRichBlock? {
    cache.cached(request)
  }

  /// Draws `request`, waiting behind earlier requests.
  func render(_ request: RichBlockRequest) async throws -> RenderedRichBlock {
    if let hit = cache.cached(request) { return hit }
    if let running = inFlight[request] { return try await running.value }
    let previous = queue
    let task = Task { @MainActor in
      // The previous request's outcome belongs to its own caller; this one only waits its turn.
      _ = await previous?.value
      return try await self.draw(request)
    }
    queue = Task { _ = await task.result }
    inFlight[request] = task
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
        arguments: ["source": request.source, "display": display, "size": size],
        contentWorld: .page)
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
    let snapshot = try await view.takeSnapshot(configuration: configuration)
    let (image, scale) = try Self.cgImage(snapshot, points: size)
    let baseline = fields["baseline"] as? Double ?? size.height
    return RenderedRichBlock(image: image, scale: scale, size: size, baseline: baseline)
  }

  private func loadedPage() async throws -> WKWebView {
    if let page { return try await page.value }
    let task = Task { @MainActor in try await self.makePage() }
    page = task
    do {
      return try await task.value
    } catch {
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
    Self.makeTransparent(view)
    view.navigationDelegate = self
    try await withCheckedThrowingContinuation { continuation in
      pageLoad = continuation
      view.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }
    return view
  }

  /// Evaluates the bundled Mermaid once per page; most transcripts never need it.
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
    do {
      try await task.value
    } catch {
      mermaidLoad = nil
      throw error
    }
  }

  /// The script in the bundled Mermaid archive.
  nonisolated static func unpackMermaid(_ packed: Data) throws -> String {
    // Foundation's LZMA decoder exists only on NSData.
    // swiftlint:disable:next legacy_objc_type
    let script = try (packed as NSData).decompressed(using: .lzma) as Data
    guard let source = String(bytes: script, encoding: .utf8) else {
      throw RichBlockError.unavailable("diagram")
    }
    return source
  }

  /// Drops the page so the next request loads a fresh one.
  private func reset() {
    page = nil
    mermaidLoad = nil
  }

  private static func makeTransparent(_ view: WKWebView) {
    #if os(macOS)
      // WKWebView has no public transparency switch on macOS; without it snapshots are opaque.
      // Key-value coding reaches its `_setDrawsBackground:`; check first so a removal can't raise.
      if view.responds(to: NSSelectorFromString("_setDrawsBackground:")) {
        view.setValue(false, forKey: "drawsBackground")
      }
    #else
      view.isOpaque = false
      view.backgroundColor = .clear
      view.scrollView.backgroundColor = .clear
    #endif
  }

  #if os(macOS)
    static func cgImage(_ snapshot: NSImage, points: CGSize) throws -> (CGImage, CGFloat) {
      // A nil proposed rect is the whole image; no pointer is dereferenced.
      guard let image = unsafe snapshot.cgImage(forProposedRect: nil, context: nil, hints: nil)
      else {
        throw RichBlockError.malformedResult
      }
      return (image, CGFloat(image.width) / max(points.width, 1))
    }
  #else
    static func cgImage(_ snapshot: UIImage, points: CGSize) throws -> (CGImage, CGFloat) {
      guard let image = snapshot.cgImage else { throw RichBlockError.malformedResult }
      return (image, CGFloat(image.width) / max(points.width, 1))
    }
  #endif
}

extension RichBlockRenderer: WKNavigationDelegate {
  func webView(
    _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
  ) {
    // Only the bundled page itself loads; links in diagrams never navigate.
    decisionHandler(
      navigationAction.request.url?.isFileURL == true && pageLoad != nil ? .allow : .cancel)
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) {
    pageLoad?.resume()
    pageLoad = nil
  }

  func webView(
    _ webView: WKWebView, didFail navigation: WKNavigation?, withError error: any Error
  ) {
    failLoad(error)
  }

  func webView(
    _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation?,
    withError error: any Error
  ) {
    failLoad(error)
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    failLoad(RichBlockError.loadFailed("the web content process ended"))
    reset()
  }

  private func failLoad(_ error: any Error) {
    pageLoad?.resume(throwing: RichBlockError.loadFailed(error.localizedDescription))
    pageLoad = nil
  }
}

struct MathBlockView {
  let tex: String

  func makeView(in context: NativeViewContext) -> NativeView {
    let request = RichBlockRequest(
      kind: .math(display: true, size: context.typeRamp.body), source: tex)
    let result = RichBlockContent(frame: .zero)
    result.show(request, in: context) { typeset, failure in
      let equation = EquationView(tex: tex, image: typeset, failure: failure, context: context)
      return NativeScrollPane(content: equation, axis: .horizontal, centersShortContent: true)
    }
    return result
  }
}

/// Displays source while streaming and cancels a pending render when the row is recycled.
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
          guard !Task.isCancelled else { return }
          self?.content = build(nil, error.localizedDescription)
        }
      }
    }
  }
}

private final class EquationView: NativeLayoutView {
  private let tex: String
  private let equation: NativeView
  private let size: CGSize

  init(tex: String, image: RenderedRichBlock?, failure: String?, context: NativeViewContext) {
    self.tex = tex
    if let image {
      size = image.size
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
      equation = view
    } else {
      let text = contentLabel(
        MathText.unicode(tex), font: .systemFont(ofSize: context.typeRamp.body * 1.1),
        lines: 1, selectable: true)
      size = text.contentSizeThatFits()
      equation = text
    }
    super.init(frame: .zero)
    addSubview(equation)
    #if os(macOS)
      toolTip = failure.map { tex + "\n\n" + $0 } ?? tex
      setAccessibilityElement(true)
      setAccessibilityRole(.staticText)
      setAccessibilityLabel("Math")
      setAccessibilityValue(tex)
      let actions = NSMenu()
      let copy = actions.addItem(
        withTitle: "Copy TeX", action: #selector(copyTeX), keyEquivalent: "")
      copy.target = self
      menu = actions
      equation.menu = actions
    #else
      isAccessibilityElement = true
      accessibilityLabel = "Math"
      accessibilityValue = tex
      accessibilityHint = failure
      accessibilityCustomActions = [
        UIAccessibilityCustomAction(name: "Copy TeX") { _ in
          Pasteboard.copy(tex)
          return true
        }
      ]
      addInteraction(UIContextMenuInteraction(delegate: self))
    #endif
  }

  @objc func copyTeX() { Pasteboard.copy(tex) }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: size.width, height: size.height + 2 * Theme.Spacing.small)
  }

  override func arrange(in rect: CGRect) {
    equation.place(in: rect.insetBy(dx: 0, dy: Theme.Spacing.small))
  }
}

#if os(iOS)
  extension EquationView: UIContextMenuInteractionDelegate {
    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
      UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
        UIMenu(children: [
          UIAction(title: "Copy TeX", image: UIImage(systemName: "doc.on.doc")) { _ in
            self?.copyTeX()
          }
        ])
      }
    }
  }
#endif

/// A ```` ```mermaid ```` block drawn as its diagram (``RichBlockRenderer``), with copy, show
/// code and full-size actions, as the web shows it. While the block streams or draws it is code;
/// when Mermaid rejects it, the code follows a note that says why.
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
    let request = RichBlockRequest(kind: .mermaid(dark: context.isDark), source: source)
    let result = RichBlockContent(frame: .zero)
    result.show(
      request, in: context,
      onRender: {
        if let presentation, !presentation.showsCode { presentation.rendered() }
      },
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
    let source = block.source
    let toggle: @MainActor () -> Void = { [weak self] in
      block.presentation?.setShowsCode(!code)
      self?.show(block, in: context, diagram: diagram, failure: failure, code: !code)
    }
    if let diagram, !code {
      #if os(macOS)
        content = MacMermaidCard(diagram: diagram, source: source, showCode: toggle).makeView(
          in: context)
      #else
        content = mobileCard(diagram, source: source, context: context, toggle: toggle)
      #endif
    } else {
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
      stack.append(CodeBlockView(code: source, language: "mermaid").makeView(in: context))
      if diagram != nil {
        let row = NativeStack(.horizontal)
        row.appendSpace()
        row.append(
          ContentAction(
            "Show Diagram", symbol: "point.3.connected.trianglepath.dotted",
            in: context, action: toggle))
        stack.append(row)
      }
      content = stack
    }
  }

  #if os(iOS)
    private func mobileCard(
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
          "Show Code", symbol: "chevron.left.forwardslash.chevron.right",
          iconOnly: true, in: context, action: toggle))
      let image = UIImage(cgImage: diagram.image, scale: diagram.scale, orientation: .up)
      let enlarge: @MainActor () -> Void = { [weak self] in
        let viewer = MobileChatImageViewer(
          image: image, natural: diagram.size, title: "Diagram", document: nil)
        self?.containingController?.present(
          UINavigationController(rootViewController: viewer), animated: true)
      }
      header.append(
        ContentAction(
          "View Full Size", symbol: "arrow.up.left.and.arrow.down.right",
          iconOnly: true, in: context, action: enlarge))
      let copy = MobileToolCopyButton(frame: .zero)
      copy.show(label: "Copy code", sourceChanged: true) { source }
      header.append(copy, fixed: 40)
      stack.append(header)
      let picture = DiagramButton(frame: .zero)
      picture.natural = diagram.size
      picture.accessibilityLabel = "Mermaid diagram"
      picture.accessibilityValue = source
      picture.accessibilityHint = "Opens the diagram larger"
      picture.setImage(image.withRenderingMode(.alwaysOriginal), for: .normal)
      picture.imageView?.contentMode = .scaleAspectFit
      picture.addAction(UIAction { _ in enlarge() }, for: .primaryActionTriggered)
      stack.append(picture)
      return stack
    }
  #endif
}

#if os(iOS)
  private final class DiagramButton: TouchPrimaryActionButton, NativeMeasuring {
    var natural: CGSize = .zero
    func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      let width = min(natural.width, limit.width ?? natural.width)
      return CGSize(width: width, height: min(640, natural.height * width / max(1, natural.width)))
    }
  }
#endif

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
        CodeHighlighting.fenceName(language) == "mermaid",
        style.isEnabled, let values = style.environment.values, !values.markdownBlockIsOpen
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

    func refresh(_ view: Card, context: Context) {
      view.show(self, in: context.environment)
    }

    func measure(_ proposal: ControlSizeLimit, control nsView: Card, context: Context) -> CGSize? {
      let width = proposal.width ?? diagram.size.width + 2 * Theme.Spacing.large
      return Card.size(
        for: diagram.size, width: width, scale: context.environment.displayScale,
        proposedHeight: proposal.height)
    }

    static func releaseControl(_ view: Card, coordinator: Void) { view.closePreview() }

    final class Card: NSView, TranscriptTableBlockSurface {
      var piece = -1
      var offeredWidth: CGFloat = 0
      var markdownTable: MarkdownTable? { nil }
      var sizeChanged: (() -> Void)?
      var idealHeight: CGFloat {
        guard let card else { return 0 }
        return Self.size(for: card.diagram.size, width: offeredWidth, scale: scale).height.rounded(
          .up)
      }

      private let header = NSView()
      private let divider = NSBox()
      private let label = NSTextField(labelWithString: String(localized: "Diagram"))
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
      override var isFlipped: Bool { true }

      override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = Theme.Radius.large
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        header.wantsLayer = true
        divider.boxType = .separator
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        copy.font = label.font
        configure(
          code, label: String(localized: "Show Code"),
          icon: "chevron.left.forwardslash.chevron.right", action: #selector(showSource))
        code.toolTip = String(localized: "Show the diagram’s source")
        configure(
          enlarge, label: String(localized: "View Full Size"),
          icon: "arrow.up.left.and.arrow.down.right", action: #selector(showPreview))
        enlarge.toolTip = String(localized: "View full size")
        configure(
          preview, label: String(localized: "Mermaid diagram"), icon: nil,
          action: #selector(showPreview))
        preview.setAccessibilityHelp(String(localized: "Opens the diagram larger"))
        preview.toolTip = String(localized: "Click to enlarge")
        picture.imageScaling = .scaleProportionallyDown
        picture.setAccessibilityElement(false)
        for view in [header, divider, label, code, enlarge, copy, picture, preview] {
          addSubview(view)
        }
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

      private func configure(
        _ button: MacPressButton, label: String, icon: String?, action: Selector
      ) {
        button.cell = MacPressButton.AccessibleCell()
        button.isBordered = false
        button.title = ""
        button.imagePosition = .imageOnly
        button.contentTintColor = .secondaryLabelColor
        if let icon {
          button.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
        }
        button.setAccessibilityLabel(label)
        button.target = self
        button.action = action
      }

      func show(_ value: MacMermaidCard, in environment: NativeViewContext) {
        if card?.diagram.image !== value.diagram.image {
          closePreview()
          picture.image = NSImage(cgImage: value.diagram.image, size: value.diagram.size)
        }
        card = value
        scale = max(1, environment.displayScale)
        rightToLeft = environment.layoutDirection == .rightToLeft
        label.alignment = rightToLeft ? .right : .left
        let enabled = environment.isEnabled
        code.isEnabled = enabled
        enlarge.isEnabled = enabled
        preview.isEnabled = enabled
        preview.setAccessibilityValue(value.source)
        let source = value.source
        copy.show(label: String(localized: "Copy code"), enabled: enabled) { source }
        layer?.backgroundColor =
          ThemeColor.codeSurface.resolve(in: environment).cgColor
        layer?.borderColor =
          ThemeColor.border.resolve(in: environment).cgColor
        header.layer?.backgroundColor =
          ThemeColor.hover.resolve(in: environment).cgColor
        needsLayout = true
      }

      static func size(
        for natural: CGSize, width: CGFloat, scale: CGFloat, proposedHeight: CGFloat? = nil
      ) -> CGSize {
        let verticalChrome = headerHeight + 1 / max(1, scale) + 2 * Theme.Spacing.large
        let cap = min(640, natural.height)
        let ideal = ChatImageZoom.fitted(
          natural, in: CGSize(width: max(0, width - 2 * Theme.Spacing.large), height: cap))
        // A flexible diagram fills the offered height up to its cap; a history row asks for the fit.
        let imageHeight =
          proposedHeight.map { min(cap, max(0, $0 - verticalChrome)) } ?? ideal.height
        return CGSize(width: width, height: verticalChrome + imageHeight)
      }

      override func layout() {
        super.layout()
        let fullWidth = bounds.width
        let height = Self.headerHeight
        let border = 1 / scale
        header.frame = CGRect(x: 0, y: 0, width: fullWidth, height: height)
        divider.frame = CGRect(x: 0, y: height, width: fullWidth, height: border)
        let pad = Theme.Spacing.medium
        let gap = Theme.Spacing.small
        let target = Theme.Control.target
        let caption =
          copy.attributedTitle.size().width + (copy.image?.size.width ?? 0)
          + Theme.Spacing.extraSmall
        let copyWidth =
          fullWidth >= 2 * pad + label.intrinsicContentSize.width + 3 * gap + 2 * target + caption
          ? max(target, caption) : target
        copy.imagePosition = copyWidth > target ? .imageLeading : .imageOnly
        var edge = fullWidth - pad
        for (button, width) in [(copy as NSButton, copyWidth), (enlarge, target), (code, target)] {
          button.frame = CGRect(
            x: rightToLeft ? fullWidth - edge : edge - width, y: Theme.Spacing.extraSmall,
            width: width, height: target)
          edge -= width + gap
        }
        let labelHeight = label.intrinsicContentSize.height
        label.frame = CGRect(
          x: rightToLeft ? fullWidth - edge : pad, y: (height - labelHeight) / 2,
          width: max(0, edge - pad), height: labelHeight)
        preview.frame = CGRect(
          x: 0, y: height + border, width: fullWidth,
          height: max(0, bounds.height - height - border))
        picture.frame = preview.frame.insetBy(dx: Theme.Spacing.large, dy: Theme.Spacing.large)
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
#endif
