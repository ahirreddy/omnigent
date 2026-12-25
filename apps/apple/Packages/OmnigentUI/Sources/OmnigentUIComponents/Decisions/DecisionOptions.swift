import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
  private typealias OptionButton = MacDecisionButton
#else
  import UIKit
  private typealias OptionButton = UIButton
#endif

struct DecisionOptions: NativeControlConfiguration {
  let options: [String]
  let cardID: String
  let expanded: Bool
  let enabled: Bool
  let act: (DecisionResponse) -> Void

  typealias Coordinator = Void
  typealias Control = DecisionOptionsView
  func makeControl(context: Context) -> DecisionOptionsView { DecisionOptionsView(frame: .zero) }
  func refresh(_ view: DecisionOptionsView, context: Context) {
    view.update(self, environment: context.environment)
  }
  func measure(_ proposal: ControlSizeLimit, control view: DecisionOptionsView, context: Context)
    -> CGSize?
  { view.size(at: proposal.width) }
}

final class DecisionOptionsView: NativeLayoutView {
  private var buttons: [OptionButton] = []
  private var answers: [String] = []
  private var prefix = ""
  private var cancelID: String?
  private var titles: [String] = []
  fileprivate var expanded = false
  fileprivate var rightToLeft = false
  fileprivate var font = PlatformFont.systemFont(ofSize: 13)
  private var act: ((DecisionResponse) -> Void)?
  fileprivate var enabled = true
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
    let nextFont = Self.optionFont(expanded: expanded, environment: environment)
    let rtl = environment.layoutDirection == .rightToLeft
    guard
      answers != options || id != prefix || self.cancelID != cancelID || self.expanded != expanded
        || self.enabled != enabled || rightToLeft != rtl || nextFont != font
    else { return }
    answers = options
    prefix = id
    self.cancelID = cancelID
    titles = options + (cancelID != nil ? [String(localized: "Cancel")] : [])
    self.expanded = expanded
    self.enabled = enabled
    rightToLeft = rtl
    font = nextFont
    while buttons.count > titles.count { buttons.removeLast().removeFromSuperview() }
    for (index, answer) in titles.enumerated() {
      let cancels = index == options.count
      configure(
        button(at: index), title: answer, identifier: cancels ? cancelID : "\(id)\(index)",
        cancels: cancels, environment: environment)
    }
    layoutCache = nil
    invalidateMeasurement()
  }

  private func button(at index: Int) -> OptionButton {
    if index == buttons.count {
      let button = makeOptionButton()
      button.tag = index
      addSubview(button)
      buttons.append(button)
    }
    return buttons[index]
  }

  @objc fileprivate func choose(_ sender: OptionButton) {
    guard enabled, buttons.indices.contains(sender.tag), buttons[sender.tag] === sender else {
      return
    }
    act?(sender.tag == answers.count ? .decline : .answer(value: answers[sender.tag]))
  }

  func size(at proposedWidth: CGFloat?) -> CGSize { layout(at: proposedWidth).size }

  private func layout(at proposedWidth: CGFloat?) -> Arrangement {
    let spacing = Theme.Spacing.small
    let limit = proposedWidth.flatMap { $0.isFinite ? max(0, $0) : nil }
    if let layoutCache, layoutCache.width == limit { return layoutCache }
    var frames: [CGRect] = []
    var leading: CGFloat = 0
    var top: CGFloat = 0
    var height: CGFloat = 0
    var widest: CGFloat = 0
    for (index, button) in buttons.enumerated() {
      let natural = CGSize(
        width: button.intrinsicContentSize.width + Self.extraButtonWidth,
        height: button.intrinsicContentSize.height)
      let cancels = index == answers.count
      let width =
        expanded && !cancels ? (limit ?? natural.width) : min(limit ?? natural.width, natural.width)
      let wrapped = NSAttributedString(string: titles[index], attributes: [.font: font])
        .boundingRect(
          with: CGSize(width: max(1, width - 24), height: .greatestFiniteMagnitude),
          options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
      let buttonHeight = max(
        Self.minimumButtonHeight(cancels: cancels, expanded: expanded), natural.height,
        ceil(wrapped.height) + 8)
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
    let result = Arrangement(
      width: limit, frames: frames, size: CGSize(width: widest, height: top + height))
    layoutCache = result
    return result
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize { size(at: limit.width) }

  override func arrange(in rect: CGRect) {
    for (button, frame) in zip(buttons, layout(at: rect.width).frames) {
      var frame = frame
      if rightToLeft { frame.origin.x = rect.width - frame.maxX }
      button.place(in: frame)
    }
  }
}

struct DecisionSummaryRow {
  let card: DecisionCard
  let phase: DecisionPhase
  let context: String?
  let canRespond: Bool
  let showsActions: Bool
  var isSelected = false
  let act: (DecisionResponse) -> Void
  let open: @MainActor () -> Void

  func makeView(in values: NativeViewContext) -> NativeView {
    let summary = DecisionSummary(card)
    let row = inlineSummaryView(summary, in: values) ?? adaptiveRow(summary, in: values)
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
    target.button.configureAccessibility(
      id:
        "\(values.decisionIDPrefix)\(showsActions ? "decision-open" : "decision-select")-\(card.id)",
      selected: isSelected)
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
        let reject = ContentAction("Reject", in: values) { act(.decline) }
        reject.isEnabled = values.isEnabled && canRespond
        let shortcut = values.decisionShortcutCardID
        return NativeStack(
          .horizontal, spacing: Theme.Spacing.small,
          views: [
            reject.named("\(prefix)approval-decline-\(card.id)"),
            DecisionActionButton(
              title: "Approve", enabled: canRespond,
              shortcut: values.decisionShortcutIsLive && shortcut == card.id,
              identifier: "\(prefix)approval-approve-\(card.id)", size: .regular,
              prominent: shortcut == nil || shortcut == card.id
            ) { act(.approve) }.makeView(in: values),
          ])
      case .choice(_, let options):
        return DecisionOptions(
          options: options, cardID: card.id, expanded: false, enabled: canRespond, act: act
        ).makeView(in: values)
      case .form, .externalPage, .unsupported: break
      }
    }
    let review = ContentAction("Review", symbol: "chevron.right", in: values, action: open)
    review.explain("Shows the full request")
    return review.named("\(prefix)decision-review-\(card.id)")
  }

  fileprivate var isFailed: Bool { if case .failed = phase { true } else { false } }
}

