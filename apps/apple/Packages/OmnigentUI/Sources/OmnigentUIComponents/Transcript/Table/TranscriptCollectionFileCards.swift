#if os(iOS)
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
#endif
