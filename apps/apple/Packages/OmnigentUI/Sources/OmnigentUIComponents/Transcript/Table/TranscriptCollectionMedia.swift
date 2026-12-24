#if os(iOS)
  import CoreText
  import OmnigentCoreFFI
  import OmnigentPlatform
  import UIKit

  extension TranscriptTableTextMessage {
    struct CollectionImage {
      let source: String
      let alt: String
    }

    var collectionImage: CollectionImage? {
      guard role == .answer, !row.isStreaming, entries.count == 1,
        case .piece(let piece) = entries[0],
        case .block(.image(let source, let alt)) = piece.content,
        PullRequestMarkdownAttachment(source) == nil, MarkdownImageSource(source) != nil
      else { return nil }
      return CollectionImage(source: source, alt: alt)
    }
  }

  /// Cell measurements keep the original dimensions without starting offscreen image reads.
  final class TranscriptCollectionImageSizes {
    typealias Geometry = MobileMarkdownImagePreview.Geometry
    enum AttachmentSize {
      case loaded(Geometry)
      case unavailable
    }
    struct Key: Hashable {
      let id: String
      let version: Int
    }

    private var typeSize: InterfaceTextSize?
    private var enabled = true
    private var reader: WorkspaceFileLinks?
    private var viewer: WorkspaceFileLinks?
    private var scope: WorkspaceFileLinks.Scope?
    private(set) var generation = 0
    private(set) var previews: AttachmentPreviews?
    var attachments = BoundedCache<String, AttachmentSize>(limit: 256)
    var sizes = BoundedCache<Key, Geometry>(limit: 64)

    func recordAttachment(_ geometry: Geometry?, for reference: String) {
      if let previous = attachments.cached(reference) {
        switch (previous, geometry) {
        case (.loaded, .some), (.unavailable, .none): return
        default: attachments.removeAll { key, _ in key == reference }
        }
      }
      attachments.store(geometry.map(AttachmentSize.loaded) ?? .unavailable, for: reference)
    }

    func refresh(_ values: NativeViewContext) -> Bool {
      let next = values.workspaceImageLinks
      let nextScope = next?.scope
      let readerChanged =
        reader !== next || viewer !== values.workspaceFileLinks || scope != nextScope
      let geometryChanged = typeSize != values.dynamicTypeSize
      let uploadsChanged = previews !== values.attachmentPreviews
      guard readerChanged || geometryChanged || uploadsChanged || enabled != values.isEnabled
      else { return false }
      typeSize = values.dynamicTypeSize
      enabled = values.isEnabled
      previews = values.attachmentPreviews
      if uploadsChanged {
        attachments = BoundedCache(limit: attachments.capacity)
      }
      if readerChanged || geometryChanged { sizes = BoundedCache(limit: sizes.capacity) }
      if readerChanged {
        (reader, viewer, scope) = (next, values.workspaceFileLinks, nextScope)
        generation += 1
      }
      return true
    }
  }

  /// Markdown images and attachment previews both decode thumbnails only while mounted.
  final class TranscriptCollectionPhoto {
    private var task: Task<Void, Never>?
    private var photo: MobileChatPhoto?
    private(set) var reason: String?
    var needsRead: Bool { task == nil && reason == nil && photo?.preview == nil }

    func cancel() {
      task?.cancel()
      task = nil
    }

    func reset() {
      cancel()
      photo = nil
      reason = nil
    }

    func display(
      in view: MobileMarkdownImagePreview.Row, title: String, values: NativeViewContext
    ) {
      view.semanticContentAttribute =
        values.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      view.overrideUserInterfaceStyle = values.colorScheme == .dark ? .dark : .light
      view.backgroundColor = photo == nil ? ThemeColor.hover.resolve(in: values) : .clear
      view.show(photo, image: photo?.preview, title: title, enabled: values.isEnabled)
    }

    func start(
      name: String?, scale: CGFloat, read: @escaping @MainActor () async throws -> Data,
      current: @escaping @MainActor () -> Bool, changed: @escaping @MainActor () -> Void
    ) {
      guard needsRead else { return }
      let previous = photo
      task = Task { [weak self] in
        defer { if !Task.isCancelled { self?.task = nil } }
        guard !Task.isCancelled, current() else { return }
        do {
          let loaded: MobileChatPhoto
          if let previous {
            loaded = previous
          } else {
            let bytes = try await read()
            guard !Task.isCancelled, current() else { return }
            loaded = try MobileChatPhoto(data: bytes, suggestedName: name, scale: scale)
            self?.photo = loaded
            changed()
          }
          try await loaded.preparePreview()
          guard !Task.isCancelled, current() else { return }
        } catch {
          guard !(error is CancellationError), !Task.isCancelled, current() else { return }
          self?.reason = error.localizedDescription
          self?.photo = nil
        }
        changed()
      }
    }
  }

  final class TranscriptCollectionImageCell: UIView, TranscriptCollectionFlashRow,
    TranscriptCollectionMessageActions, UIContextMenuInteractionDelegate
  {
    let style: TranscriptCollectionTextStyle
    var sizeChanged: ((any TranscriptCollectionRowView) -> Void)?
    private(set) var shown: TranscriptTableShown?
    var rowView: UIView { self }
    var kind: TranscriptTableCellKind? { .native(.answer) }
    var actionRow: Row? { message?.row }
    var selectionDocument: NSAttributedString? { nil }
    func endMessageSelection() {}

    var flashView: UIView?
    var flashingRowID: String?
    var flashFading: Task<Void, Never>?
    var flashFrame: CGRect = .zero
    private var height: CGFloat = 0
    private var generation = -1
    private var styleSerial = -1
    private let photo = TranscriptCollectionPhoto()
    private var message: TranscriptTableTextMessage?
    private var image: TranscriptTableTextMessage.CollectionImage?
    private var preview: MobileMarkdownImagePreview.Row?
    private var actions: TranscriptCollectionAnswerFooter?
    private var failure: UIButton?
    private var key: TranscriptCollectionImageSizes.Key? {
      shown.map { .init(id: $0.id, version: $0.version) }
    }

    init(style: TranscriptCollectionTextStyle) {
      self.style = style
      super.init(frame: .zero)
      accessibilityContainerType = .semanticGroup
      addInteraction(UIContextMenuInteraction(delegate: self))
    }

    required init?(coder: NSCoder) { nil }

    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      let next = TranscriptTableShown(id: row.id, version: version, width: width)
      guard next != shown || style.serial != styleSerial || style.images.generation != generation
      else { return }
      guard let message = style.message(for: row, version: version),
        let image = message.collectionImage
      else { return }
      if shown?.id != row.id || shown?.version != version || style.images.generation != generation {
        photo.reset()
        failure?.removeFromSuperview()
        failure = nil
        preview?.show(nil, image: nil, title: "", enabled: false)
      }
      self.message = message
      self.image = image
      generation = style.images.generation
      styleSerial = style.serial
      shown = next
      accessibilityIdentifier = "message-\(message.row.id)"
      display()
      showFlash(style.environment.values?.transcriptFocus?.flashedRowID)
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      if window == nil {
        preview?.closePreview()
        photo.cancel()
      } else {
        display()
      }
    }

    func didLeaveScreen() { endFlash() }
    func idealHeight(at width: CGFloat) -> CGFloat { height }

    private func display() {
      guard let image, let values = style.environment.unobservedValues else { return }
      if window != nil {
        let view = preview ?? MobileMarkdownImagePreview.Row(frame: .zero)
        if preview == nil {
          preview = view
          addSubview(view)
        }
        photo.display(in: view, title: image.alt, values: values)
        view.preview.accessibilityCustomActions = messageAccessibilityActions()
        view.isHidden = photo.reason != nil
        if let geometry = view.geometry, let key { style.images.sizes.store(geometry, for: key) }
      }
      place()
      startRead()
    }

    private func startRead() {
      guard window != nil, photo.needsRead, let image, let key,
        let values = style.environment.unobservedValues
      else { return }
      let reader = values.workspaceImageLinks
      let scope = reader?.scope
      let generation = self.generation
      photo.start(
        name: MarkdownImageSource(image.source)?.suggestedName, scale: values.displayScale,
        read: { try await MarkdownImageSource.read(image.source, using: reader) },
        current: { [weak self] in
          self?.key == key && self?.style.images.generation == generation
            && self?.style.environment.unobservedValues?.workspaceImageLinks === reader
            && reader?.scope == scope
        },
        changed: { [weak self] in self?.changed() })
    }

    private func changed() {
      let old = height
      display()
      if height != old { sizeChanged?(self) }
    }

    private func place() {
      guard let shown, let key, let message, let image else { return }
      let metrics = style.metrics(width: shown.width)
      let width = metrics.columnWidth
      let geometry = preview?.geometry ?? style.images.sizes.cached(key)
      let size = MobileMarkdownImagePreview.Geometry.size(
        geometry, in: .init(width: width, height: nil))
      let rtl = style.layoutDirection == .rightToLeft
      preview?.frame = CGRect(
        x: metrics.columnX + (rtl ? width - size.width : 0), y: 0, width: size.width,
        height: size.height)
      var bottom = size.height
      if let reason = photo.reason, let values = style.environment.unobservedValues {
        let button = showFailure(image, reason: reason, values: values)
        let natural = button.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        let fitted = CGSize(width: min(natural.width, width), height: ceil(natural.height))
        button.frame = CGRect(
          x: metrics.columnX + (rtl ? width - fitted.width : 0), y: 0, width: fitted.width,
          height: fitted.height)
        bottom = fitted.height
      }
      if message.decoration.showsActions || message.decoration.workedFor != nil {
        let footer = actions ?? TranscriptCollectionAnswerFooter(style: style)
        if actions == nil {
          actions = footer
          addSubview(footer)
          footer.sizeChanged = { [weak self] in self?.changed() }
        }
        let footerHeight = footer.show(message.row, decoration: message.decoration, width: width)
        let footerY = bottom + (footerHeight > 0 ? Theme.Spacing.small : 0)
        footer.frame = CGRect(x: metrics.columnX, y: footerY, width: width, height: footerHeight)
        bottom = footer.frame.maxY
      } else {
        actions?.removeFromSuperview()
        actions = nil
      }
      flashFrame = CGRect(x: metrics.columnX, y: 0, width: width, height: bottom).insetBy(
        dx: -Theme.Spacing.small, dy: -Theme.Spacing.small)
      height = ceil(bottom + Theme.Spacing.row)
    }

    private func showFailure(
      _ image: TranscriptTableTextMessage.CollectionImage, reason: String, values: NativeViewContext
    ) -> UIButton {
      let button = failure ?? TouchPrimaryActionButton(type: .system)
      if failure == nil {
        failure = button
        button.addTarget(self, action: #selector(openFailedFile(_:)), for: .primaryActionTriggered)
        addSubview(button)
      }
      let target = MarkdownImageSource.failureTarget(
        image.source, viewer: values.workspaceFileLinks, reader: values.workspaceImageLinks)
      let alt = image.alt.isEmpty ? "Image" : image.alt
      let title = target.map { URL(filePath: $0.path).lastPathComponent } ?? alt
      var configuration = UIButton.Configuration.plain()
      configuration.attributedTitle = AttributedString(
        title, attributes: AttributeContainer().font(.preferredFont(forTextStyle: .callout)))
      configuration.image = UIImage(systemName: "photo")
      configuration.imagePadding = Theme.Spacing.small
      configuration.contentInsets = NSDirectionalEdgeInsets(
        top: Theme.Spacing.small, leading: Theme.Spacing.medium, bottom: Theme.Spacing.small,
        trailing: Theme.Spacing.medium)
      configuration.background.backgroundColor = ThemeColor.hover.resolve(in: values)
      configuration.background.cornerRadius = Theme.Radius.small
      configuration.baseForegroundColor = .secondaryLabel
      button.configuration = configuration
      button.semanticContentAttribute =
        values.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      button.accessibilityLabel = target.map { "Open \($0.path)" } ?? "\(alt), not shown: \(reason)"
      button.accessibilityTraits = target == nil ? .staticText : .button
      button.accessibilityHint = reason
      button.accessibilityIdentifier = target == nil ? nil : "chat-image-open-file"
      button.isEnabled = values.isEnabled
      button.isUserInteractionEnabled = target != nil && values.isEnabled
      return button
    }

    @objc private func openFailedFile(_ sender: UIButton) {
      guard sender === failure, photo.reason != nil, let image,
        let values = style.environment.unobservedValues,
        let viewer = values.workspaceFileLinks,
        let target = MarkdownImageSource.failureTarget(
          image.source, viewer: viewer, reader: values.workspaceImageLinks)
      else { return }
      viewer.open(target)
    }

    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
      UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
        self.map { UIMenu(children: $0.messageMenu()) }
      }
    }
  }

  // MARK: - TranscriptCollectionFigures

  extension TranscriptTableTextMessage {
    /// The action bar needs live layout, but the drawing above it can be prepared ahead.
    var canPrewarmDrawing: Bool {
      !usesProseEditor && row.awaitingAgentSince == nil && messageStatus == nil
        && (entries.count == 1 || messageAccessory != nil || hasTrailingFigures)
        && collectionImage == nil
    }

    var usesDrawingHeight: Bool {
      !decoration.showsActions && canPrewarmDrawing && !hasTrailingFigures
    }

    /// Prose followed by figures. Other arrangements keep their full Markdown renderer.
    var hasTrailingFigures: Bool {
      guard role == .answer, !row.isStreaming,
        entries.count > 1, case .piece(let first) = entries[0], case .text = first.content
      else { return false }
      if split.separatesTable { return true }
      return entries.dropFirst().allSatisfy { entry in
        guard case .piece(let piece) = entry, case .block(let block) = piece.content else {
          return false
        }
        switch block {
        case .math, .table: return true
        case .code(let language, _): return CodeHighlighting.fenceName(language) == "mermaid"
        default: return false
        }
      }
    }
  }

  /// Only the trailing figures need a separate layout. The cell draws the selectable text before them.
  final class TranscriptCollectionFigures: UIView {
    private let style: TranscriptCollectionTextStyle
    private let environment: TranscriptCollectionRowEnvironment
    private let content = TranscriptCollectionHostedContent()
    private var shown: TranscriptTableShown?
    private var styleSerial = -1
    private(set) weak var trailingRun: MessageTextRunView?
    private var trailingSerial: UInt64 = 0
    var height: CGFloat { content.height }
    var sizeChanged: (() -> Void)?

    init(style: TranscriptCollectionTextStyle) {
      self.style = style
      environment = TranscriptCollectionRowEnvironment(style.environment)
      super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      environment.setMounted(window != nil)
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      content.place(at: .zero, width: bounds.width)
    }

    func prepareForMeasurement() { environment.prepare() }

    func restoreBitmap() -> Bool {
      guard trailingRun?.restoreBitmap(document: trailingSerial) == false else { return true }
      shown = nil
      return false
    }

    func show(_ message: TranscriptTableTextMessage, version: Int, width: CGFloat) {
      environment.prepare()
      let next = TranscriptTableShown(id: message.row.id, version: version, width: width)
      guard shown != next || styleSerial != style.serial else { return }
      shown = next
      styleSerial = style.serial
      trailingRun = nil
      let text =
        message.split.separatesTable && message.split.cited.isEmpty ? message.markdown : nil
      let root = FigureStack(
        pieces: message.split.pieces.dropFirst(), shown: next, environment: environment
      ) { [weak self] piece in
        guard let text else { return nil }
        return self?.drawing(afterTable: piece, text: text, width: width)
      }
      content.show(root, in: self) { [weak self] in self?.sizeChanged?() }
    }

    /// Only use an existing drawing. Blocks needing live controls keep the Markdown renderer.
    private func drawing(afterTable piece: MessageTextPiece, text: String, width: CGFloat)
      -> MessageTextRunView?
    {
      guard let palette = style.style, piece.inlineMath.isEmpty else { return nil }
      let key = MessageTextDocumentKey(
        text: text, piece: piece.id, style: palette, linked: [], math: [], separatesTable: true)
      guard let document = MessageTextDocuments.shared.cached(key), document.chrome.isEmpty,
        let raster = style.keptRaster(for: document, width: width), !raster.overflows,
        raster.surface != nil,
        raster.size.height * raster.scale <= TranscriptCollectionTextStyle.tallestDrawing
      else { return nil }
      let view = MessageTextRunView(run: document.run, raster: raster)
      view.openURL = { [weak self] url in self?.style.environment.openLink(url) }
      view.copyFileCitation = { [weak self] path in
        self?.style.environment.values?.copyFileCitation(path)
      }
      trailingRun = view
      trailingSerial = document.serial
      return view
    }
  }

  private struct FigureStack: TranscriptFigureContent {
    var width: CGFloat { shown.width }
    var isFigure: Bool { true }
    var figureContext: NativeViewContext? { environment.values }
    let pieces: ArraySlice<MessageTextPiece>
    let shown: TranscriptTableShown
    let environment: TranscriptCollectionRowEnvironment
    let drawing: (MessageTextPiece) -> MessageTextRunView?

    func makeView(in context: NativeViewContext, reusing previous: NativeView?) -> NativeView {
      let stack = NativeStack()
      for piece in pieces {
        let view: NativeView
        switch piece.content {
        case .block(let block):
          view = MarkdownBlockView(block: block).makeView(in: context)
        case .text(let blocks):
          view = drawing(piece) ?? MarkdownBlocksView(blocks: blocks).makeView(in: context)
        }
        stack.append(NativeStack(insets: ContentInsets(top: piece.gapAbove), views: [view]))
      }
      return stack
    }
  }

  // MARK: - TranscriptCollectionMentionChips

  extension TranscriptTableTextMessage {
    /// A single attachment strip before a prompt or after an answer.
    var messageAccessory: TranscriptTableAccessory? {
      guard !row.isStreaming, entries.count >= 2 else { return nil }
      let prompt = role == .user
      if prompt {
        guard !decoration.showsActions, supportsPromptStatus,
          entries.count == (promptFold == nil ? 2 : 3)
        else { return nil }
      } else {
        guard entries.count == (row.interrupted ? 3 : 2) else { return nil }
      }
      guard case .accessory(let accessory) = entries[prompt ? 0 : 1],
        case .piece(let piece) = entries[prompt ? 1 : 0], case .text = piece.content
      else { return nil }
      switch accessory {
      case .mentions(let paths) where prompt && !paths.isEmpty: return accessory
      case .attachments(let files) where !files.isEmpty: return accessory
      default: return nil
      }
    }

  }

  struct TranscriptCollectionStripLayout: Equatable {
    let size: CGSize
    let frames: [CGRect]

    init?(_ paths: [UserPrompt.Mention], width: CGFloat, font: UIFont, scale: CGFloat) {
      guard !paths.isEmpty else { return nil }
      var cursor = FlowLayout.Cursor(width: width, spacing: Theme.Spacing.extraSmall)
      frames = paths.map { path in
        let attributes: [NSAttributedString.Key: Any] = [.font: font]
        let label = path.path.size(withAttributes: attributes)
        let glyph = Self.symbol(path, font: font)?.size ?? .zero
        let insets = glyph.width + 3 * Theme.Spacing.small
        let available = max(0, width - insets)
        let labelWidth =
          label.width <= available
          ? label.width
          : Self.truncatedWidth(path.path, attributes: attributes, available: available)
        let pixels = max(1, scale)
        let cap = CGSize(
          width: min(width, ceil((insets + labelWidth) * pixels) / pixels),
          height: ceil(max(font.lineHeight, glyph.height) * pixels) / pixels + 2
            * Theme.Spacing.tiny)
        return CGRect(origin: cursor.place(cap), size: cap)
      }
      size = cursor.size
    }

    private static func truncatedWidth(
      _ text: String, attributes: [NSAttributedString.Key: Any], available: CGFloat
    ) -> CGFloat {
      guard available > 0 else { return 0 }
      let line = CTLineCreateWithAttributedString(
        NSAttributedString(string: text, attributes: attributes))
      let dots = CTLineCreateWithAttributedString(
        NSAttributedString(string: "…", attributes: attributes))
      guard let clipped = CTLineCreateTruncatedLine(line, available, .middle, dots) else {
        return available
      }
      return CGFloat(CTLineGetTypographicBounds(clipped, nil, nil, nil))
    }

    static func symbol(_ path: UserPrompt.Mention, font: UIFont) -> UIImage? {
      UIImage(systemName: path.symbol, withConfiguration: UIImage.SymbolConfiguration(font: font))
    }
  }

  final class TranscriptCollectionMentionChips: UIView {
    private var chips: [Chip] = []

    override init(frame: CGRect) {
      super.init(frame: frame)
      isAccessibilityElement = true
      accessibilityTraits = .staticText
    }

    required init?(coder: NSCoder) { nil }

    func show(
      _ paths: [UserPrompt.Mention], layout: TranscriptCollectionStripLayout, font: UIFont,
      locale: Locale, mirrored: Bool
    ) {
      var label = UserPrompt.attachedPathLabel(paths)
      label.locale = locale
      accessibilityLabel = String(localized: label)
      while chips.count > paths.count { chips.removeLast().removeFromSuperview() }
      for (index, path) in paths.enumerated() {
        if index == chips.count {
          let chip = Chip(frame: .zero)
          chips.append(chip)
          addSubview(chip)
        }
        let chip = chips[index]
        var frame = layout.frames[index]
        if mirrored { frame.origin.x = layout.size.width - frame.maxX }
        chip.frame = frame
        chip.show(path, font: font, mirrored: mirrored)
      }
    }

    private final class Chip: UIView {
      private let icon = UIImageView()
      private let title = UILabel()
      private let help = UIToolTipInteraction(defaultToolTip: "")
      override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .quaternaryLabel
        icon.tintColor = .label
        title.textColor = .label
        title.lineBreakMode = .byTruncatingMiddle
        addSubview(icon)
        addSubview(title)
        addInteraction(help)
        clipsToBounds = true
      }
      required init?(coder: NSCoder) { nil }
      func show(_ path: UserPrompt.Mention, font: UIFont, mirrored: Bool) {
        layer.cornerRadius = bounds.height / 2
        let edge = Theme.Spacing.small
        icon.image = TranscriptCollectionStripLayout.symbol(path, font: font)
        let size = icon.image?.size ?? .zero
        let iconWidth = min(size.width, max(0, bounds.width - 2 * edge))
        let iconX = mirrored ? bounds.width - edge - iconWidth : edge
        icon.frame = CGRect(
          x: iconX, y: (bounds.height - size.height) / 2, width: iconWidth, height: size.height)
        title.font = font
        title.text = path.path
        title.textAlignment = mirrored ? .right : .left
        let titleWidth = max(0, bounds.width - 3 * edge - iconWidth)
        title.frame = CGRect(
          x: mirrored ? edge : 2 * edge + iconWidth, y: 0, width: titleWidth, height: bounds.height)
        help.defaultToolTip = path.path
      }
    }
  }

  extension TranscriptCollectionTextView {
    func placeMentions(
      _ message: TranscriptTableTextMessage, frames: TranscriptCollectionTextFrames
    ) {
      guard case .mentions(let paths) = message.messageAccessory, let frame = frames.strip,
        let chips = frames.stripLayout
      else {
        clearMentions()
        return
      }
      let view = mentionChips ?? TranscriptCollectionMentionChips(frame: frame)
      if mentionChips == nil {
        mentionChips = view
        addSubview(view)
      }
      view.frame = frame
      view.show(
        paths, layout: chips, font: style.captionFont, locale: style.locale,
        mirrored: style.layoutDirection == .rightToLeft)
    }

    func clearMentions() {
      guard let mentionChips else { return }
      mentionChips.removeFromSuperview()
      self.mentionChips = nil
      accessibilityElements = nil
    }
  }
#endif