struct SummaryText {
  let summary: DecisionSummary

  func makeView(in context: NativeViewContext) -> NativeView {
    let label = NativeLabel(summary.lead, font: Theme.Typography.label, lines: 1)
    label.lineBreakMode = .byTruncatingMiddle
    if let code = summary.code {
      let text = NSMutableAttributedString(
        string: summary.lead + " ", attributes: [.font: Theme.Typography.label])
      text.append(
        NSAttributedString(
          string: code, attributes: [.font: DecisionCode.font(context.layoutWidth)]))
      label.attributedText = text
    }
    return label
  }
}

#if os(macOS)
  extension DecisionOptionsView {
    fileprivate static let extraButtonWidth: CGFloat = 24
    fileprivate static func optionFont(expanded: Bool, environment: NativeViewContext) -> NativeFont
    { .systemFont(ofSize: NSFont.systemFontSize(for: expanded ? .large : .regular)) }
    fileprivate static func minimumButtonHeight(cancels: Bool, expanded: Bool) -> CGFloat {
      cancels ? 20 : (expanded ? 32 : 24)
    }

    fileprivate func makeOptionButton() -> OptionButton {
      let button = MacDecisionButton(frame: .zero)
      button.onPress = { [weak self] in self?.choose($0) }
      button.cell?.wraps = true
      button.lineBreakMode = .byWordWrapping
      return button
    }

    fileprivate func configure(
      _ button: OptionButton, title answer: String, identifier: String?, cancels: Bool,
      environment: NativeViewContext
    ) {
      button.secondary = cancels
      button.applyTint(nil, enabled: enabled)
      button.contentTintColor = cancels ? .secondaryLabelColor : .labelColor
      button.controlSize = expanded ? .large : .regular
      button.font = cancels ? .preferredFont(forTextStyle: .callout) : font
      button.identify(identifier, title: answer)
      button.configureAccessibility(label: answer)
      button.alignment = expanded ? (rightToLeft ? .right : .left) : .center
    }
  }

  extension DecisionSummaryRow {
    fileprivate func inlineSummaryView(_ summary: DecisionSummary, in values: NativeViewContext)
      -> NativeView?
    {
      guard showsActions, summary.answersInline, case .approval = card.kind, !card.needsBrowser,
        phase == .pending || isFailed, values.dynamicTypeSize == .large,
        values.layoutWidth != .compact
      else { return nil }
      return DecisionApprovalSummaryRow(row: self, summary: summary, codeFont: MessageCodeFont())
        .makeView(in: values)
    }
  }
#else
  extension DecisionOptionsView {
    fileprivate static let extraButtonWidth: CGFloat = 0
    fileprivate static func optionFont(expanded: Bool, environment: NativeViewContext) -> NativeFont
    { environment.font(expanded ? .body : .subheadline) }
    fileprivate static func minimumButtonHeight(cancels: Bool, expanded: Bool) -> CGFloat { 44 }

    fileprivate func makeOptionButton() -> OptionButton {
      let button = UIButton(configuration: .gray())
      button.addTarget(self, action: #selector(choose(_:)), for: .primaryActionTriggered)
      return button
    }

    fileprivate func configure(
      _ button: OptionButton, title answer: String, identifier: String?, cancels: Bool,
      environment: NativeViewContext
    ) {
      button.isEnabled = enabled
      var title = AttributedString(answer)
      title.font = cancels ? environment.font(.callout) : font
      var configuration = cancels ? UIButton.Configuration.plain() : .gray()
      configuration.titleLineBreakMode = .byWordWrapping
      configuration.contentInsets = .init(top: 4, leading: 12, bottom: 4, trailing: 12)
      configuration.baseForegroundColor = cancels ? .secondaryLabel : .label
      configuration.attributedTitle = title
      button.configuration = configuration
      button.contentHorizontalAlignment = expanded ? (rightToLeft ? .right : .left) : .center
      button.identify(identifier)
    }
  }

  extension DecisionSummaryRow {
    fileprivate func inlineSummaryView(_ summary: DecisionSummary, in values: NativeViewContext)
      -> NativeView?
    {
      guard showsActions, summary.answersInline, case .choice(_, let options) = card.kind,
        phase == .pending || isFailed
      else { return nil }
      return DecisionChoiceSummaryRow(row: self, summary: summary, options: options)
        .makeView(in: values)
    }
  }
#endif
