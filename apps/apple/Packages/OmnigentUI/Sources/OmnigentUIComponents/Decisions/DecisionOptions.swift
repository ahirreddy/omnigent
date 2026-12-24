import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

#if os(macOS)
  typealias DecisionOptionsBase = NSView
  private typealias OptionButton = MacDecisionButton
#else
  typealias DecisionOptionsBase = UIView
  private typealias OptionButton = UIButton
#endif

/// Both the inline question and compact dock send the exact answer supplied by the agent.
struct DecisionOptions {
  let options: [String]
  let cardID: String
  let expanded: Bool
  let enabled: Bool
  let act: (DecisionResponse) -> Void

}

#if os(macOS)
  extension DecisionOptions: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = DecisionOptionsView
    func makeControl(context: Context) -> DecisionOptionsView { DecisionOptionsView(frame: .zero) }
    func refresh(_ view: DecisionOptionsView, context: Context) {
      view.update(self, environment: context.environment)
    }
    func measure(
      _ proposal: ControlSizeLimit, control nsView: DecisionOptionsView, context: Context
    )
      -> CGSize?
    {
      nsView.size(at: proposal.width)
    }
  }
#else
  extension DecisionOptions: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = DecisionOptionsView
    func makeControl(context: Context) -> DecisionOptionsView { DecisionOptionsView(frame: .zero) }
    func refresh(_ view: DecisionOptionsView, context: Context) {
      view.update(self, environment: context.environment)
    }
    func measure(
      _ proposal: ControlSizeLimit, control uiView: DecisionOptionsView, context: Context
    )
      -> CGSize?
    {
      uiView.size(at: proposal.width)
    }
  }
#endif

final class DecisionOptionsView: DecisionOptionsBase {
  private var buttons: [OptionButton] = []
  private var answers: [String] = []
  private var prefix = ""
  private var cancelID: String?
  private var titles: [String] = []
  private var expanded = false
  private var rightToLeft = false
  private var font = PlatformFont.systemFont(ofSize: 13)
  private var act: ((DecisionResponse) -> Void)?
  private var enabled = true
  private struct Arrangement {
    var width: CGFloat?
    var frames: [CGRect]
    var size: CGSize
  }
  private var layoutCache: Arrangement?

  func update(_ request: DecisionOptions, environment: NativeViewContext) {
    act = request.act
    let expanded = request.expanded
    let enabled = request.enabled && environment.isEnabled
    let options = request.options
    let id = "\(environment.decisionIDPrefix)decision-option-\(request.cardID)-"
    let cancelID =
      expanded ? "\(environment.decisionIDPrefix)decision-cancel-\(request.cardID)" : nil
    #if os(macOS)
      let size = NSFont.systemFontSize(for: expanded ? .large : .regular)
      let nextFont = NSFont.systemFont(ofSize: size)
    #else
      let traits = UITraitCollection(
        preferredContentSizeCategory: environment.dynamicTypeSize.category)
      let nextFont = UIFont.preferredFont(
        forTextStyle: expanded ? .body : .subheadline, compatibleWith: traits)
    #endif
    let rtl = environment.layoutDirection == .rightToLeft
    guard
      answers != options || id != prefix || self.cancelID != cancelID || self.expanded != expanded
        || self.enabled != enabled
        || rightToLeft != rtl || nextFont != font
    else { return }
    answers = options
    prefix = id
    self.cancelID = cancelID
    titles = options
    if cancelID != nil { titles.append(String(localized: "Cancel")) }
    self.expanded = expanded
    self.enabled = enabled
    rightToLeft = rtl
    font = nextFont

    while buttons.count > titles.count { buttons.removeLast().removeFromSuperview() }
    for (index, answer) in titles.enumerated() {
      let cancels = index == options.count
      let identifier = cancels ? cancelID : "\(id)\(index)"
      configure(
        button(at: index), title: answer, identifier: identifier, cancels: cancels,
        environment: environment)
    }
    #if os(macOS)
      needsLayout = true
    #else
      setNeedsLayout()
    #endif
    layoutCache = nil
    invalidateIntrinsicContentSize()
  }

