#if os(iOS)
  import CoreText
  import UIKit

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
