#if os(iOS)
  import Foundation
  import OmnigentCoreFFI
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

  final class MobileDecisionRequestCell: UITableViewCell {
    private let lead = MobileDecisionSummaryButton()
    private var status: UIView?
    private var requester: UIView?
    private var openRequester: (() -> Void)?
    private var rightToLeft = false
    private var sheet = false

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      isAccessibilityElement = false
      selectionStyle = .none
      contentView.addSubview(lead)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(
      _ row: DecisionSummaryRow, sheet: Bool, font: MessageCodeFont, environment: NativeViewContext,
      requesterAction: @escaping () -> Void
    ) {
      self.sheet = sheet
      rightToLeft = environment.layoutDirection == .rightToLeft
      semanticContentAttribute = rightToLeft ? .forceRightToLeft : .forceLeftToRight
      backgroundColor = sheet ? .secondarySystemGroupedBackground : .clear
      accessoryType = sheet ? .disclosureIndicator : .none
      accessibilityIdentifier = "\(environment.decisionIDPrefix)decision-row-\(row.card.id)"
      lead.show(
        row, summary: DecisionSummary(row.card), environment: environment, sheet: sheet,
        codeFont: font)
      isAccessibilityElement = sheet
      if sheet {
        accessibilityIdentifier = lead.accessibilityIdentifier
        accessibilityLabel = lead.accessibilityLabel
        accessibilityHint = lead.accessibilityHint
        accessibilityTraits = environment.isEnabled ? [.button] : [.button, .notEnabled]
      }
      lead.isAccessibilityElement = !sheet
      let traits = UITraitCollection(
        preferredContentSizeCategory: environment.dynamicTypeSize.category)
      let caption = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traits)
      let nextStatus = sheet ? nil : statusView(for: row.phase, font: caption)
      replace(status, with: nextStatus)
      status = nextStatus
      let nextRequester = requesterView(
        for: row, environment: environment, caption: caption, requesterAction: requesterAction)
      replace(requester, with: nextRequester)
      requester = nextRequester
      accessibilityElements = sheet ? nil : [lead, status, requester].compactMap { $0 }
      setNeedsLayout()
    }

    private func requesterView(
      for row: DecisionSummaryRow, environment: NativeViewContext, caption: UIFont,
      requesterAction: @escaping () -> Void
    ) -> UIView? {
      let actions = environment.conversationActions
      let linked = actions.openChild != nil || actions.openSession != nil
      openRequester = linked && environment.isEnabled ? requesterAction : nil
      if !sheet && row.card.isMirrored {
        let label = DecisionRequesterLine.label(for: row.card)
        if linked {
          let button =
            requester as? TouchPrimaryActionButton ?? TouchPrimaryActionButton(type: .system)
          if button !== requester {
            button.addTarget(self, action: #selector(open), for: .primaryActionTriggered)
          }
          button.setTitle(label, for: .normal)
          button.titleLabel?.font = caption
          button.titleLabel?.lineBreakMode = .byTruncatingTail
          button.contentHorizontalAlignment = rightToLeft ? .right : .left
          button.accessibilityTraits.insert(.link)
          if button.accessibilityIdentifier
            != "\(environment.decisionIDPrefix)decision-requester-\(row.card.id)"
          {
            button.cancelTracking(with: nil)
          }
          button.accessibilityIdentifier =
            "\(environment.decisionIDPrefix)decision-requester-\(row.card.id)"
          button.isEnabled = environment.isEnabled
          return button
        } else {
          return labelView(requester, text: label, font: caption)
        }
      } else {
        return nil
      }
    }

    private func labelView(_ previous: UIView?, text: String, font: UIFont) -> UILabel {
      let label = previous as? UILabel ?? UILabel()
      label.font = font
      label.text = text
      label.textColor = .secondaryLabel
      label.lineBreakMode = .byTruncatingTail
      return label
    }

    private func statusView(for phase: DecisionPhase, font: UIFont) -> UIView? {
      switch phase {
      case .pending, .failed: return nil
      case .answered(let summary, _): return labelView(status, text: summary, font: font)
      case .resolving:
        let spinner = status as? UIActivityIndicatorView ?? UIActivityIndicatorView(style: .medium)
        spinner.isAccessibilityElement = true
        spinner.accessibilityLabel = String(localized: "Sending your response")
        spinner.startAnimating()
        return spinner
      }
    }

    private func replace(_ old: UIView?, with new: UIView?) {
      if old !== new {
        old?.removeFromSuperview()
        if let new { contentView.addSubview(new) }
      }
    }

    override func accessibilityActivate() -> Bool {
      sheet ? lead.accessibilityActivate() : super.accessibilityActivate()
    }

    @objc private func open() { openRequester?() }

    private struct Layout {
      var lead: CGRect
      var status: CGRect
      var requester: CGRect
      var height: CGFloat
    }

    private func layout(at width: CGFloat) -> Layout {
      let side = sheet ? directionalLayoutMargins.leading : 2 * Theme.Spacing.extraSmall
      let vertical = sheet ? Theme.Spacing.large : Theme.Spacing.tiny
      // The grouped cell already reserves trailing space for its disclosure indicator.
      let trailing = sheet ? Theme.Spacing.small : side
      let available = max(0, width - side - trailing)
      let unconstrained = CGSize(
        width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
      let statusSize = status?.sizeThatFits(unconstrained) ?? .zero
      let natural = lead.sizeThatFits(unconstrained)
      let gap = status == nil ? 0 : Theme.Spacing.medium
      let stacks = status != nil && natural.width + gap + statusSize.width > available
      let titleWidth = stacks ? available : max(0, available - gap - statusSize.width)
      let titleHeight = lead.sizeThatFits(CGSize(width: titleWidth, height: unconstrained.height))
        .height
      let lineHeight = stacks ? titleHeight : max(titleHeight, statusSize.height)
      let statusWidth = min(available, statusSize.width)
      func frame(_ leading: CGFloat, _ top: CGFloat, _ frameWidth: CGFloat, _ frameHeight: CGFloat)
        -> CGRect
      {
        CGRect(
          x: rightToLeft ? trailing + available - leading - frameWidth : side + leading,
          y: vertical + top,
          width: frameWidth, height: frameHeight)
      }
      let title = frame(0, (lineHeight - titleHeight) / 2, titleWidth, titleHeight)
      let state = frame(
        available - statusWidth,
        stacks ? lineHeight + Theme.Spacing.small : (lineHeight - statusSize.height) / 2,
        statusWidth, statusSize.height)
      let beforeRequester = max(title.maxY, state.maxY)
      let linkSize =
        requester?.sizeThatFits(CGSize(width: available, height: unconstrained.height)) ?? .zero
      let linkTop = beforeRequester + (requester == nil ? 0 : Theme.Spacing.tiny)
      let link = frame(0, linkTop - vertical, min(available, linkSize.width), linkSize.height)
      return Layout(lead: title, status: state, requester: link, height: link.maxY + vertical)
    }

    func height(at width: CGFloat) -> CGFloat { layout(at: width).height }

    override func systemLayoutSizeFitting(
      _ targetSize: CGSize, withHorizontalFittingPriority horizontal: UILayoutPriority,
      verticalFittingPriority vertical: UILayoutPriority
    ) -> CGSize {
      guard sheet, horizontal == .required else {
        return super.systemLayoutSizeFitting(
          targetSize, withHorizontalFittingPriority: horizontal, verticalFittingPriority: vertical)
      }
      // UIKit lays out the system disclosure accessory and grouped margins at the proposed width.
      bounds.size.width = targetSize.width
      super.layoutSubviews()
      return CGSize(width: targetSize.width, height: height(at: contentView.bounds.width))
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let frames = layout(at: contentView.bounds.width)
      lead.frame = frames.lead
      status?.frame = frames.status
      requester?.frame = frames.requester
    }
  }

  /// The phone sheet and the expanded dock use the same ordered decisions and selection action.
  struct MobileDecisionRequestList: NativeControlConfiguration {
    let cards: [DecisionCard]
    let model: DecisionDockModel
    let selected: String?
    let sheet: Bool
    let select: (String) -> Void
    private let codeFont = MessageCodeFont()

    init(
      cards: [DecisionCard], model: DecisionDockModel, selected: String?, sheet: Bool,
      select: @escaping (String) -> Void
    ) {
      self.cards = cards
      self.model = model
      self.selected = selected
      self.sheet = sheet
      self.select = select
    }

    typealias Coordinator = Void
    typealias Control = MobileDecisionRequestTable
    func makeControl(context: Context) -> MobileDecisionRequestTable {
      MobileDecisionRequestTable(sheet: sheet)
    }

    func refresh(_ view: MobileDecisionRequestTable, context: Context) {
      let rows = cards.map { card in
        MobileDecisionRequestTable.Row(
          card: card, phase: model.state.phase(of: card),
          context: sheet || !card.isMirrored ? model.context(for: card) : nil,
          selected: !sheet && selected == card.id)
      }
      view.apply(rows, font: codeFont, environment: context.environment, select: select)
    }

    func measure(
      _ proposal: ControlSizeLimit, control uiView: MobileDecisionRequestTable, context: Context
    ) -> CGSize? {
      guard !sheet, let width = proposal.width, width.isFinite else { return nil }
      return CGSize(width: width, height: uiView.dockHeight(at: width))
    }
  }

  final class MobileDecisionRequestTable: NativeLayoutView {
    struct Row: Equatable {
      let card: DecisionCard
      let phase: DecisionPhase
      let context: String?
      let selected: Bool
    }

    private struct Style: Equatable {
      let type: InterfaceTextSize
      let direction: InterfaceDirection
      let width: LayoutWidth
      let bold: Bool
      let increasedContrast: Bool
      let theme: OmnigentTheme
      let scheme: InterfaceScheme
      let enabled: Bool
      let links: Bool
      let prefix: String
      let code: MessageCodeFont
    }

    let list: NativeListView<Int, String>
    private let sheet: Bool
    private var rows: [String: Row] = [:]
    private var order: [String] = []
    private var rowStyle: Style?
    private var environment = NativeViewContext()
    private var select: ((String) -> Void)?
    private let measuring = MobileDecisionRequestCell()
    private var heights: [String: CGFloat] = [:]
    private var measuredWidth: CGFloat?

    init(sheet: Bool) {
      self.sheet = sheet
      list = NativeListView(
        style: sheet ? .insetGrouped : .plain, scrolls: true, rowHeight: .automatic(estimated: 52))
      super.init(frame: .zero)
      if sheet {
        list.showsSeparators = true
      } else {
        list.rowHeight = .measured(estimated: 52) { [weak self] id, width in
          self?.dockRowHeight(id, at: width) ?? 52
        }
        list.contentInsets = ContentInsets(
          top: Theme.Spacing.extraSmall, leading: 0, bottom: Theme.Spacing.extraSmall, trailing: 0)
        list.showsSeparators = false
        list.tableView.contentInsetAdjustmentBehavior = .never
        list.tableView.alwaysBounceVertical = false
      }
      list.selectionMode = .none
      list.highlightStyle = .none
      list.activationPolicy = .singleClick
      list.onActivate = { [weak self] id, _ in self?.choose(id) }
      list.makeUIKitCell = { _, key in
        MobileDecisionRequestCell(style: .default, reuseIdentifier: key)
      }
      list.configureUIKitCell = { [weak self] cell, id, _ in
        if let cell = cell as? MobileDecisionRequestCell { self?.configure(cell, id: id) }
      }
      addSubview(list)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func scrollToRow(
      at indexPath: IndexPath, at scrollPosition: UITableView.ScrollPosition, animated: Bool
    ) {
      list.tableView.scrollToRow(at: indexPath, at: scrollPosition, animated: animated)
    }

    func apply(
      _ next: [Row], font: MessageCodeFont, environment: NativeViewContext,
      select: @escaping (String) -> Void
    ) {
      self.environment = environment
      self.select = select
      let actions = environment.conversationActions
      let nextStyle = Style(
        type: environment.dynamicTypeSize, direction: environment.layoutDirection,
        width: environment.layoutWidth, bold: environment.legibilityWeight == .bold,
        increasedContrast: environment.colorSchemeContrast == .increased,
        theme: environment.omnigentTheme, scheme: environment.colorScheme,
        enabled: environment.isEnabled,
        links: actions.openChild != nil || actions.openSession != nil,
        prefix: environment.decisionIDPrefix,
        code: font)
      let restyle = nextStyle != rowStyle
      if restyle { heights.removeAll(keepingCapacity: true) }
      rowStyle = nextStyle
      let attribute: UISemanticContentAttribute =
        nextStyle.direction == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      semanticContentAttribute = attribute
      list.tableView.semanticContentAttribute = attribute
      list.tableView.backgroundColor =
        sheet && !environment.transcriptAppearance.isCLI ? .systemGroupedBackground : .clear
      list.isEnabled = environment.isEnabled
      let ids = next.map(\.card.id)
      let changed = next.compactMap { row -> String? in
        let id = row.card.id
        guard let previous = rows[id], restyle || previous != row else { return nil }
        heights[id] = nil
        return id
      }
      guard ids != order || !changed.isEmpty else { return }
      rows = Dictionary(uniqueKeysWithValues: next.map { ($0.card.id, $0) })
      heights = heights.filter { rows[$0.key] != nil }
      order = ids
      list.apply(rows: ids)
      if !changed.isEmpty { list.invalidateRowHeights(Set(changed)) }
      invalidateMeasurement()
    }

    private func configure(_ cell: MobileDecisionRequestCell, id: String) {
      guard let item = rows[id], let style = rowStyle else { return }
      let row = DecisionSummaryRow(
        card: item.card, phase: item.phase, context: item.context, canRespond: false,
        showsActions: false, isSelected: item.selected, act: { _ in },
        open: { [weak self] in self?.choose(id) })
      cell.show(row, sheet: sheet, font: style.code, environment: environment) { [weak self] in
        guard let self, let card = rows[id]?.card else { return }
        let actions = self.environment.conversationActions
        (actions.openChild ?? actions.openSession)?(card.targetSessionId)
      }
    }

    private func choose(_ id: String) {
      if environment.isEnabled, rows[id] != nil { select?(id) }
    }

    private func height(_ id: String, at width: CGFloat) -> CGFloat {
      if measuredWidth != width {
        measuredWidth = width
        heights.removeAll(keepingCapacity: true)
      }
      if let cached = heights[id] { return cached }
      configure(measuring, id: id)
      let value = measuring.height(at: width)
      heights[id] = value
      return value
    }

    func dockHeight(at width: CGFloat) -> CGFloat {
      var total = list.contentInsets.vertical
      for id in order {
        total += dockRowHeight(id, at: width)
        if total >= 156 { return 156 }
      }
      return total
    }

    private func dockRowHeight(_ id: String, at width: CGFloat) -> CGFloat {
      height(id, at: width) + (id == order.last ? 0 : Theme.Spacing.tiny)
    }

    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      if !sheet, let width = limit.width, width.isFinite {
        return CGSize(width: width, height: dockHeight(at: width))
      }
      return list.preferredSize(in: limit)
    }
  }
#endif
