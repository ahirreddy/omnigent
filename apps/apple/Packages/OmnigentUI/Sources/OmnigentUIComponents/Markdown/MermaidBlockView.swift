import SwiftUI

/// A ```` ```mermaid ```` block drawn as its diagram (``RichBlockRenderer``), with copy, show
/// code and full-size actions, as the web shows it. While the block streams or draws it is code;
/// when Mermaid rejects it, the code follows a note that says why.
struct MermaidBlockView: View {
  struct Presentation {
    let key: String
    let showsCode: Bool
    let setShowsCode: (Bool) -> Void
    let rendered: () -> Void
  }

  let source: String
  var presentation: Presentation?
  @Environment(\.colorScheme) private var scheme
  @Environment(\.markdownBlockIsOpen) private var isOpen
  @State private var drawn: [RichBlockRequest: RenderedRichBlock] = [:]
  @State private var failure: String?
  @State private var showsCode = false
  #if !os(macOS)
    @State private var showsLightbox = false
  #endif

  var body: some View {
    let request = RichBlockRequest(kind: .mermaid(dark: scheme == .dark), source: source)
    content(isOpen ? nil : drawn[request] ?? RichBlockRenderer.shared.cached(request))
      .task(id: isOpen ? nil : request) {
        guard !isOpen, drawn[request] == nil else { return }
        do {
          let diagram = try await RichBlockRenderer.shared.render(request)
          guard !Task.isCancelled else { return }
          drawn = [request: diagram]
          failure = nil
          if let presentation, !presentation.showsCode { presentation.rendered() }
        } catch {
          guard !Task.isCancelled else { return }
          failure = error.localizedDescription
        }
      }
  }

  @ViewBuilder
  private func content(_ diagram: RenderedRichBlock?) -> some View {
    if let diagram, !(presentation?.showsCode ?? showsCode) {
      #if os(macOS)
        MacMermaidCard(diagram: diagram, source: source) { setShowsCode(true) }
      #else
        diagramCard(diagram)
      #endif
    } else if diagram != nil {
      VStack(alignment: .trailing, spacing: Theme.Spacing.extraSmall) {
        CodeBlockView(code: source, language: "mermaid")
        showDiagramButton
      }
    } else if let failure, !isOpen {
      VStack(alignment: .leading, spacing: Theme.Spacing.small) {
        Label {
          VStack(alignment: .leading, spacing: Theme.Spacing.tiny) {
            Text("Mermaid couldn\u{2019}t render this diagram")
            Text(verbatim: failure.split(separator: "\n").first.map(String.init) ?? failure)
              .foregroundStyle(.secondary)
          }
        } icon: {
          Image(systemName: "exclamationmark.triangle").foregroundStyle(ThemeColor.failure)
        }
        .font(.callout)
        .textSelection(.enabled)
        CodeBlockView(code: source, language: "mermaid")
      }
    } else {
      CodeBlockView(code: source, language: "mermaid")
    }
  }

  #if !os(macOS)
    private func diagramCard(_ diagram: RenderedRichBlock) -> some View {
      let image = Image(decorative: diagram.image, scale: diagram.scale)
      return VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: Theme.Spacing.small) {
          Text("Diagram")
            .font(Theme.Typography.section)
            .foregroundStyle(.secondary)
          Spacer(minLength: Theme.Spacing.small)
          Button("Show Code", systemImage: "chevron.left.forwardslash.chevron.right") {
            setShowsCode(true)
          }
          .labelStyle(.iconOnly)
          .help("Show the diagram\u{2019}s source")
          Button("View Full Size", systemImage: "arrow.up.left.and.arrow.down.right") {
            showsLightbox = true
          }
          .labelStyle(.iconOnly)
          .help("View full size")
          CopyButton(text: source, label: "Copy code", showsLabel: true)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .padding(.horizontal, Theme.Spacing.medium)
        .padding(.vertical, Theme.Spacing.extraSmall)
        .background(ThemeColor.hover)
        Divider()
        Button {
          showsLightbox = true
        } label: {
          image.resizable().scaledToFit()
            .frame(maxWidth: diagram.size.width, maxHeight: min(diagram.size.height, 640))
            .frame(maxWidth: .infinity)
            .padding(Theme.Spacing.large)
        }
        .buttonStyle(.plain)
        .help("Click to enlarge")
        .accessibilityLabel("Mermaid diagram")
        .accessibilityValue(source)
        .accessibilityHint("Opens the diagram larger")
      }
      .background(ThemeColor.codeSurface)
      .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.large))
      .overlay {
        RoundedRectangle(cornerRadius: Theme.Radius.large).strokeBorder(ThemeColor.border)
      }
      .sheet(isPresented: $showsLightbox) {
        ImageLightbox(image: image, size: diagram.size, title: "Diagram")
      }
    }

  #endif

  private func setShowsCode(_ shown: Bool) {
    if let presentation { presentation.setShowsCode(shown) } else { showsCode = shown }
  }

  private var showDiagramButton: some View {
    Button("Show Diagram", systemImage: "point.3.connected.trianglepath.dotted") {
      setShowsCode(false)
    }
    .buttonStyle(.borderless)
    .font(.callout)
    .foregroundStyle(.secondary)
  }
}

#if os(macOS)
  import AppKit

  struct MacMermaidCard: NSViewRepresentable {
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

    func makeNSView(context: Context) -> Card { Card(frame: .zero) }

    func updateNSView(_ view: Card, context: Context) {
      view.show(self, in: context.environment)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Card, context: Context) -> CGSize? {
      let width = proposal.width ?? diagram.size.width + 2 * Theme.Spacing.large
      return Card.size(
        for: diagram.size, width: width, scale: context.environment.displayScale,
        proposedHeight: proposal.height)
    }

    static func dismantleNSView(_ view: Card, coordinator: Void) { view.closePreview() }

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

      func show(_ value: MacMermaidCard, in environment: EnvironmentValues) {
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
          ThemeColor.codeSurface.resolve(in: environment).resolve(in: environment).cgColor
        layer?.borderColor =
          ThemeColor.border.resolve(in: environment).resolve(in: environment).cgColor
        header.layer?.backgroundColor =
          ThemeColor.hover.resolve(in: environment).resolve(in: environment).cgColor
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
