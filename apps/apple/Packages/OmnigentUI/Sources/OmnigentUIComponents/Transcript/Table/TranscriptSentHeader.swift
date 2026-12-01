#if os(macOS)
  import AppKit
#elseif os(iOS)
  import UIKit
#endif

#if os(macOS) || os(iOS)
  import SwiftUI

  /// An acknowledged delivery's destination link and independent message disclosure.
  final class TranscriptSentHeader: LoopingPlatformView {
    #if os(macOS)
      let recipient = NSButton()
      let toggle = NSButton()
      private let verb = NSTextField(labelWithString: "")
      private let preview = NSTextField(labelWithString: "")
      private let icon = NSImageView()
      private let chevron = NSImageView()
      override var isFlipped: Bool { true }
    #else
      let recipient = UIButton(type: .system)
      let toggle = UIButton(type: .custom)
      private let verb = UILabel()
      private let preview = UILabel()
      private let icon = UIImageView()
      private let chevron = UIImageView()
    #endif
    var openRecipient: (() -> Void)?
    var toggleBody: (() -> Void)?
    private var rtl = false

    override init(frame: CGRect) {
      super.init(frame: frame)
      for view in [icon, verb, recipient, preview, chevron, toggle] { addSubview(view) }
      #if os(macOS)
        setAccessibilityRole(.group)
        setAccessibilityIdentifier("message-destination")
        for label in [verb, preview] {
          label.maximumNumberOfLines = 1
          label.lineBreakMode = .byTruncatingTail
          label.textColor = .secondaryLabelColor
          label.setAccessibilityElement(false)
        }
        for button in [recipient, toggle] {
          button.isBordered = false
          button.target = self
          button.cell?.lineBreakMode = .byTruncatingTail
        }
        toggle.action = #selector(disclose)
        recipient.action = #selector(open)
        for image in [icon, chevron] {
          image.imageScaling = .scaleProportionallyDown
          image.setAccessibilityElement(false)
          image.contentTintColor = .secondaryLabelColor
        }
      #else
        for label in [verb, preview] {
          label.numberOfLines = 1
          label.textColor = .secondaryLabel
          label.isAccessibilityElement = false
        }
        for image in [icon, chevron] {
          image.contentMode = .scaleAspectFit
          image.tintColor = .secondaryLabel
          image.isAccessibilityElement = false
        }
        recipient.titleLabel?.lineBreakMode = .byTruncatingTail
        recipient.addTarget(self, action: #selector(open), for: .primaryActionTriggered)
        toggle.addTarget(self, action: #selector(disclose), for: .primaryActionTriggered)
        accessibilityIdentifier = "message-destination"
        accessibilityElements = [recipient, toggle]
      #endif
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func open() { openRecipient?() }
    @objc private func disclose() { toggleBody?() }

    func show(
      _ message: OutboundSessionMessage, name: String?, canOpen: Bool, expanded: Bool,
      style: TranscriptNativeTextStyle
    ) {
      let title = name.map { "@\($0)" } ?? String(localized: "another session")
      let detail = expanded ? "" : SessionOrigin.preview(message.body)
      let action = expanded ? String(localized: "Hide message") : String(localized: "Show message")
      let values = style.environment.values ?? EnvironmentValues()
      rtl = values.layoutDirection == .rightToLeft
      let link = Color(Theme.link.resolve(in: values).resolve(in: values))
      let arrow = expanded ? "chevron.up" : (rtl ? "chevron.left" : "chevron.right")
      let recipientID = canOpen ? "message-destination-open-\(message.recipient)" : nil
      #if os(macOS)
        let font = NSFont.preferredFont(forTextStyle: .caption1)
        verb.font = font
        preview.font = font
        verb.stringValue = message.status.verb
        preview.stringValue = detail
        recipient.attributedTitle = NSAttributedString(
          string: title,
          attributes: [
            .font: font, .foregroundColor: canOpen ? NSColor(link) : NSColor.secondaryLabelColor,
          ])
        recipient.isEnabled = canOpen
        recipient.setAccessibilityRole(canOpen ? .button : .staticText)
        recipient.setAccessibilityLabel("\(message.status.verb) \(title)")
        recipient.setAccessibilityIdentifier(recipientID)
        recipient.toolTip = canOpen ? name.map { "Open \($0)" } : nil
        toggle.setAccessibilityLabel(action)
        toggle.setAccessibilityValue(detail)
        icon.image = NSImage(systemSymbolName: message.status.symbol, accessibilityDescription: nil)
        chevron.image = NSImage(systemSymbolName: arrow, accessibilityDescription: nil)
      #else
        let font = style.captionFont
        verb.font = font
        preview.font = font
        verb.text = message.status.verb
        preview.text = detail
        recipient.titleLabel?.font = font
        recipient.setTitle(title, for: .normal)
        recipient.setTitleColor(canOpen ? UIColor(link) : .secondaryLabel, for: .normal)
        recipient.isUserInteractionEnabled = canOpen
        recipient.accessibilityTraits = canOpen ? .button : .staticText
        recipient.accessibilityLabel = "\(message.status.verb) \(title)"
        recipient.accessibilityIdentifier = recipientID
        toggle.accessibilityLabel = action
        toggle.accessibilityValue = detail
        icon.image = UIImage(systemName: message.status.symbol)
        chevron.image = UIImage(systemName: arrow)
      #endif
    }

    func fit(width: CGFloat) -> CGFloat {
      let height = ceil(
        max(
          verb.intrinsicContentSize.height, preview.intrinsicContentSize.height,
          recipient.intrinsicContentSize.height, Theme.Control.icon))
      let gap = Theme.Spacing.tiny
      var edge: CGFloat = 0
      func place(_ view: LoopingPlatformView, _ proposed: CGFloat, gap nextGap: CGFloat = 0) {
        let length = min(max(0, proposed), max(0, width - edge))
        view.frame = CGRect(
          x: rtl ? width - edge - length : edge, y: 0, width: length, height: height)
        edge = min(width, edge + length + nextGap)
      }
      place(icon, height * 0.7, gap: gap)
      place(verb, ceil(verb.intrinsicContentSize.width), gap: gap)
      let remaining = max(0, width - edge - Theme.Spacing.small)
      let arrowWidth = min(height * 0.65, remaining)
      let textRoom = max(0, remaining - arrowWidth - gap)
      let previewWidth = ceil(preview.intrinsicContentSize.width)
      let nameWidth = min(
        ceil(recipient.intrinsicContentSize.width), max(textRoom / 2, textRoom - previewWidth))
      place(recipient, nameWidth, gap: Theme.Spacing.small)
      let start = edge
      place(preview, min(previewWidth, textRoom - nameWidth), gap: gap)
      place(chevron, arrowWidth)
      toggle.frame = CGRect(
        x: rtl ? width - edge : start, y: 0, width: edge - start, height: height)
      return height
    }
  }
#endif
