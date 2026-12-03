#if os(iOS)
  import OmnigentPlatform
  import SwiftUI
  import UIKit

  struct TranscriptCollectionFileMetrics {
    let name: UIFont
    let detail: UIFont
    let symbol: UIFont
    let scale: CGFloat

    init(_ values: EnvironmentValues) {
      let traits = UITraitCollection(
        preferredContentSizeCategory: UIContentSizeCategory(values.dynamicTypeSize))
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

  extension TranscriptCollectionPromptLayout {
    init(files: [Attachment], width: CGFloat, metrics: TranscriptCollectionFileMetrics) {
      var cursor = FlowLayout.Cursor(width: width, spacing: Theme.Spacing.small)
      frames = files.map { file in
        let size = metrics.size(of: file, width: width)
        return CGRect(origin: cursor.place(size), size: size)
      }
      size = cursor.size
    }
  }

  extension TranscriptCollectionTextStyle {
    func promptLayout(for message: TranscriptTableTextMessage, width: CGFloat)
      -> TranscriptCollectionPromptLayout?
    {
      guard let accessory = message.promptAccessory else { return nil }
      let available = textWidth(of: message, width: width)
      switch accessory {
      case .mentions(let paths):
        return TranscriptCollectionPromptLayout(
          paths, width: available, font: captionFont, scale: scale)
      case .attachments(let files):
        guard let values = environment.values else { return nil }
        return TranscriptCollectionPromptLayout(
          files: files, width: available, metrics: .init(values))
      default:
        return nil
      }
    }
  }

  final class TranscriptCollectionFileCards: UIView {
    private var cards: [TranscriptCollectionFileCard] = []
    private var files: [Attachment] = []
    private var layout: TranscriptCollectionPromptLayout?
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
      let layout = TranscriptCollectionPromptLayout(
        files: files, width: width, metrics: TranscriptCollectionFileMetrics(values))
      show(files, layout: layout, style: style)
      measuredWidth = width
      return layout.size
    }

    func show(
      _ files: [Attachment], layout: TranscriptCollectionPromptLayout,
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
        let card = remaining[file.id]?.popLast() ?? TranscriptCollectionFileCard()
        var frame = bounds
        if mirrored { frame.origin.x = layout.size.width - frame.maxX }
        if card.superview == nil { addSubview(card) }
        if card.frame != frame { card.frame = frame }
        card.show(file, metrics: metrics, style: style, environment: values)
        return card
      }
      for card in remaining.values.joined() {
        card.retire()
        card.removeFromSuperview()
      }
      accessibilityElements = cards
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
    func placePromptStrip(
      _ message: TranscriptTableTextMessage, frames: TranscriptCollectionTextFrames
    ) {
      guard case .attachments(let files) = message.promptAccessory, let frame = frames.promptStrip,
        let layout = frames.stripLayout
      else {
        clearFileCards()
        placeMentions(message, frames: frames)
        return
      }
      clearMentions()
      let view = fileCards ?? TranscriptCollectionFileCards(frame: frame)
      if fileCards == nil {
        fileCards = view
        addSubview(view)
      }
      view.frame = frame
      view.show(files, layout: layout, style: style)
    }

    func clearPromptStrip() {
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
