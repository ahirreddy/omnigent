import OmnigentPlatform

#if os(iOS)
  import UIKit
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
  import AppKit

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
