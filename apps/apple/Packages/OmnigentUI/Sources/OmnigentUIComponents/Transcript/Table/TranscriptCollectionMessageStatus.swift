import OmnigentPlatform

#if os(iOS)
  import UIKit

  extension TranscriptTableTextMessage {
    /// A single text body may be followed by a native answer status.
    var hasSingleTextBody: Bool {
      let hasStatus = role == .answer && (row.isStreaming || row.interrupted)
      guard entries.count == (hasStatus ? 2 : 1),
        case .piece(let piece) = entries[0], case .text = piece.content
      else { return false }
      return true
    }

    /// The one status line supported after a prompt bubble or an answer's text.
    var messageStatus: TranscriptTableAccessory? {
      role == .user ? belowBubble : (row.interrupted ? .interrupted : nil)
    }

    var supportsPromptStatus: Bool {
      switch belowBubble {
      case nil, .interrupted: true
      case .startupDelivery: !row.interrupted
      default: false
      }
    }
  }

  /// A static status shares the working line's glyph column and the message's menu actions.
  final class TranscriptCollectionMessageStatus: UIView {
    private let image = UIImageView()
    private let label = UILabel()

    init() {
      super.init(frame: .zero)
      image.contentMode = .scaleAspectFit
      image.tintColor = .secondaryLabel
      label.textColor = .secondaryLabel
      label.numberOfLines = 0
      isAccessibilityElement = true
      accessibilityTraits = .staticText
      addSubview(image)
      addSubview(label)
    }

    required init?(coder: NSCoder) { nil }

    func show(
      _ accessory: TranscriptTableAccessory, message: TranscriptTableTextMessage,
      style: TranscriptCollectionTextStyle, column: CGRect
    ) {
      var title: LocalizedStringResource
      let symbol: String
      let font: UIFont
      switch accessory {
      case .interrupted:
        title = InterruptedLabel.title
        symbol = InterruptedLabel.symbol
        accessibilityIdentifier = InterruptedLabel(rowID: message.row.id).identifier
        font = RoutingText.font(style)
      case .startupDelivery(let outcome):
        let delivery = StartupDeliveryLabel(outcome: outcome, rowID: message.row.id)
        title = delivery.title
        symbol = StartupDeliveryLabel.symbol
        accessibilityIdentifier = delivery.identifier
        font = style.captionFont
      default: return
      }
      title.locale = style.locale
      label.text = String(localized: title)
      accessibilityLabel = label.text
      let resolvedFont: UIFont =
        style.environment.values?.legibilityWeight == .bold
        ? .systemFont(ofSize: font.pointSize, weight: .semibold) : font
      label.font = resolvedFont
      image.image = UIImage(
        systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(font: resolvedFont))
      layout(
        in: column, prompt: message.role == .user, interrupted: accessory == .interrupted,
        rtl: style.layoutDirection == .rightToLeft)
    }

    private func layout(in column: CGRect, prompt: Bool, interrupted: Bool, rtl: Bool) {
      let glyph = image.image?.size ?? .zero
      let indent = TranscriptTurnStatusColumn(
        originX: 0, width: column.width, glyphWidth: glyph.width, rightToLeft: rtl)
      let reserved =
        interrupted
        ? column.width - indent.captionWidth
        : min(column.width, ceil(glyph.width) + Theme.Spacing.small)
      let available = column.width - reserved
      let measured = label.sizeThatFits(
        CGSize(width: max(1, available), height: .greatestFiniteMagnitude))
      let textWidth = min(available, ceil(measured.width))
      let width = reserved + textWidth
      let height = ceil(max(glyph.height, measured.height))
      let gap = prompt ? Theme.Spacing.extraSmall : Theme.Spacing.small
      let alignLeft = prompt ? rtl : !rtl
      frame = CGRect(
        x: alignLeft ? column.minX : column.maxX - width, y: column.maxY + gap,
        width: width, height: height)
      let iconWidth = interrupted ? indent.glyphWidth : min(glyph.width, width)
      image.frame = CGRect(x: rtl ? width - iconWidth : 0, y: 0, width: iconWidth, height: height)
      label.textAlignment = rtl ? .right : .left
      label.frame = CGRect(x: rtl ? 0 : reserved, y: 0, width: textWidth, height: height)
    }
  }

  extension TranscriptCollectionTextView {
    /// The same label follows a retained editor or the settled drawing that replaces it.
    func placeStatus(_ message: TranscriptTableTextMessage, in parent: UIView, column: CGRect)
      -> CGFloat
    {
      guard let accessory = message.messageStatus else {
        clearStatus()
        return 0
      }
      let status = messageStatus ?? TranscriptCollectionMessageStatus()
      if status.superview !== parent {
        messageStatus = status
        accessibilityElements = nil
        parent.addSubview(status)
      }
      status.show(accessory, message: message, style: style, column: column)
      status.accessibilityCustomActions = messageAccessibilityActions()
      return status.frame.maxY - column.maxY
    }

    func clearStatus() {
      guard let messageStatus else { return }
      messageStatus.removeFromSuperview()
      self.messageStatus = nil
      accessibilityElements = nil
    }
  }
#endif
