#if os(macOS)
  import AppKit
  import CoreText
  import OmnigentPlatform

  /// A standalone workspace or embedded Markdown image in a native transcript text cell.
  final class TranscriptTableImageView: NSView, TranscriptTableBlockSurface {
    struct Image: Equatable {
      let source: String
      let alt: String

      init?(_ block: MarkdownBlock) {
        guard case .image(let source, let alt) = block,
          PullRequestMarkdownAttachment(source) == nil
        else { return nil }
        self.source = source
        self.alt = alt
      }

      var block: MarkdownBlock { .image(source: source, alt: alt) }
    }

    private var key: TranscriptTableImageSizes.Key?
    var piece: Int { key?.piece ?? -1 }
    var markdownTable: MarkdownTable? { nil }
    var sizeChanged: (() -> Void)?
    override var isFlipped: Bool { true }

    private let preview = MacChatImageView(frame: .zero)
    private let placeholder = NSView()
    private let progress = NSProgressIndicator()
    private weak var style: TranscriptTableTextStyle?
    private var image: Image?
    private var width: CGFloat = 0
    private var generation = -1
    private var request: Task<Void, Never>?
    private var failure: TranscriptTableBlockView?
    private var reason: String?
    private var rightToLeft = false

    override init(frame: CGRect) {
      super.init(frame: frame)
      placeholder.wantsLayer = true
      placeholder.layer?.cornerRadius = Theme.Radius.small
      progress.style = .spinning
      progress.controlSize = .small
      progress.sizeToFit()
      placeholder.addSubview(progress)
      addSubview(placeholder)
      addSubview(preview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(
      _ image: Image, key: TranscriptTableImageSizes.Key, width: CGFloat,
      style: TranscriptTableTextStyle
    ) {
      let changed =
        self.key != key || self.image != image || self.style !== style
        || generation != style.markdownImages.generation
      self.width = width
      self.style = style
      if changed {
        reset()
        self.key = key
        self.image = image
        generation = style.markdownImages.generation
      }
      rightToLeft = style.environment.values?.layoutDirection == .rightToLeft
      preview.rightToLeft = rightToLeft
      preview.show(preview.photo, title: image.alt, enabled: style.controlsEnabled)
      placeholder.layer?.backgroundColor = (style.palette?.hover ?? .controlBackgroundColor).cgColor
      progress.setAccessibilityLabel("Loading image \(image.alt)")
      if let failure { failure.show(image.block, piece: piece, width: width, imageFailure: reason) }
      startIfVisible()
      needsLayout = true
    }

    private var fittedSize: CGSize {
      let photo = preview.photo.map {
        MacChatImageView.Geometry(natural: $0.image.size, canSave: $0.document != nil)
      }
      let known = key.flatMap { style?.markdownImages.geometry(for: $0) }
      return MacChatImageView.size(photo ?? known, width: width)
    }

    var idealHeight: CGFloat { failure?.idealHeight ?? fittedSize.height }

    override func layout() {
      super.layout()
      let fitted = fittedSize
      preview.frame = CGRect(
        x: rightToLeft ? bounds.width - fitted.width : 0, y: 0, width: fitted.width,
        height: fitted.height)
      let loadingWidth = min(160, bounds.width)
      placeholder.frame = CGRect(
        x: rightToLeft ? bounds.width - loadingWidth : 0, y: 0, width: loadingWidth,
        height: min(120, bounds.height))
      progress.setFrameOrigin(
        CGPoint(
          x: (loadingWidth - progress.frame.width) / 2,
          y: (placeholder.frame.height - progress.frame.height) / 2))
      failure?.frame = bounds
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if unsafe window == nil {
        preview.closePreview()
        request?.cancel()
        request = nil
        progress.stopAnimation(nil)
      } else {
        startIfVisible()
      }
    }

    private func startIfVisible() {
      guard unsafe window != nil, request == nil, preview.photo == nil, failure == nil,
        let image, let style, let key
      else { return }
      let links = style.environment.values?.workspaceImageLinks
      let scope = links?.scope
      let generation = self.generation
      progress.startAnimation(nil)
      request = Task { [weak self, weak style] in
        let result: Result<MacChatPhoto, any Error>
        do {
          let data = try await MarkdownImageSource.read(image.source, using: links)
          try Task.checkCancellation()
          let photo = try await MacChatPhoto.preview(from: data)
          result = .success(
            MacChatPhoto(
              data: data, image: photo,
              suggestedName: MarkdownImageSource(image.source)?.suggestedName))
        } catch {
          result = .failure(error)
        }
        guard !Task.isCancelled, let self, let style, self.key == key,
          style.markdownImages.generation == generation,
          style.environment.values?.workspaceImageLinks === links, links?.scope == scope
        else { return }
        request = nil
        progress.stopAnimation(nil)
        switch result {
        case .success(let photo):
          preview.show(photo, title: image.alt, enabled: style.controlsEnabled)
          style.markdownImages.store(
            .loaded(.init(natural: photo.image.size, canSave: photo.document != nil)), for: key)
        case .failure(let error):
          guard !(error is CancellationError) else { return }
          let reason = error.localizedDescription
          self.reason = reason
          let host = TranscriptTableBlockView.make(environment: style.environment)
          host.show(image.block, piece: piece, width: width, imageFailure: reason)
          failure = host
          addSubview(host)
          style.markdownImages.store(.failed(reason), for: key)
        }
        placeholder.isHidden = true
        needsLayout = true
        sizeChanged?()
      }
    }

    private func reset() {
      request?.cancel()
      request = nil
      progress.stopAnimation(nil)
      preview.show(nil, title: "", enabled: false)
      failure?.removeFromSuperview()
      failure = nil
      reason = nil
      placeholder.isHidden = false
    }
  }

  // MARK: - TranscriptTableImageSizes

  /// Image measurements belong to one transcript and reader. The reader keeps the file bytes.
  @MainActor
  final class TranscriptTableImageSizes {
    struct Key: Hashable {
      var row: String
      var version: Int
      var piece: Int
    }

    enum Outcome {
      case loaded(MacChatImageView.Geometry)
      case failed(String)
    }

    private final class Entry { var outcome: Outcome? }
    private var outcomes = BoundedCache<Key, Entry>(limit: 64)
    private var reader: WorkspaceFileLinks?
    private var viewer: WorkspaceFileLinks?
    private var scope: WorkspaceFileLinks.Scope?
    private var failureSizer: TranscriptTableBlockView?
    private(set) var generation = 0

    func refreshScope(_ values: NativeViewContext) -> Bool {
      let reader = values.workspaceImageLinks
      let scope = reader?.scope
      guard self.reader !== reader || viewer !== values.workspaceFileLinks || self.scope != scope
      else { return false }
      self.reader = reader
      self.scope = scope
      viewer = values.workspaceFileLinks
      outcomes = BoundedCache(limit: 64)
      failureSizer = nil
      generation += 1
      return true
    }

    func store(_ outcome: Outcome, for key: Key) {
      outcomes.value(for: key) { Entry() }.outcome = outcome
    }

    func geometry(for key: Key) -> MacChatImageView.Geometry? {
      guard case .loaded(let geometry) = outcomes.cached(key)?.outcome else { return nil }
      return geometry
    }

    func height(
      for block: MarkdownBlock, key: Key, width: CGFloat, environment: TranscriptTableEnvironment
    ) -> CGFloat? {
      guard TranscriptTableImageView.Image(block) != nil else { return nil }
      if case .failed(let reason) = outcomes.cached(key)?.outcome {
        let sizer = failureSizer ?? TranscriptTableBlockView.make(environment: environment)
        failureSizer = sizer
        sizer.show(block, piece: key.piece, width: width, imageFailure: reason)
        return sizer.idealHeight
      }
      return MacChatImageView.size(geometry(for: key), width: width).height
    }
  }

  // MARK: - TranscriptTableMentionChips

  /// Read-only workspace references in a sent prompt. Each capsule has its own hover help.
  final class TranscriptTableMentionChips: NSView, TranscriptTableAccessorySurface {
    private let style: TranscriptTableTextStyle
    private var chips: [MentionChip] = []
    private var shownWidth: CGFloat?
    private var styleSerial = -1
    private(set) var accessory: TranscriptTableAccessory?
    private(set) var idealSize = CGSize.zero
    var onToggle: (@MainActor () -> Void)?
    var sizeChanged: (() -> Void)?
    override var isFlipped: Bool { true }

    init(style: TranscriptTableTextStyle) {
      self.style = style
      super.init(frame: .zero)
      setAccessibilityElement(true)
      setAccessibilityRole(.staticText)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    static func measure(_ mentions: [UserPrompt.Mention], width: CGFloat) -> CGSize {
      var cursor = FlowLayout.Cursor(width: width, spacing: Theme.Spacing.extraSmall)
      for mention in mentions {
        _ = cursor.place(MentionChip.layout(mention, width: width).size)
      }
      return CGSize(width: cursor.size.width, height: ceil(cursor.size.height))
    }

    func show(_ accessory: TranscriptTableAccessory, rowID: String, width: CGFloat) {
      guard case .mentions(let mentions) = accessory, let values = style.environment.values else {
        return
      }
      guard self.accessory != accessory || shownWidth != width || styleSerial != style.serial else {
        return
      }
      if self.accessory != accessory || styleSerial != style.serial {
        var label = UserPrompt.attachedPathLabel(mentions)
        label.locale = values.locale
        setAccessibilityLabel(String(localized: label))
      }
      self.accessory = accessory
      styleSerial = style.serial
      shownWidth = width
      while chips.count > mentions.count { chips.removeLast().removeFromSuperview() }
      let background = NSColor.quaternaryLabelColor.resolved(in: values)
      let foreground = NativeColor.primaryText.resolved(in: values)
      var cursor = FlowLayout.Cursor(width: width, spacing: Theme.Spacing.extraSmall)
      for (index, mention) in mentions.enumerated() {
        if index == chips.count {
          let chip = MentionChip(frame: .zero)
          chips.append(chip)
          addSubview(chip)
        }
        let chip = chips[index]
        let layout = MentionChip.layout(mention, width: width)
        let frame = CGRect(origin: cursor.place(layout.size), size: layout.size)
        chip.show(mention, line: layout.line, foreground: foreground, background: background)
        if chip.frame != frame { chip.frame = frame }
      }
      idealSize = CGSize(width: cursor.size.width, height: ceil(cursor.size.height))
    }
  }

  private final class MentionChip: NSView {
    private static let attributes: [NSAttributedString.Key: Any] = [
      .font: TranscriptTableCaptionLabel.font,
      .init(kCTForegroundColorFromContextAttributeName as String): true,
    ]
    private static let ellipsis = CTLineCreateWithAttributedString(
      NSAttributedString(string: "…", attributes: attributes))
    private static var symbols: [String: TranscriptTableCaptionLabel] = [:]
    private static var lines = BoundedCache<String, CTLine>(limit: 256)
    private var mention: UserPrompt.Mention?
    private var background = NSColor.quaternaryLabelColor
    private var foreground = NSColor.labelColor
    private var line: CTLine?
    private var caption: TranscriptTableCaptionLabel?
    private var glyph: NSImage?
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
      super.init(frame: frame)
      clipsToBounds = true
      setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    static func layout(_ mention: UserPrompt.Mention, width: CGFloat) -> (
      size: CGSize, line: CTLine?
    ) {
      let symbol = symbol(for: mention)
      let insets = 2 * Theme.Spacing.small + Theme.Spacing.small + symbol.imageFrame.width
      let line = lines.value(for: mention.path) {
        CTLineCreateWithAttributedString(
          NSAttributedString(string: mention.path, attributes: attributes))
      }
      let available = max(0, width - insets)
      var used = CTLineGetTypographicBounds(line, nil, nil, nil)
      var visible: CTLine? = line
      if used > available {
        visible =
          available > 0 ? CTLineCreateTruncatedLine(line, available, .middle, ellipsis) : nil
        used = visible.map { CTLineGetTypographicBounds($0, nil, nil, nil) } ?? available
      }
      let size = CGSize(
        width: min(max(0, width), ceil(insets + used)),
        height: symbol.height + 2 * Theme.Spacing.tiny)
      return (size, visible)
    }

    private static func symbol(for mention: UserPrompt.Mention) -> TranscriptTableCaptionLabel {
      if let symbol = symbols[mention.symbol] { return symbol }
      let symbol = TranscriptTableCaptionLabel(symbol: mention.symbol)
      symbols[mention.symbol] = symbol
      return symbol
    }

    func show(_ next: UserPrompt.Mention, line: CTLine?, foreground: NSColor, background: NSColor) {
      self.background = background
      if mention != next || self.foreground != foreground {
        self.foreground = foreground
        mention = next
        toolTip = next.path
        let caption = Self.symbol(for: next)
        self.caption = caption
        glyph = caption.image?.withSymbolConfiguration(.init(paletteColors: [foreground]))
      }
      self.line = line
      needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
      let radius = bounds.height / 2
      background.setFill()
      NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
      guard let caption else { return }
      if let glyph {
        let rect = caption.imageFrame.offsetBy(dx: Theme.Spacing.small, dy: Theme.Spacing.tiny)
        glyph.draw(
          in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
          hints: nil)
      }
      let leading = 2 * Theme.Spacing.small + caption.imageFrame.width
      guard let line, let graphics = NSGraphicsContext.current?.cgContext else { return }
      graphics.saveGState()
      graphics.translateBy(
        x: leading, y: Theme.Spacing.tiny + caption.textTop + TranscriptTableCaptionLabel.baseline)
      graphics.scaleBy(x: 1, y: -1)
      graphics.textMatrix = .identity
      graphics.textPosition = .zero
      graphics.setFillColor(foreground.cgColor)
      CTLineDraw(line, graphics)
      graphics.restoreGState()
    }
  }

  // MARK: - TranscriptTableMathView

  /// Displays cached equations. MathBlockView handles typesetting and selectable fallback text.
  final class TranscriptTableMathView: NSImageView, TranscriptTableBlockSurface {
    struct Equation {
      let request: RichBlockRequest
      let rendered: RenderedRichBlock

      static func cached(
        _ block: MarkdownBlock, style: TranscriptTableTextStyle, keeping previous: Self? = nil
      ) -> Self? {
        // Custom text sizes use the full Markdown block layout.
        guard case .math(let tex) = block, style.environment.values?.dynamicTypeSize == .large
        else {
          return nil
        }
        let request = RichBlockRequest(
          kind: .math(display: true, size: style.ramp.body), source: tex)
        if previous?.request == request { return previous }
        return RichBlockRenderer.shared.cached(request).map { Self(request: request, rendered: $0) }
      }

      func height(width: CGFloat, scroller: NSScroller.Style) -> CGFloat {
        let showsBar = scroller == .legacy && rendered.size.width.rounded(.up) > width + 0.5
        let bar = showsBar ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        return (rendered.size.height + 2 * Theme.Spacing.small).rounded(.up) + bar
      }
    }

    private var overflow: Overflow?
    private var snapshot: NSImage?
    private(set) var equation: Equation?
    private(set) var piece = -1
    private var offeredWidth: CGFloat = 0
    var markdownTable: MarkdownTable? { nil }
    var idealHeight: CGFloat {
      equation?.height(
        width: offeredWidth, scroller: overflow?.scrollerStyle ?? NSScroller.preferredScrollerStyle)
        ?? 0
    }
    var sizeChanged: (() -> Void)?

    override init(frame: CGRect) {
      super.init(frame: frame)
      imageScaling = .scaleNone
      imageAlignment = .alignCenter
      setAccessibilityElement(true)
      setAccessibilityRole(.image)
      setAccessibilityLabel("Math")
      let menu = NSMenu()
      let copy = menu.addItem(withTitle: "Copy TeX", action: #selector(copyTeX), keyEquivalent: "")
      copy.target = self
      self.menu = menu
      setAccessibilityCustomActions([
        NSAccessibilityCustomAction(name: "Copy TeX") { [weak self] in self?.copyTeX() ?? false }
      ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ next: Equation, piece: Int, width: CGFloat, tint: NSColor?) {
      self.piece = piece
      offeredWidth = width
      if equation?.request != next.request {
        equation = next
        let rendered = next.rendered
        let image = NSImage(cgImage: rendered.image, size: rendered.size)
        image.isTemplate = true
        snapshot = image
        let tex = next.request.source
        toolTip = tex
        setAccessibilityValue(tex)
        overflow?.contentView.scroll(to: .zero)
      }
      contentTintColor = tint
      if next.rendered.size.width.rounded(.up) > width + 0.5 {
        let scroll = overflow ?? Overflow(frame: .zero)
        if overflow == nil {
          scroll.changed = { [weak self] in self?.sizeChanged?() }
          scroll.menu = menu
          scroll.contentView.menu = menu
          scroll.face.menu = menu
          overflow = scroll
          addSubview(scroll)
        }
        image = nil
        scroll.face.image = snapshot
        scroll.face.contentTintColor = tint
        scroll.face.toolTip = toolTip
        let size = CGSize(
          width: next.rendered.size.width.rounded(.up),
          height: (next.rendered.size.height + 2 * Theme.Spacing.small).rounded(.up))
        if scroll.face.frame.size != size { scroll.face.setFrameSize(size) }
        scroll.frame = bounds
      } else {
        overflow?.removeFromSuperview()
        overflow = nil
        if image !== snapshot { image = snapshot }
      }
    }

    override func layout() {
      super.layout()
      if let overflow, overflow.frame != bounds { overflow.frame = bounds }
    }

    private final class Overflow: InnerScrollView {
      let face = NSImageView()
      var changed: (() -> Void)?
      override var scrollerStyle: NSScroller.Style {
        didSet { if oldValue != scrollerStyle { changed?() } }
      }

      override init(frame: CGRect) {
        super.init(frame: frame)
        drawsBackground = false
        contentView.drawsBackground = false
        hasHorizontalScroller = true
        autohidesScrollers = true
        verticalScrollElasticity = .none
        face.imageScaling = .scaleNone
        face.imageAlignment = .alignCenter
        face.setAccessibilityElement(false)
        setAccessibilityElement(false)
        documentView = face
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    }

    @objc @discardableResult private func copyTeX() -> Bool {
      guard let equation else { return false }
      return Pasteboard.write(equation.request.source)
    }
  }
#endif
