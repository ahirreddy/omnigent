#if os(iOS)
  import OmnigentCoreFFI
  import OmnigentPlatform
  import UIKit

  struct TranscriptCollectionFileMetrics {
    let name: UIFont
    let detail: UIFont
    let symbol: UIFont
    let scale: CGFloat

    init(_ values: NativeViewContext) {
      let traits = UITraitCollection(
        preferredContentSizeCategory: values.dynamicTypeSize.category)
      scale = max(1, values.displayScale)
      name = .preferredFont(forTextStyle: .callout, compatibleWith: traits)
      detail = .preferredFont(forTextStyle: .caption2, compatibleWith: traits)
      symbol = .preferredFont(forTextStyle: .body, compatibleWith: traits)
    }

    var nameHeight: CGFloat { ceil(name.lineHeight * scale) / scale }
    var detailHeight: CGFloat { ceil(detail.lineHeight * scale) / scale }

    func icon(for file: Attachment) -> UIImage? {
      UIImage(
        systemName: file.cardSymbol, withConfiguration: UIImage.SymbolConfiguration(font: symbol))
    }

    func size(of file: Attachment, width: CGFloat) -> CGSize {
      let titleWidth = file.title.size(withAttributes: [.font: name]).width
      let subtitleWidth = file.cardSubtitle.size(withAttributes: [.font: detail])
        .width
      let textWidth = ceil(max(titleWidth, subtitleWidth))
      let innerWidth = textWidth + (icon(for: file)?.size.width ?? 0) + Theme.Spacing.small
      return CGSize(
        width: min(width, innerWidth + 2 * Theme.Spacing.medium),
        height: nameHeight + detailHeight + 2 * Theme.Spacing.small)
    }
  }

  extension TranscriptCollectionStripLayout {
    func below(_ column: CGRect, mirrored: Bool) -> CGRect {
      let leading = mirrored ? column.maxX - size.width : column.minX
      return CGRect(
        origin: CGPoint(x: leading, y: column.maxY + Theme.Spacing.small), size: size)
    }

    init(
      files: [Attachment], width: CGFloat, metrics: TranscriptCollectionFileMetrics,
      images: TranscriptCollectionImageSizes
    ) {
      var cursor = FlowLayout.Cursor(width: width, spacing: Theme.Spacing.small)
      frames = files.map { file in
        let size = images.size(of: file, width: width) ?? metrics.size(of: file, width: width)
        return CGRect(origin: cursor.place(size), size: size)
      }
      size = cursor.size
    }
  }

  extension TranscriptCollectionImageSizes {
    func size(of file: Attachment, width: CGFloat) -> CGSize? {
      guard previews != nil, let reference = file.previewableImage else { return nil }
      let proposal = ControlSizeLimit(width: width, height: nil)
      switch attachments.cached(reference) {
      case .loaded(let geometry): return Geometry.size(geometry, in: proposal)
      case .unavailable: return nil
      case nil: return Geometry.size(nil, in: proposal)
      }
    }
  }

  extension TranscriptCollectionTextStyle {
    func stripLayout(for message: TranscriptTableTextMessage, width: CGFloat)
      -> TranscriptCollectionStripLayout?
    {
      guard let accessory = message.messageAccessory else { return nil }
      return stripLayout(accessory, available: textWidth(of: message, width: width))
    }

    func stripLayout(_ accessory: TranscriptTableAccessory, available: CGFloat)
      -> TranscriptCollectionStripLayout?
    {
      switch accessory {
      case .mentions(let paths):
        return TranscriptCollectionStripLayout(
          paths, width: available, font: captionFont, scale: scale)
      case .attachments(let files):
        guard let values = environment.values else { return nil }
        return TranscriptCollectionStripLayout(
          files: files, width: available, metrics: .init(values), images: images)
      default:
        return nil
      }
    }
  }

  final class TranscriptCollectionFileCards: UIView {
    var sizeChanged: (() -> Void)?
    private var cards: [any TranscriptCollectionAttachmentCard] = []
    private var files: [Attachment] = []
    private var layout: TranscriptCollectionStripLayout?
    private var styleSerial = -1
    private var measuredWidth: CGFloat?

    override init(frame: CGRect) {
      super.init(frame: frame)
      isAccessibilityElement = false
      accessibilityContainerType = .semanticGroup
    }

    required init?(coder: NSCoder) { nil }

    func show(_ files: [Attachment], width: CGFloat, style: TranscriptCollectionTextStyle) -> CGSize
    {
      if measuredWidth == width, self.files == files, styleSerial == style.serial, let layout {
        return layout.size
      }
      guard let values = style.environment.values else { return .zero }
      let layout = TranscriptCollectionStripLayout(
        files: files, width: width, metrics: .init(values), images: style.images)
      show(files, layout: layout, style: style)
      measuredWidth = width
      return layout.size
    }

    func show(
      _ files: [Attachment], layout: TranscriptCollectionStripLayout,
      style: TranscriptCollectionTextStyle
    ) {
      guard self.files != files || self.layout != layout || styleSerial != style.serial,
        let values = style.environment.values
      else { return }
      measuredWidth = nil
      self.files = files
      self.layout = layout
      styleSerial = style.serial
      var remaining = Dictionary(grouping: cards.reversed(), by: { $0.file?.id })
      let metrics = TranscriptCollectionFileMetrics(values)
      let mirrored = style.layoutDirection == .rightToLeft
      cards = zip(files, layout.frames).map { file, bounds in
        let preview = file.previewableImage != nil && values.attachmentPreviews != nil
        let card = reuse(remaining[file.id]?.popLast(), preview: preview)
        var frame = bounds
        if mirrored { frame.origin.x = layout.size.width - frame.maxX }
        if card.frame != frame { card.frame = frame }
        card.show(file, metrics: metrics, style: style, environment: values)
        if card.superview == nil { addSubview(card) }
        return card
      }
      for card in remaining.values.joined() {
        card.retire()
        card.removeFromSuperview()
      }
      accessibilityElements = cards
    }

    private func reuse(_ card: (any TranscriptCollectionAttachmentCard)?, preview: Bool)
      -> any TranscriptCollectionAttachmentCard
    {
      if let card, (card is TranscriptCollectionAttachmentImage) == preview { return card }
      card?.retire()
      card?.removeFromSuperview()
      guard preview else { return TranscriptCollectionFileCard() }
      let image = TranscriptCollectionAttachmentImage()
      image.sizeChanged = { [weak self] in
        self?.measuredWidth = nil
        self?.sizeChanged?()
      }
      return image
    }

    func retire() {
      for card in cards { card.retire() }
    }

    func menu(at location: CGPoint) -> UIMenu? {
      guard let file = cards.first(where: { $0.frame.contains(location) })?.file,
        let reference = file.copyableReference
      else { return nil }
      return UIMenu(children: [
        UIAction(
          title: String(localized: "Copy Reference"), image: UIImage(systemName: "doc.on.doc")
        ) { _ in
          Pasteboard.copy(reference)
        }
      ])
    }
  }

  extension TranscriptCollectionTextView {
    func placeMessageStrip(
      _ message: TranscriptTableTextMessage, frames: TranscriptCollectionTextFrames
    ) {
      guard case .attachments(let files) = message.messageAccessory, let frame = frames.strip,
        let layout = frames.stripLayout
      else {
        clearFileCards()
        placeMentions(message, frames: frames)
        return
      }
      clearMentions()
      placeFileCards(files, in: self, frame: frame, layout: layout)
    }

    /// The editor stays mounted when a streaming answer settles with new files.
    func placeProseFiles(
      _ message: TranscriptTableTextMessage, in parent: UIView, column: CGRect
    ) -> CGRect {
      guard let accessory = message.messageAccessory, case .attachments(let files) = accessory,
        let layout = style.stripLayout(accessory, available: column.width)
      else {
        clearFileCards()
        return column
      }
      let frame = layout.below(column, mirrored: style.layoutDirection == .rightToLeft)
      placeFileCards(files, in: parent, frame: frame, layout: layout)
      return column.union(frame)
    }

    private func placeFileCards(
      _ files: [Attachment], in parent: UIView, frame: CGRect,
      layout: TranscriptCollectionStripLayout
    ) {
      let view = fileCards ?? TranscriptCollectionFileCards(frame: frame)
      if view.superview !== parent {
        fileCards = view
        view.sizeChanged = { [weak self] in self?.showAgain() }
        accessibilityElements = nil
        parent.addSubview(view)
      }
      view.frame = frame
      view.show(files, layout: layout, style: style)
    }

    func clearMessageStrip() {
      clearFileCards()
      clearMentions()
    }

    private func clearFileCards() {
      guard let fileCards else { return }
      fileCards.retire()
      fileCards.removeFromSuperview()
      self.fileCards = nil
      accessibilityElements = nil
    }
  }

  // MARK: - TranscriptCollectionFileCard

  final class TranscriptCollectionFileCard: TouchPrimaryActionButton,
    TranscriptCollectionAttachmentCard
  {
    private(set) var file: Attachment?
    private weak var style: TranscriptCollectionTextStyle?
    private let icon = UIImageView()
    private let name = UILabel()
    private let detail = UILabel()
    private let help = UIToolTipInteraction()
    private var mirrored = false
    private var nameHeight: CGFloat = 0
    private var detailHeight: CGFloat = 0

    init() {
      super.init(frame: .zero)
      layer.cornerCurve = .continuous
      layer.cornerRadius = Theme.Radius.medium
      clipsToBounds = true
      isAccessibilityElement = true
      icon.contentMode = .scaleAspectFit
      for view in [icon, name, detail] {
        view.isAccessibilityElement = false
        addSubview(view)
      }
      addInteraction(help)
      addAction(UIAction { [weak self] _ in self?.open() }, for: .primaryActionTriggered)
    }

    required init?(coder: NSCoder) { nil }

    func show(
      _ attachment: Attachment, metrics: TranscriptCollectionFileMetrics,
      style: TranscriptCollectionTextStyle, environment: NativeViewContext
    ) {
      self.style = style
      let changed = file != attachment
      file = attachment
      if changed {
        name.text = attachment.title
        detail.text = attachment.cardSubtitle
        accessibilityIdentifier = "attachment-\(attachment.id)"
        accessibilityLabel = attachment.cardLabel
        help.defaultToolTip = attachment.reference ?? attachment.title
        accessibilityCustomActions = attachment.copyableReference.map { reference in
          [
            UIAccessibilityCustomAction(
              name: String(localized: "Copy Reference", locale: environment.locale)
            ) { _ in
              Pasteboard.copy(reference)
              return true
            }
          ]
        }
      }
      nameHeight = metrics.nameHeight
      detailHeight = metrics.detailHeight
      name.font = metrics.name
      detail.font = metrics.detail
      icon.image = metrics.icon(for: attachment)
      mirrored = style.layoutDirection == .rightToLeft
      name.textAlignment = mirrored ? .right : .left
      detail.textAlignment = name.textAlignment
      name.textColor = style.palette?.text ?? .label
      detail.textColor = style.palette?.secondary ?? .secondaryLabel
      icon.tintColor = detail.textColor
      backgroundColor = ThemeColor.surface.resolve(in: environment)
      layer.borderColor = ThemeColor.border.resolve(in: environment).cgColor
      layer.borderWidth = environment.colorSchemeContrast == .increased ? 1.5 : 0.5
      isEnabled =
        environment.isEnabled && style.canOpenAttachments && attachment.copyableReference != nil
      accessibilityHint =
        isEnabled ? String(localized: "Opens a preview", locale: environment.locale) : nil
      alpha = isEnabled ? 1 : 0.5
      setNeedsLayout()
    }

    func showFailure(_ reason: String) {
      help.defaultToolTip = reason
      accessibilityHint = [reason, accessibilityHint].compactMap { $0 }.joined(separator: ". ")
    }

    private func open() {
      guard isEnabled, let file, file.copyableReference != nil else { return }
      style?.environment.values?.conversationActions.openAttachment?(file)
    }

    func retire() {
      file = nil
      style = nil
      isEnabled = false
      accessibilityCustomActions = nil
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let inset = Theme.Spacing.medium
      let size = icon.image?.size ?? .zero
      let iconWidth = min(size.width, max(0, bounds.width - 2 * inset))
      icon.frame = CGRect(
        x: mirrored ? bounds.width - inset - iconWidth : inset,
        y: (bounds.height - size.height) / 2, width: iconWidth, height: size.height)
      let leading = inset + iconWidth + Theme.Spacing.small
      let labelX = mirrored ? inset : leading
      let width = max(0, bounds.width - leading - inset)
      name.frame = CGRect(
        x: labelX, y: Theme.Spacing.small, width: width, height: nameHeight)
      detail.frame = CGRect(
        x: labelX, y: name.frame.maxY, width: width, height: detailHeight)
    }
  }

  // MARK: - TranscriptCollectionAttachmentImage

  protocol TranscriptCollectionAttachmentCard: UIView {
    var file: Attachment? { get }
    func show(
      _ file: Attachment, metrics: TranscriptCollectionFileMetrics,
      style: TranscriptCollectionTextStyle, environment: NativeViewContext)
    func retire()
  }

  /// Attachment bytes belong to the session reader. Each card keeps its own preview controls.
  final class TranscriptCollectionAttachmentImage: UIView, TranscriptCollectionAttachmentCard {
    private(set) var file: Attachment?
    var sizeChanged: (() -> Void)?
    private weak var style: TranscriptCollectionTextStyle?
    private weak var reader: AttachmentPreviews?
    private let photo = TranscriptCollectionPhoto()
    private var preview: MobileMarkdownImagePreview.Row?
    private var fallback: TranscriptCollectionFileCard?

    func show(
      _ next: Attachment, metrics: TranscriptCollectionFileMetrics,
      style: TranscriptCollectionTextStyle, environment: NativeViewContext
    ) {
      if file != next || reader !== environment.attachmentPreviews { reset() }
      self.style = style
      reader = environment.attachmentPreviews
      file = next
      display()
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

    override func layoutSubviews() {
      super.layoutSubviews()
      preview?.frame = bounds
      fallback?.frame = bounds
    }

    private func display() {
      guard window != nil, let style, let reader, let file, let reference = file.previewableImage,
        let values = style.environment.unobservedValues, values.attachmentPreviews === reader
      else { return }
      if let reason = photo.reason {
        showFallback(file, reason: reason, style: style, values: values)
        return
      }
      let view = preview ?? MobileMarkdownImagePreview.Row(frame: bounds)
      if preview == nil {
        preview = view
        addSubview(view)
      }
      photo.display(in: view, title: file.title, values: values)
      photo.start(
        name: file.title, scale: values.displayScale,
        read: { try await reader.data(for: reference) },
        current: { [weak self] in
          self?.file == file
            && self?.style?.environment.unobservedValues?.attachmentPreviews === reader
        },
        changed: { [weak self] in self?.changed(reference) })
    }

    private func changed(_ reference: String) {
      guard let style else { return }
      let hadGeometry = preview?.geometry != nil
      display()
      // The thumbnail replaces its placeholder at the size already reported by the original.
      guard !hadGeometry || photo.reason != nil else { return }
      style.images.recordAttachment(preview?.geometry, for: reference)
      sizeChanged?()
    }

    private func showFallback(
      _ file: Attachment, reason: String, style: TranscriptCollectionTextStyle,
      values: NativeViewContext
    ) {
      preview?.closePreview()
      preview?.removeFromSuperview()
      preview = nil
      let button = fallback ?? TranscriptCollectionFileCard()
      if fallback == nil {
        fallback = button
        button.frame = bounds
        addSubview(button)
      }
      button.show(file, metrics: .init(values), style: style, environment: values)
      button.showFailure(reason)
    }

    private func reset() {
      photo.reset()
      preview?.show(nil, image: nil, title: "", enabled: false)
      fallback?.retire()
      fallback?.removeFromSuperview()
      fallback = nil
    }

    func retire() {
      reset()
      sizeChanged = nil
      file = nil
      reader = nil
      style = nil
    }
  }
#endif
