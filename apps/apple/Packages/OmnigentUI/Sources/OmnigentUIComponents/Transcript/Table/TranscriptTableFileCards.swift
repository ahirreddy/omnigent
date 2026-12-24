#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform

  protocol TranscriptAttachmentCard: NSView {
    var file: Attachment? { get }
    func show(_ file: Attachment, style: TranscriptTableTextStyle, fill: NSColor)
    func size(width: CGFloat) -> CGSize
    func retire()
  }

  /// A wrapping strip of message attachments. Only visible image cards load preview bytes.
  final class TranscriptTableFileCards: NSView, TranscriptTableAccessorySurface {
    private let style: TranscriptTableTextStyle
    private var cards: [any TranscriptAttachmentCard] = []
    private var rowID: String?
    private var shownWidth: CGFloat = -1
    private var styleSerial = -1
    private(set) var accessory: TranscriptTableAccessory?
    private(set) var idealSize = CGSize.zero
    var onToggle: (@MainActor () -> Void)?
    var sizeChanged: (() -> Void)?
    override var isFlipped: Bool { true }

    init(style: TranscriptTableTextStyle) {
      self.style = style
      super.init(frame: .zero)
      setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    static func measure(_ files: [Attachment], width: CGFloat, previews: AttachmentPreviews? = nil)
      -> CGSize
    {
      var cursor = FlowLayout.Cursor(width: width, spacing: Theme.Spacing.small)
      for file in files {
        if let previews, let reference = file.previewableImage {
          _ = cursor.place(
            TranscriptAttachmentImage.size(previews.geometry.cached(reference), width: width))
        } else {
          _ = cursor.place(TranscriptAttachmentButton.size(file, width: width))
        }
      }
      return cursor.size
    }

    func show(_ accessory: TranscriptTableAccessory, rowID: String, width: CGFloat) {
      guard case .attachments(let files) = accessory, let values = style.environment.values else {
        return
      }
      guard
        self.rowID != rowID || self.accessory != accessory || shownWidth != width
          || styleSerial != style.serial
      else { return }
      let fill = ThemeColor.surface.resolve(in: values)
      if self.rowID != rowID || self.accessory != accessory || styleSerial != style.serial {
        var available = Dictionary(grouping: cards.reversed()) { $0.file?.id }
        cards = files.map { file in
          let showsImage = values.attachmentPreviews != nil && file.previewableImage != nil
          let view: any TranscriptAttachmentCard
          let kept = self.rowID == rowID ? available[file.id]?.popLast() : nil
          if let kept, (kept is TranscriptAttachmentImage) == showsImage {
            view = kept
          } else {
            kept?.retire()
            if showsImage {
              let image = TranscriptAttachmentImage()
              image.sizeChanged = { [weak self] in self?.placeCards(notify: true) }
              view = image
            } else {
              view = TranscriptAttachmentButton(frame: .zero)
            }
            addSubview(view)
          }
          view.show(file, style: style, fill: fill)
          return view
        }
        for retired in available.values.joined() { retired.retire() }
        setAccessibilityChildren(cards)
      }
      self.rowID = rowID
      self.accessory = accessory
      shownWidth = width
      styleSerial = style.serial
      placeCards(notify: false)
    }

    private func placeCards(notify: Bool) {
      var cursor = FlowLayout.Cursor(width: shownWidth, spacing: Theme.Spacing.small)
      for card in cards {
        let size = card.size(width: shownWidth)
        let frame = CGRect(origin: cursor.place(size), size: size)
        if card.frame != frame { card.frame = frame }
      }
      if idealSize != cursor.size {
        idealSize = cursor.size
        if notify { sizeChanged?() }
      }
    }
  }

  final class TranscriptAttachmentButton: MacPressButton, TranscriptAttachmentCard {
    private(set) var file: Attachment?
    private weak var style: TranscriptTableTextStyle?
    private static let nameFont = NSFont.preferredFont(forTextStyle: .callout)
    private static let detailFont = NSFont.preferredFont(forTextStyle: .caption2)
    private static var symbols: [AttachmentKind: NSImage] = [:]
    private static var sizes = BoundedCache<Attachment, CGSize>(limit: 256)
    private static let paragraph: NSParagraphStyle = {
      let paragraph = NSMutableParagraphStyle()
      paragraph.lineBreakMode = .byTruncatingTail
      return paragraph.copy() as? NSParagraphStyle ?? .default
    }()

    private var glyph: NSImage?
    private var detail = ""
    private var ink = NSColor.labelColor
    private var secondary = NSColor.secondaryLabelColor
    private var border = NSColor.separatorColor
    private var fill = NSColor.controlBackgroundColor
    private var stroke: CGFloat = 0.5
    override var isFlipped: Bool { true }

    override init(frame: CGRect) {
      super.init(frame: frame)
      isBordered = false
      focusRingType = .exterior
      target = self
      action = #selector(activate)
      setAccessibilityElement(true)
      setAccessibilityRole(.button)
      cell?.setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    static func size(_ file: Attachment, width: CGFloat) -> CGSize {
      let natural = sizes.value(for: file) {
        let name = NSAttributedString(string: file.title, attributes: [.font: nameFont]).size()
        let detail = NSAttributedString(string: file.cardSubtitle, attributes: [.font: detailFont])
          .size()
        return CGSize(
          width: ceil(max(name.width, detail.width)) + 2 * Theme.Spacing.medium
            + Theme.Spacing.small + (symbol(for: file)?.size.width ?? 0),
          height: ceil(name.height) + ceil(detail.height) + 2 * Theme.Spacing.small)
      }
      return CGSize(width: min(max(0, width), natural.width), height: natural.height)
    }

    private static func symbol(for file: Attachment) -> NSImage? {
      if let image = symbols[file.kind] { return image }
      let image = NSImage(systemSymbolName: file.cardSymbol, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: NSFont.systemFontSize, weight: .regular))
      symbols[file.kind] = image
      return image
    }

    func show(_ next: Attachment, style: TranscriptTableTextStyle, fill: NSColor) {
      self.style = style
      let changed = file != next
      if changed {
        cancelPress()
        file = next
        title = next.title
        detail = next.cardSubtitle
        toolTip = next.reference ?? next.title
        setAccessibilityIdentifier("attachment-\(next.id)")
        setAccessibilityLabel(next.cardLabel)
      }
      let enabled = style.canOpenAttachments && next.copyableReference != nil
      if isEnabled != enabled || changed {
        isEnabled = enabled
        setAccessibilityHelp(enabled ? "Opens a preview" : nil)
      }
      let ink = style.palette?.text ?? .labelColor
      let secondary = style.palette?.secondary ?? .secondaryLabelColor
      let border = style.palette?.border ?? .separatorColor
      let stroke: CGFloat = style.increasedContrast ? 1.5 : 0.5
      guard
        changed || self.ink != ink || self.secondary != secondary || self.border != border
          || self.fill != fill || self.stroke != stroke
      else { return }
      self.ink = ink
      self.secondary = secondary
      self.border = border
      self.fill = fill
      self.stroke = stroke
      glyph = Self.symbol(for: next)?.withSymbolConfiguration(.init(paletteColors: [secondary]))
      needsDisplay = true
    }

    func size(width: CGFloat) -> CGSize {
      file.map { Self.size($0, width: width) } ?? .zero
    }

    func retire() {
      isEnabled = false
      style = nil
      removeFromSuperview()
    }

    @objc private func activate() {
      guard isEnabled, let file, file.copyableReference != nil else { return }
      style?.environment.values?.conversationActions.openAttachment?(file)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
      guard let reference = file?.copyableReference else { return nil }
      let menu = NSMenu()
      let copy = menu.addItem(
        withTitle: "Copy Reference", action: #selector(copyReference(_:)), keyEquivalent: "")
      copy.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
      copy.target = self
      copy.representedObject = reference
      return menu
    }

    @objc private func copyReference(_ sender: NSMenuItem) {
      if let reference = sender.representedObject as? String { Pasteboard.copy(reference) }
    }

    override func drawFocusRingMask() {
      NSBezierPath(roundedRect: bounds, xRadius: Theme.Radius.medium, yRadius: Theme.Radius.medium)
        .fill()
    }

    override func draw(_ dirtyRect: NSRect) {
      let radius = Theme.Radius.medium
      let shape = NSBezierPath(
        roundedRect: bounds.insetBy(dx: stroke / 2, dy: stroke / 2), xRadius: radius,
        yRadius: radius)
      (isHighlighted ? fill.blended(withFraction: 0.1, of: ink) ?? fill : fill).setFill()
      shape.fill()
      border.setStroke()
      shape.lineWidth = stroke
      shape.stroke()
      let opacity: CGFloat = isEnabled ? 1 : 0.5
      if let glyph {
        let rect = NSRect(
          x: Theme.Spacing.medium, y: (bounds.height - glyph.size.height) / 2,
          width: glyph.size.width, height: glyph.size.height)
        glyph.draw(
          in: rect, from: .zero, operation: .sourceOver, fraction: opacity, respectFlipped: true,
          hints: nil)
      }
      let leading = Theme.Spacing.medium + (glyph?.size.width ?? 0) + Theme.Spacing.small
      let width = max(0, bounds.width - leading - Theme.Spacing.medium)
      let nameHeight = ceil(
        Self.nameFont.ascender - Self.nameFont.descender + Self.nameFont.leading)
      let textRect = CGRect(x: leading, y: Theme.Spacing.small, width: width, height: nameHeight)
      label(title, font: Self.nameFont, color: ink, opacity: opacity).draw(in: textRect)
      let detailRect = CGRect(
        x: leading, y: textRect.maxY, width: width, height: bounds.height - textRect.maxY)
      label(detail, font: Self.detailFont, color: secondary, opacity: opacity).draw(in: detailRect)
    }

    private func label(_ text: String, font: NSFont, color: NSColor, opacity: CGFloat)
      -> NSAttributedString
    {
      NSAttributedString(
        string: text,
        attributes: [
          .font: font, .foregroundColor: color.withAlphaComponent(color.alphaComponent * opacity),
          .paragraphStyle: Self.paragraph,
        ])
    }
  }

  // MARK: - TranscriptAttachmentImage

  /// A visible transcript image. The session owns its bytes and the row owns its controls.
  final class TranscriptAttachmentImage: MacChatImageView, TranscriptAttachmentCard {
    private(set) var file: Attachment?
    var sizeChanged: (() -> Void)?
    private weak var style: TranscriptTableTextStyle?
    private weak var reader: AttachmentPreviews?
    private var request: Task<Void, Never>?
    private var pendingIndicator: Task<Void, Never>?
    private var failure: String?
    private let progress: NSProgressIndicator
    private var fallback: TranscriptAttachmentButton?
    private var fill = NSColor.controlBackgroundColor

    init(progress: NSProgressIndicator = NSProgressIndicator()) {
      self.progress = progress
      super.init(frame: .zero)
      progress.style = .spinning
      progress.controlSize = .small
      progress.sizeToFit()
      addSubview(progress)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func size(width: CGFloat) -> CGSize {
      if let fallback { return fallback.size(width: width) }
      let known =
        photo.map { Geometry(natural: $0.image.size, canSave: $0.document != nil) }
        ?? file?.reference.flatMap { reader?.geometry.cached($0) }
      return Self.size(known, width: width)
    }

    func show(_ next: Attachment, style: TranscriptTableTextStyle, fill: NSColor) {
      let reader = style.environment.values?.attachmentPreviews
      if self.reader !== reader || file?.reference != next.reference {
        resetPreview()
      } else if file?.title != next.title, var photo {
        photo.document = ChatImageExport(data: photo.original, suggestedName: next.title)
        show(photo, title: next.title, enabled: style.controlsEnabled)
      }
      file = next
      self.reader = reader
      self.style = style
      self.fill = fill
      updateControls()
      loadIfVisible()
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if unsafe window == nil {
        request?.cancel()
        request = nil
        stopLoadingIndicator()
      } else {
        loadIfVisible()
      }
    }

    private func loadIfVisible() {
      guard unsafe window != nil, let reader, let reference = file?.previewableImage,
        photo == nil, failure == nil, request == nil
      else { return }
      // Cached previews usually finish before an animated indicator needs to appear.
      pendingIndicator = Task { [weak self] in
        try? await Task.sleep(for: .milliseconds(120))
        guard !Task.isCancelled, let self, unsafe window != nil, request != nil else { return }
        progress.startAnimation(nil)
      }
      request = Task { [weak self] in
        do {
          let data = try await reader.data(for: reference)
          try Task.checkCancellation()
          let image = try await MacChatPhoto.preview(from: data)
          guard !Task.isCancelled, let self, let file else { return }
          let loaded = MacChatPhoto(data: data, image: image, suggestedName: file.title)
          show(loaded, title: file.title, enabled: style?.controlsEnabled ?? false)
          reader.geometry.store(
            Geometry(natural: loaded.image.size, canSave: loaded.document != nil), for: reference)
        } catch {
          guard !Task.isCancelled else { return }
          if error is CancellationError {
            self?.request = nil
            self?.stopLoadingIndicator()
            return
          }
          self?.failure = error.localizedDescription
        }
        self?.request = nil
        self?.updateControls()
        self?.sizeChanged?()
      }
    }

    private func stopLoadingIndicator() {
      pendingIndicator?.cancel()
      pendingIndicator = nil
      progress.stopAnimation(nil)
    }

    private func updateControls() {
      guard let style, let file else { return }
      let loading = photo == nil && failure == nil
      progress.isHidden = !loading
      if !loading { stopLoadingIndicator() }
      progress.setAccessibilityLabel("Loading image \(file.title)")
      show(photo, title: file.title, enabled: style.controlsEnabled)
      if let failure {
        let button = fallback ?? TranscriptAttachmentButton(frame: .zero)
        if fallback == nil { addSubview(button) }
        fallback = button
        button.show(file, style: style, fill: fill)
        button.toolTip = failure
        button.setAccessibilityHelp(
          [failure, button.isEnabled ? "Opens a preview" : ""]
            .filter { !$0.isEmpty }.joined(separator: ". "))
      }
      setAccessibilityChildren(
        [progress, preview, save, fallback].compactMap { $0 }.filter { !$0.isHidden })
      needsDisplay = true
      needsLayout = true
    }

    override func draw(_ dirtyRect: NSRect) {
      if !progress.isHidden {
        (style?.palette?.hover ?? .controlBackgroundColor).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: Theme.Radius.small, yRadius: Theme.Radius.small)
          .fill()
      }
    }

    override func layout() {
      super.layout()
      fallback?.frame = bounds
      progress.setFrameOrigin(
        CGPoint(
          x: (bounds.width - progress.frame.width) / 2,
          y: (bounds.height - progress.frame.height) / 2))
    }

    private func resetPreview() {
      stopLoadingIndicator()
      request?.cancel()
      request = nil
      show(nil, title: "", enabled: false)
      fallback?.retire()
      fallback = nil
      failure = nil
    }

    func retire() {
      sizeChanged = nil
      resetPreview()
      reader = nil
      file = nil
      removeFromSuperview()
    }
  }
#endif