  private func button(at index: Int) -> OptionButton {
    if index == buttons.count {
      #if os(macOS)
        let button = MacDecisionButton(frame: .zero)
        button.onPress = { [weak self] in self?.choose($0) }
        button.cell?.wraps = true
        button.lineBreakMode = .byWordWrapping
      #else
        let button = UIButton(configuration: .gray())
        button.addTarget(self, action: #selector(choose(_:)), for: .primaryActionTriggered)
      #endif
      button.tag = index
      addSubview(button)
      buttons.append(button)
    }
    return buttons[index]
  }

  private func configure(
    _ button: OptionButton, title answer: String, identifier: String?, cancels: Bool,
    environment: NativeViewContext
  ) {
    #if os(macOS)
      button.secondary = cancels
      button.applyTint(nil, enabled: enabled)
      button.contentTintColor = cancels ? .secondaryLabelColor : .labelColor
      button.controlSize = expanded ? .large : .regular
      button.font = cancels ? .preferredFont(forTextStyle: .callout) : font
      button.identify(identifier, title: answer)
      button.setAccessibilityLabel(answer)
      button.alignment = expanded ? (rightToLeft ? .right : .left) : .center
    #else
      let traits = UITraitCollection(
        preferredContentSizeCategory: environment.dynamicTypeSize.category)
      button.isEnabled = enabled
      var title = AttributedString(answer)
      title.font = cancels ? .preferredFont(forTextStyle: .callout, compatibleWith: traits) : font
      var configuration = cancels ? UIButton.Configuration.plain() : .gray()
      configuration.titleLineBreakMode = .byWordWrapping
      configuration.contentInsets = .init(top: 4, leading: 12, bottom: 4, trailing: 12)
      configuration.baseForegroundColor = cancels ? .secondaryLabel : .label
      configuration.attributedTitle = title
      button.configuration = configuration
      button.contentHorizontalAlignment = expanded ? (rightToLeft ? .right : .left) : .center
      button.accessibilityIdentifier = identifier
    #endif
  }

  @objc private func choose(_ sender: OptionButton) {
    guard enabled, buttons.indices.contains(sender.tag), buttons[sender.tag] === sender else {
      return
    }
    if sender.tag == answers.count {
      act?(.decline)
    } else {
      act?(.answer(value: answers[sender.tag]))
    }
  }

  func size(at proposedWidth: CGFloat?) -> CGSize {
    layout(at: proposedWidth).size
  }

  private func layout(at proposedWidth: CGFloat?) -> Arrangement {
    let spacing = Theme.Spacing.small
    let limit = proposedWidth.flatMap { $0.isFinite ? max(0, $0) : nil }
    if let layoutCache, layoutCache.width == limit {
      return layoutCache
    }
    var frames: [CGRect] = []
    var leading: CGFloat = 0
    var top: CGFloat = 0
    var height: CGFloat = 0
    var widest: CGFloat = 0
    for (index, button) in buttons.enumerated() {
      var natural = button.intrinsicContentSize
      #if os(macOS)
        natural.width += 24
      #endif
      let cancels = index == answers.count
      let fillsWidth = expanded && !cancels
      let width = fillsWidth ? (limit ?? natural.width) : min(limit ?? natural.width, natural.width)
      let textWidth = max(1, width - 24)
      let wrapped = NSAttributedString(string: titles[index], attributes: [.font: font])
        .boundingRect(
          with: CGSize(width: textWidth, height: .greatestFiniteMagnitude),
          options: [.usesLineFragmentOrigin, .usesFontLeading],
          context: nil)
      #if os(macOS)
        let minimum: CGFloat = cancels ? 20 : (expanded ? 32 : 24)
      #else
        let minimum: CGFloat = 44
      #endif
      let buttonHeight = max(minimum, natural.height, ceil(wrapped.height) + 8)
      if index > 0, expanded || leading + width > (limit ?? .infinity) {
        leading = 0
        top += height + spacing
        height = 0
      }
      frames.append(CGRect(x: leading, y: top, width: width, height: buttonHeight))
      widest = max(widest, leading + width)
      leading += width + spacing
      height = max(height, buttonHeight)
    }
    let size = CGSize(width: widest, height: top + height)
    let result = Arrangement(width: limit, frames: frames, size: size)
    layoutCache = result
    return result
  }

  private func placeButtons() {
    for (button, frame) in zip(buttons, layout(at: bounds.width).frames) {
      var frame = frame
      if rightToLeft { frame.origin.x = bounds.width - frame.maxX }
      button.frame = frame
    }
  }

  #if os(macOS)
    override var isFlipped: Bool { true }
    override func layout() {
      super.layout()
      placeButtons()
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      placeButtons()
    }
  #endif
}

/// One request in one line, plus the agent or session: "Run `cargo test -p omnigent-core auth`"
/// · "Codex". When the whole payload fits, the row answers directly (Reject and Approve, or the
/// answers); anything substantial shows "Review", which opens the full card.
struct DecisionSummaryRow {
  let card: DecisionCard
  let phase: DecisionPhase
  let context: String?
  let canRespond: Bool
  /// Inline answers are offered (the compact dock); `false` in the expanded request list.
  let showsActions: Bool
  var isSelected = false
  let act: (DecisionResponse) -> Void
  let open: @MainActor () -> Void
  func makeView(in values: NativeViewContext) -> NativeView {
    let summary = DecisionSummary(card)
    let row: NativeView
    #if os(macOS)
      if showsActions, summary.answersInline, case .approval = card.kind, !card.needsBrowser,
        phase == .pending || isFailed, values.dynamicTypeSize == .large,
        values.layoutWidth != .compact
      {
        row = MacApprovalSummaryRow(row: self, summary: summary, codeFont: MessageCodeFont())
          .makeView(in: values)
      } else {
        row = adaptiveRow(summary, in: values)
      }
    #else
      if showsActions, summary.answersInline, case .choice(_, let options) = card.kind,
        phase == .pending || isFailed
      {
        row = MobileDecisionChoiceRow(row: self, summary: summary, options: options).makeView(
          in: values)
      } else {
        row = adaptiveRow(summary, in: values)
      }
    #endif
    let stack = NativeStack(spacing: Theme.Spacing.tiny, views: [row])
    if card.isMirrored { stack.append(DecisionRequesterLine(card: card).makeView(in: values)) }
    return stack.named("\(values.decisionIDPrefix)decision-row-\(card.id)")
  }

