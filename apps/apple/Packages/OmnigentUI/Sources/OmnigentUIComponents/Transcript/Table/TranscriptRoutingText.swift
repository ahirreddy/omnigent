#if os(macOS)
  import AppKit
  typealias RoutingCaption = NSTextField
  typealias RoutingParagraph = NSTextField
  typealias RoutingFont = NSFont
#elseif os(iOS)
  import UIKit
  typealias RoutingCaption = UILabel
  typealias RoutingParagraph = UITextView
  typealias RoutingFont = UIFont
#endif

#if os(macOS) || os(iOS)
  import SwiftUI

  enum RoutingText {
    static func label() -> RoutingCaption {
      #if os(macOS)
        let label = NSTextField(labelWithString: "")
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        return label
      #else
        return UILabel()
      #endif
    }

    static func set(_ label: RoutingCaption, _ text: NSAttributedString, spoken: String? = nil) {
      #if os(macOS)
        label.attributedStringValue = text
        label.setAccessibilityLabel(spoken)
      #else
        label.attributedText = text
        label.accessibilityLabel = spoken
      #endif
    }

    static func fragment(_ text: String, font: RoutingFont, secondary: Bool = false)
      -> NSAttributedString
    {
      #if os(macOS)
        let color = secondary ? NSColor.secondaryLabelColor : NSColor.labelColor
      #else
        let color = secondary ? UIColor.secondaryLabel : UIColor.label
      #endif
      return NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
    }

    static func font(_ style: TranscriptNativeTextStyle) -> RoutingFont {
      #if os(macOS)
        NSFont.preferredFont(forTextStyle: .callout)
      #else
        let traits = UITraitCollection(
          preferredContentSizeCategory: UIContentSizeCategory(
            style.environment.values?.dynamicTypeSize ?? .large))
        return UIFont.preferredFont(forTextStyle: .callout, compatibleWith: traits)
      #endif
    }

    static func paragraph() -> RoutingParagraph {
      #if os(macOS)
        let view = NSTextField(wrappingLabelWithString: "")
        view.textColor = .secondaryLabelColor
      #else
        let view = UITextView()
        view.isScrollEnabled = false
        view.isEditable = false
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.backgroundColor = .clear
        view.textColor = .secondaryLabel
      #endif
      view.isSelectable = true
      return view
    }

    static func set(_ view: RoutingParagraph, text: String, font: RoutingFont) {
      view.font = font
      #if os(macOS)
        if view.stringValue != text { view.stringValue = text }
      #else
        if view.text != text { view.text = text }
      #endif
    }

    static func height(_ view: RoutingParagraph, width: CGFloat) -> CGFloat {
      let size = CGSize(width: max(1, width), height: .greatestFiniteMagnitude)
      #if os(macOS)
        return ceil(view.cell?.cellSize(forBounds: CGRect(origin: .zero, size: size)).height ?? 0)
      #else
        return ceil(view.sizeThatFits(size).height)
      #endif
    }
  }

  final class TranscriptRoutingTask: LoopingPlatformView {
    private let title = RoutingText.label()
    private let agent = RoutingText.label()
    private let model = RoutingText.label()
    private(set) var rationale: RoutingParagraph?
    private var badge = false
    #if os(macOS)
      override var isFlipped: Bool { true }
    #endif

    override init(frame: CGRect) {
      super.init(frame: frame)
      addSubview(title)
      addSubview(agent)
      addSubview(model)
      #if os(macOS)
        model.wantsLayer = true
        model.alignment = .center
      #else
        model.textAlignment = .center
        model.clipsToBounds = true
      #endif
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ task: SmartRoutingPlan.Task, judging: Bool, font: RoutingFont) {
      RoutingText.set(
        title,
        RoutingText.fragment(
          task.title, font: .monospacedSystemFont(ofSize: font.pointSize, weight: .regular)))
      agent.isHidden = task.agent.isEmpty
      if !agent.isHidden {
        RoutingText.set(agent, RoutingText.fragment("→ \(task.agent)", font: font, secondary: true))
      }
      badge = task.model != nil
      let modelFont =
        badge
        ? RoutingFont.monospacedSystemFont(ofSize: max(9, font.pointSize * 0.76), weight: .medium)
        : font
      let label = task.model.map(SmartRoutingPlan.shortModelName) ?? (judging ? "Sizing…" : "—")
      RoutingText.set(
        model, RoutingText.fragment(label, font: modelFont, secondary: !badge),
        spoken: task.model)
      #if os(macOS)
        model.toolTip = task.model
        model.layer?.backgroundColor = badge ? NSColor.quaternaryLabelColor.cgColor : nil
      #else
        model.layer.backgroundColor =
          badge ? UIColor.quaternaryLabel.resolvedColor(with: traitCollection).cgColor : nil
      #endif
      if task.rationale.isEmpty {
        rationale?.removeFromSuperview()
        rationale = nil
      } else {
        let text = rationale ?? RoutingText.paragraph()
        if rationale == nil {
          rationale = text
          addSubview(text)
        }
        RoutingText.set(text, text: task.rationale, font: font)
      }
    }

    func fit(width: CGFloat, rtl: Bool) -> CGFloat {
      let height = ceil(
        max(title.intrinsicContentSize.height, model.intrinsicContentSize.height + (badge ? 4 : 0)))
      let badgeWidth = min(width * 0.5, ceil(model.intrinsicContentSize.width) + (badge ? 12 : 0))
      let room = max(0, width - badgeWidth - Theme.Spacing.small)
      let gap = agent.isHidden ? 0 : Theme.Spacing.small
      let agentWidth =
        agent.isHidden ? 0 : min(ceil(agent.intrinsicContentSize.width), max(0, (room - gap) / 2))
      let titleWidth = min(ceil(title.intrinsicContentSize.width), max(0, room - gap - agentWidth))
      title.frame = CGRect(x: rtl ? width - titleWidth : 0, y: 0, width: titleWidth, height: height)
      let leading = titleWidth + gap
      agent.frame = CGRect(
        x: rtl ? width - leading - agentWidth : leading, y: 0, width: agentWidth, height: height)
      model.frame = CGRect(x: rtl ? 0 : width - badgeWidth, y: 0, width: badgeWidth, height: height)
      #if os(macOS)
        model.layer?.cornerRadius = height / 2
      #else
        model.layer.cornerRadius = height / 2
      #endif
      guard let rationale else { return height }
      rationale.frame = CGRect(
        x: 0, y: height + 2, width: width, height: RoutingText.height(rationale, width: width))
      return rationale.frame.maxY
    }
  }
#endif
