#if os(macOS)
  import AppKit
#elseif os(iOS)
  import UIKit
#endif

#if os(macOS) || os(iOS)
  import SwiftUI

  /// A delivery's destination link and independent message disclosure.
  final class TranscriptSentHeader: LoopingPlatformView {
    #if os(macOS)
      private(set) var duration: NSTextField?
      let recipient = NSButton()
      let toggle = NSButton()
      private let verb = NSTextField(labelWithString: "")
      private let preview = NSTextField(labelWithString: "")
      private let icon = NSImageView()
      private let chevron = NSImageView()
      override var isFlipped: Bool { true }
    #else
      private(set) var duration: UILabel?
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
    private var status: OutboundSessionMessage.Status = .sent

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
      status = message.status
      let detail = message.detail(expanded: expanded) ?? ""
      let action = expanded ? String(localized: "Hide message") : String(localized: "Show message")
      let values = style.environment.values ?? EnvironmentValues()
      rtl = values.layoutDirection == .rightToLeft
      let link = Color(Theme.link.resolve(in: values).resolve(in: values))
      let arrow = expanded ? "chevron.up" : (rtl ? "chevron.left" : "chevron.right")
      let font = configureCaptions(style: style)
      let recipientID = canOpen ? "message-destination-open-\(message.recipient)" : nil
      #if os(macOS)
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

    #if os(macOS)
      private typealias CaptionFont = NSFont
    #else
      private typealias CaptionFont = UIFont
    #endif

    private func configureCaptions(style: TranscriptNativeTextStyle) -> CaptionFont {
      #if os(macOS)
        let font = NSFont.preferredFont(forTextStyle: .caption1)
        verb.maximumNumberOfLines = status == .sent ? 1 : 0
        verb.lineBreakMode = status == .sent ? .byTruncatingTail : .byWordWrapping
        preview.maximumNumberOfLines = status == .unconfirmed ? 0 : 1
        preview.lineBreakMode = status == .unconfirmed ? .byWordWrapping : .byTruncatingTail
      #else
        let font = style.captionFont
        verb.numberOfLines = status == .sent ? 1 : 0
        verb.lineBreakMode = status == .sent ? .byTruncatingTail : .byWordWrapping
        preview.numberOfLines = status == .unconfirmed ? 0 : 1
        preview.lineBreakMode = status == .unconfirmed ? .byWordWrapping : .byTruncatingTail
      #endif
      verb.font = font
      preview.font = font
      duration?.font = .monospacedDigitSystemFont(ofSize: font.pointSize, weight: .regular)
      return font
    }

    func setDuration(_ text: String?) {
      guard let text else {
        duration?.removeFromSuperview()
        duration = nil
        return
      }
      #if os(macOS)
        let label = duration ?? NSTextField(labelWithString: "")
        if duration == nil {
          label.textColor = .secondaryLabelColor
          label.font = .monospacedDigitSystemFont(
            ofSize: preview.font?.pointSize ?? NSFont.smallSystemFontSize, weight: .regular)
          label.setAccessibilityElement(false)
          addSubview(label, positioned: .below, relativeTo: toggle)
        }
        label.stringValue = text
      #else
        let label = duration ?? UILabel()
        if duration == nil {
          label.textColor = .secondaryLabel
          label.font = .monospacedDigitSystemFont(ofSize: preview.font.pointSize, weight: .regular)
          label.isAccessibilityElement = false
          insertSubview(label, belowSubview: toggle)
        }
        label.text = text
      #endif
      duration = label
    }

    func fit(width: CGFloat) -> CGFloat {
      let gap = Theme.Spacing.tiny
      let height = ceil(
        max(
          verb.intrinsicContentSize.height, recipient.intrinsicContentSize.height,
          Theme.Control.icon))
      let iconWidth = ceil(height * 0.7)
      let arrowWidth = ceil(height * 0.65)
      let verbWidth = captionWidth(verb)
      let nameWidth = ceil(recipient.intrinsicContentSize.width)
      let previewWidth = captionWidth(preview)
      let timeWidth = duration.map { ceil($0.intrinsicContentSize.width) + gap } ?? 0
      let actionsWidth = previewWidth + (previewWidth > 0 ? gap : 0) + timeWidth + arrowWidth
      let originWidth = iconWidth + verbWidth + nameWidth + 2 * gap
      let stacked = status != .sent && originWidth + Theme.Spacing.small + actionsWidth > width
      var edge: CGFloat = 0
      var top: CGFloat = 0
      var lineHeight = height
      func place(_ view: LoopingPlatformView, _ proposed: CGFloat, gap nextGap: CGFloat = 0) {
        let length = min(max(0, proposed), max(0, width - edge))
        view.frame = CGRect(
          x: rtl ? width - edge - length : edge, y: top, width: length, height: lineHeight)
        edge = min(width, edge + length + nextGap)
      }
      func nextLine() {
        top += lineHeight + gap
        edge = 0
        lineHeight = height
      }
      if stacked {
        lineHeight = wrappedHeight(verb, width: width - iconWidth - gap, minimum: height)
      }
      place(icon, iconWidth, gap: gap)
      place(verb, verbWidth, gap: gap)
      if stacked { nextLine() }
      let available = max(0, width - edge - Theme.Spacing.small - arrowWidth - gap)
      let nameRoom = stacked ? width : max(available / 2, available - previewWidth - timeWidth)
      place(recipient, min(nameWidth, nameRoom), gap: Theme.Spacing.small)
      if stacked { nextLine() }

      let start = edge
      let noteRoom = max(0, width - edge - arrowWidth - timeWidth - gap)
      if stacked && status == .unconfirmed {
        lineHeight = wrappedHeight(preview, width: noteRoom, minimum: height)
      }
      place(preview, min(previewWidth, noteRoom), gap: previewWidth > 0 ? gap : 0)
      if let duration { place(duration, timeWidth - gap, gap: gap) }
      place(chevron, arrowWidth)
      toggle.frame = CGRect(
        x: rtl ? width - edge : start, y: top, width: edge - start, height: lineHeight)
      return top + lineHeight
    }

    #if os(macOS)
      private typealias Caption = NSTextField
    #else
      private typealias Caption = UILabel
    #endif

    private func captionWidth(_ label: Caption) -> CGFloat {
      #if os(macOS)
        label.stringValue.isEmpty
          ? 0 : ceil(label.cell?.cellSize.width ?? label.intrinsicContentSize.width)
      #else
        ceil(label.intrinsicContentSize.width)
      #endif
    }

    private func wrappedHeight(_ label: Caption, width: CGFloat, minimum: CGFloat) -> CGFloat {
      guard width > 0 else { return minimum }
      let available = CGSize(width: width, height: .greatestFiniteMagnitude)
      #if os(macOS)
        let bounds = CGRect(origin: .zero, size: available)
        let height = label.cell?.cellSize(forBounds: bounds).height ?? minimum
      #else
        let height = label.sizeThatFits(available).height
      #endif
      return max(minimum, ceil(height))
    }

  }
#endif