  private func adaptiveRow(_ summary: DecisionSummary, in values: NativeViewContext) -> NativeView {
    let row = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(horizontal: Theme.Spacing.extraSmall, vertical: Theme.Spacing.tiny))
    if isSelected {
      row.backdrop = ThemeBackdrop(.card(tint: .selection), in: values, radius: Theme.Radius.small)
    }
    row.append(DecisionStateGlyph(card: card, phase: phase).makeView(in: values))
    let titles = NativeStack(spacing: Theme.Spacing.tiny)
    titles.append(SummaryText(summary: summary).makeView(in: values))
    let subtitle = summary.subtitle(context: context, phase: phase)
    if let subtitle {
      titles.append(
        contentLabel(
          subtitle, font: values.font(.caption1),
          color: isFailed ? Theme.failure.resolve(in: values) : .secondaryText,
          lines: values.layoutWidth == .compact ? 2 : 1))
    }
    row.append(titles, share: 1)
    let label = [summary.plain, subtitle].compactMap(\.self).joined(separator: ", ")
    let target = PressableContent(row, label: label, in: values, action: open)
    target.button.explain(showsActions ? "Shows the full request" : "Selects this request")
    let id = showsActions ? "decision-open" : "decision-select"
    target.button.identify("\(values.decisionIDPrefix)\(id)-\(card.id)")
    #if os(macOS)
      target.button.setAccessibilitySelected(isSelected)
    #else
      if isSelected { target.button.accessibilityTraits.insert(.selected) }
    #endif
    guard let actions = trailing(summary, in: values) else { return target }
    return ContentPair(target, actions)
  }

  private func trailing(_ summary: DecisionSummary, in values: NativeViewContext) -> NativeView? {
    let prefix = values.decisionIDPrefix
    switch phase {
    case .resolving: return LoadingCaptionView(title: "Sending your response")
    case .answered(let text, _):
      return contentLabel(text, font: values.font(.caption1), color: .secondaryText, lines: 1)
    case .pending, .failed: break
    }
    guard showsActions else { return nil }
    if summary.answersInline {
      switch card.kind {
      case .approval where card.needsBrowser:
        return BrowserHandoffControls(card: card, canRespond: canRespond, act: act).makeView(
          in: values)
      case .approval:
        let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
        let reject = ContentAction("Reject", in: values) { act(.decline) }
        reject.isEnabled = values.isEnabled && canRespond
        row.append(reject.named("\(prefix)approval-decline-\(card.id)"))
        let shortcut = values.decisionShortcutCardID
        row.append(
          ApproveButton(
            title: "Approve", cardID: card.id, isEnabled: canRespond,
            ownsShortcut: values.decisionShortcutIsLive && shortcut == card.id,
            identifier: "\(prefix)approval-approve-\(card.id)", controlSize: .regular,
            isProminent: shortcut == nil || shortcut == card.id
          ) { act(.approve) }.makeView(in: values))
        return row
      case .choice(_, let options):
        return DecisionOptions(
          options: options, cardID: card.id, expanded: false, enabled: canRespond,
          act: act
        ).makeView(in: values)
      case .form, .externalPage, .unsupported: break
      }
    }
    let review = ContentAction("Review", symbol: "chevron.right", in: values, action: open)
    review.explain("Shows the full request")
    return review.named("\(prefix)decision-review-\(card.id)")
  }

  private var isFailed: Bool {
    if case .failed = phase { return true }
    return false
  }
}

struct SummaryText {
  let summary: DecisionSummary

  func makeView(in context: NativeViewContext) -> NativeView {
    let label = contentLabel(summary.lead, font: Theme.Typography.label, lines: 1)
    label.lineBreakMode = .byTruncatingMiddle
    if let code = summary.code {
      let text = NSMutableAttributedString(
        string: summary.lead + " ", attributes: [.font: Theme.Typography.label])
      text.append(
        NSAttributedString(
          string: code, attributes: [.font: DecisionCode.font(context.layoutWidth)]))
      #if os(macOS)
        label.attributedStringValue = text
      #else
        label.attributedText = text
      #endif
    }
    return label
  }
}
