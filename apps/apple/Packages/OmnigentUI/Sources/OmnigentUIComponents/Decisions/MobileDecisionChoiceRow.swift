#if os(iOS)
  import OmnigentPlatform
  import UIKit

  /// A short question and its original answer buttons, kept together when the row wraps.
  struct MobileDecisionChoiceRow: NativeControlConfiguration {
    let row: DecisionSummaryRow
    let summary: DecisionSummary
    let options: [String]

    typealias Coordinator = Void
    typealias Control = MobileDecisionChoiceView
    func makeControl(context: Context) -> MobileDecisionChoiceView { MobileDecisionChoiceView() }

    func refresh(_ view: MobileDecisionChoiceView, context: Context) {
      view.show(self, environment: context.environment)
    }

    func measure(
      _ proposal: ControlSizeLimit, control uiView: MobileDecisionChoiceView, context: Context
    )
      -> CGSize?
    {
      uiView.size(at: proposal.width)
    }
  }

  final class MobileDecisionChoiceView: UIView {
    private let lead = MobileDecisionSummaryButton()
    private let answers = DecisionOptionsView()
    private var naturalAnswers = CGSize.zero
    private var rightToLeft = false

    override init(frame: CGRect) {
      super.init(frame: frame)
      addSubview(lead)
      addSubview(answers)
      accessibilityElements = [lead, answers]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ request: MobileDecisionChoiceRow, environment: NativeViewContext) {
      let row = request.row
      rightToLeft = environment.layoutDirection == .rightToLeft
      lead.show(row, summary: request.summary, environment: environment)
      let choices = DecisionOptions(
        options: request.options, cardID: row.card.id, expanded: false, enabled: row.canRespond,
        act: row.act)
      answers.update(choices, environment: environment)
      naturalAnswers = answers.size(at: nil)
      setNeedsLayout()
    }

    private struct Frames {
      let size: CGSize
      let title: CGRect
      let options: CGRect
    }

    private func frames(at proposal: CGFloat?) -> Frames {
      let ideal = lead.sizeThatFits(
        CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
      let inset = Theme.Spacing.extraSmall
      let natural = ideal.width + 2 * inset + Theme.Spacing.medium + naturalAnswers.width
      let width = proposal.flatMap { $0.isFinite ? max(0, $0) : nil } ?? natural
      let stacked = natural > width
      let options = naturalAnswers.width <= width ? naturalAnswers : answers.size(at: width)
      let titleWidth = stacked ? width : max(0, width - options.width - Theme.Spacing.medium)
      let buttonWidth = max(0, titleWidth - 2 * inset)
      let title = lead.sizeThatFits(CGSize(width: buttonWidth, height: .greatestFiniteMagnitude))
      let height =
        stacked
        ? title.height + Theme.Spacing.small + options.height : max(title.height, options.height)
      return Frames(
        size: CGSize(width: width, height: height),
        title: CGRect(
          x: (rightToLeft ? width - titleWidth : 0) + inset,
          y: stacked ? 0 : (height - title.height) / 2,
          width: buttonWidth, height: title.height),
        options: CGRect(
          x: rightToLeft ? 0 : width - options.width,
          y: stacked ? height - options.height : (height - options.height) / 2,
          width: options.width, height: options.height))
    }

    func size(at width: CGFloat?) -> CGSize { frames(at: width).size }

    override func layoutSubviews() {
      super.layoutSubviews()
      let frames = frames(at: bounds.width)
      lead.frame = frames.title
      answers.frame = frames.options
    }
  }

  final class MobileDecisionSummaryButton: TouchPrimaryActionButton {
    private let glyph = UIImageView()
    private let title = UILabel()
    private let detail = UILabel()
    private let glyphWidth: CGFloat = 18
    private var select: (() -> Void)?
    private var rightToLeft = false
    private var sheet = false
    private var symbol: String?
    private var selectionColor = UIColor.clear
    private var pressColor = UIColor.clear

    override var isHighlighted: Bool {
      didSet { backgroundColor = isHighlighted ? pressColor : selectionColor }
    }

    override init(frame: CGRect) {
      super.init(frame: frame)
      addSubview(glyph)
      addSubview(title)
      addSubview(detail)
      glyph.contentMode = .center
      title.lineBreakMode = .byTruncatingMiddle
      detail.lineBreakMode = .byTruncatingTail
      isAccessibilityElement = true
      isPointerInteractionEnabled = true
      layer.cornerRadius = Theme.Radius.small
      layer.cornerCurve = .continuous
      addTarget(self, action: #selector(open), for: .primaryActionTriggered)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func open() { if isEnabled { select?() } }

    func show(
      _ row: DecisionSummaryRow, summary: DecisionSummary, environment: NativeViewContext,
      sheet: Bool = false, codeFont: MessageCodeFont? = nil
    ) {
      self.sheet = sheet
      let traits = UITraitCollection(
        preferredContentSizeCategory: environment.dynamicTypeSize.category)
      let size = UIFont.preferredFont(forTextStyle: .callout, compatibleWith: traits).pointSize
      let font = UIFont.systemFont(
        ofSize: size, weight: environment.legibilityWeight == .bold ? .bold : .medium)
      let state = DecisionStateGlyph(card: row.card, phase: row.phase)
      let tint = state.tint.resolve(in: environment)
      let fontChanged = title.font != font
      showTitle(
        summary, font: font, codeFont: codeFont,
        compact: environment.layoutWidth == .compact, traits: traits)
      let caption =
        sheet
        ? (summary.secondary ?? row.context)
        : summary.subtitle(context: row.context, phase: row.phase)
      if detail.text != caption { detail.text = caption }
      detail.font = .preferredFont(forTextStyle: .caption1, compatibleWith: traits)
      detail.numberOfLines = !sheet && environment.layoutWidth == .compact ? 2 : 1
      if case .failed = row.phase, !sheet {
        detail.textColor = tint
      } else {
        detail.textColor = .secondaryLabel
      }
      rightToLeft = environment.layoutDirection == .rightToLeft
      title.textAlignment = rightToLeft ? .right : .left
      detail.textAlignment = title.textAlignment
      if fontChanged || symbol != state.symbol {
        symbol = state.symbol
        glyph.image = UIImage(
          systemName: state.symbol,
          withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .semibold))
      }
      glyph.tintColor = tint
      isEnabled = environment.isEnabled
      isSelected = row.isSelected
      selectionColor =
        row.isSelected ? ThemeColor.selection.resolve(in: environment) : .clear
      pressColor = ThemeColor.hover.resolve(in: environment)
      backgroundColor = isHighlighted ? pressColor : selectionColor
      let action = row.showsActions ? "open" : "select"
      let id = "\(environment.decisionIDPrefix)decision-\(action)-\(row.card.id)"
      if id != accessibilityIdentifier { cancelTracking(with: nil) }
      accessibilityIdentifier = id
      accessibilityLabel = [summary.plain, caption].compactMap { $0 }.joined(separator: ", ")
      accessibilityHint =
        row.showsActions || sheet
        ? String(localized: "Shows the full request") : String(localized: "Selects this request")
      select = row.open
      setNeedsLayout()
    }

    private var hasCode = false

    private func showTitle(
      _ summary: DecisionSummary, font: UIFont, codeFont: MessageCodeFont?,
      compact: Bool, traits: UITraitCollection
    ) {
      if title.font != font { title.font = font }
      title.numberOfLines = sheet ? 2 : 1
      title.lineBreakMode = sheet ? .byTruncatingTail : .byTruncatingMiddle
      if let code = summary.code, let codeFont {
        let mono: UIFont
        if compact {
          let points = UIFont.preferredFont(forTextStyle: .footnote, compatibleWith: traits)
            .pointSize
          mono = .monospacedSystemFont(ofSize: points, weight: .regular)
        } else {
          mono = codeFont.font(size: 12, weight: codeFont.isHeavier ? .medium : .regular)
        }
        let text = NSMutableAttributedString(string: summary.lead + " ", attributes: [.font: font])
        text.append(NSAttributedString(string: code, attributes: [.font: mono]))
        if title.attributedText != text { title.attributedText = text }
        hasCode = true
      } else if title.text != summary.plain || hasCode {
        hasCode = false
        title.attributedText = nil
        title.text = summary.plain
      }
    }

    private var textInset: CGFloat { glyphWidth + Theme.Spacing.small }

    private func lines(width: CGFloat) -> (headline: CGSize, subtitle: CGSize) {
      let limit = CGSize(width: max(0, width - textInset), height: .greatestFiniteMagnitude)
      return (title.sizeThatFits(limit), detail.text == nil ? .zero : detail.sizeThatFits(limit))
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
      let lines = lines(width: size.width)
      let gap = detail.text == nil ? 0 : Theme.Spacing.tiny
      let height = lines.headline.height + gap + lines.subtitle.height
      return CGSize(
        width: min(size.width, ceil(max(lines.headline.width, lines.subtitle.width)) + textInset),
        height: sheet ? height : max(Theme.Control.target, ceil(height))
      )
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let sizes = lines(width: bounds.width)
      let gap = detail.text == nil ? 0 : Theme.Spacing.tiny
      let textTop = (bounds.height - sizes.headline.height - gap - sizes.subtitle.height) / 2
      let width = max(0, bounds.width - textInset)
      let textLeft = rightToLeft ? 0 : textInset
      let glyphX = rightToLeft ? bounds.width - glyphWidth : 0
      glyph.frame = CGRect(x: glyphX, y: textTop, width: glyphWidth, height: sizes.headline.height)
      title.frame = CGRect(x: textLeft, y: textTop, width: width, height: sizes.headline.height)
      detail.frame = CGRect(
        x: textLeft, y: title.frame.maxY + gap, width: width, height: sizes.subtitle.height)
    }
  }
#endif
