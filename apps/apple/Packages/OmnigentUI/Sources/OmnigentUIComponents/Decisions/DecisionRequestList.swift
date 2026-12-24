import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

#if os(macOS)
  /// AppKit decision button retaining focus and Command-Return key-equivalent routing.
  final class MacDecisionButton: MacPressButton {
    var onPress: ((MacDecisionButton) -> Void)?
    var secondary = false
    private var accent: NSColor?

    override init(frame: CGRect) {
      super.init(frame: frame)
      setButtonType(.momentaryPushIn)
      configureAccessibility(role: .button, isElement: true)
      isBordered = false
      bezelStyle = .regularSquare
      focusRingType = .exterior
      target = self
      action = #selector(press)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func identify(_ identifier: String?, title nextTitle: String) {
      guard accessibilityIdentifier() != identifier || title != nextTitle else { return }
      cancelPress()
      title = nextTitle
      setAccessibilityIdentifier(identifier)
    }

    func applyTint(_ tint: NSColor?, enabled: Bool) {
      guard tint != accent || isEnabled != enabled else { return }
      accent = tint
      isEnabled = enabled
      setNeedsRedraw()
      contentTintColor = tint == nil ? .primaryLabel : .white
    }

    override func draw(_ dirtyRect: NSRect) {
      if !secondary || isHighlighted {
        let fill = accent ?? .surfaceFill
        fill.withAlphaComponent(isEnabled ? (isHighlighted ? 0.65 : 1) : 0.25).setFill()
        let outline = NSBezierPath(
          roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7)
        outline.fill()
        if accent == nil, !secondary {
          NativeColor.separator.setStroke()
          outline.stroke()
        }
      }
      super.draw(dirtyRect)
    }

    @objc var drawnText: String { title }
    @objc private func press() { if isEnabled { onPress?(self) } }
  }
#else
  final class DecisionTouchActionButton: TouchPrimaryActionButton {
    var onPress: (() -> Void)?

    override init(frame: CGRect) {
      super.init(frame: frame)
      isPointerInteractionEnabled = true
      addTarget(self, action: #selector(press), for: .primaryActionTriggered)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
    @objc private func press() { if isEnabled { onPress?() } }
  }
#endif

/// The selected approval owns Command-Return. Sibling controls only send their own actions.
struct DecisionActionButton: NativeControlConfiguration {
  enum Size {
    case small
    case regular
    case large
  }

  let title: String
  let enabled: Bool
  let shortcut: Bool
  let identifier: String
  var size: Size = .regular
  let prominent: Bool
  var borderless = false
  var hint: String?
  let action: @MainActor () -> Void

  typealias Coordinator = Void
  #if os(macOS)
    typealias Control = MacDecisionButton
  #else
    typealias Control = DecisionTouchActionButton
  #endif

  func makeControl(context: Context) -> Control { Control(frame: .zero) }
  func refresh(_ button: Control, context: Context) {
    configure(button, environment: context.environment)
  }

  func configure(_ button: Control, environment: NativeViewContext) {
    let isEnabled = enabled && environment.isEnabled
    let help = shortcut ? "\(title) (Command-Return)" : title
    #if os(macOS)
      button.secondary = borderless
      button.onPress = { _ in action() }
      let controlSize: NSControl.ControlSize =
        size == .large ? .large : (size == .small ? .small : .regular)
      if button.controlSize != controlSize { button.controlSize = controlSize }
      button.identify(identifier, title: shortcut ? "\(title)  \u{2318}\u{21A9}" : title)
      let key = shortcut ? "\r" : ""
      if button.keyEquivalent != key {
        button.keyEquivalent = key
        button.keyEquivalentModifierMask = .command
      }
      button.applyTint(prominent ? Theme.accent.resolve(in: environment) : nil, enabled: isEnabled)
      button.configureAccessibility(label: title)
      if button.accessibilityHelp() != hint { button.setAccessibilityHelp(hint) }
      if button.toolTip != help { button.toolTip = help }
    #else
      button.onPress = action
      var config: UIButton.Configuration =
        prominent ? .filled() : (borderless ? .plain() : .bordered())
      config.title = title
      config.buttonSize = size == .large ? .large : (size == .small ? .small : .medium)
      config.baseBackgroundColor = prominent ? Theme.accent.resolve(in: environment) : nil
      button.configuration = config
      button.isEnabled = isEnabled
      button.configureAccessibility(id: identifier, label: title, help: hint ?? help)
    #endif
  }

  func measure(_ proposal: ControlSizeLimit, control button: Control, context: Context) -> CGSize? {
    let measured = button.intrinsicContentSize
    #if os(macOS)
      return CGSize(
        width: borderless ? measured.width + 8 : max(80, measured.width + 24),
        height: max(size == .large ? 32 : 24, measured.height + 6))
    #else
      return CGSize(
        width: ceil(measured.width), height: max(Theme.Control.target, ceil(measured.height)))
    #endif
  }
}

// MARK: - Summary Button & Responsive Pair Layout

#if os(macOS)
  typealias MacApprovalSummaryButton = DecisionSummaryButton
#endif

/// Clickable single-request summary button showing state glyph, headline/code, and subtitle.
final class DecisionSummaryButton: ContentButton, NativeMeasuring {
  private let glyph = NativeIcon()
  private let headline = NativeLabel("", lines: 1)
  private let detail = NativeLabel("", secondary: true, lines: 1)
  private let glyphWidth: CGFloat = 18
  private var openAction: (@MainActor () -> Void)?
  private var rtl = false
  private var sheet = false
  private var hovered = false
  private var hoverColor: NativeColor = .clear
  private var selectionColor: NativeColor?
  private var currentID: String?
  private var hasCode = false

  #if os(macOS)
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func highlight(_ flag: Bool) {
      super.highlight(flag)
      updateBackground()
    }
    override func layout() {
      super.layout()
      arrange(in: bounds)
    }
  #else
    override var isHighlighted: Bool {
      didSet { if oldValue != isHighlighted { updateBackground() } }
    }
    override func layoutSubviews() {
      super.layoutSubviews()
      arrange(in: bounds)
    }
    override func sizeThatFits(_ size: CGSize) -> CGSize { preferredSize(in: .init(size)) }
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    for child in [glyph, headline, detail] as [NativeView] {
      child.configureAccessibility(isElement: false)
      addSubview(child)
    }
    #if os(macOS)
      title = ""
      isBordered = false
      target = self
      action = #selector(activate)
    #else
      isPointerInteractionEnabled = true
      glyph.contentMode = .center
      addTarget(self, action: #selector(activate), for: .primaryActionTriggered)
    #endif
    configureAccessibility(role: .button, isElement: true)
    onHover { [weak self] inside in
      self?.hovered = inside
      self?.updateBackground()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(
    _ row: DecisionSummaryRow, summary: DecisionSummary, codeFont: MessageCodeFont? = nil,
    environment: NativeViewContext, sheet: Bool = false
  ) {
    self.sheet = sheet
    let id =
      "\(environment.decisionIDPrefix)decision-\(row.showsActions ? "open" : "select")-\(row.card.id)"
    if currentID != id {
      #if os(macOS)
        cancelPress()
      #else
        cancelTracking(with: nil)
      #endif
      currentID = id
    }
    rtl = environment.layoutDirection == .rightToLeft
    let baseSize = environment.font(.callout).pointSize
    let font = NativeFont.systemFont(
      ofSize: baseSize, weight: environment.legibilityWeight == .bold ? .bold : .medium)
    let state = DecisionStateGlyph(card: row.card, phase: row.phase)
    let tint = state.tint.resolve(in: environment)

    if headline.font != font { headline.font = font }
    headline.maximumNumberOfLines = sheet ? 2 : 1
    headline.lineBreakMode = sheet ? .byTruncatingTail : .byTruncatingMiddle
    if let code = summary.code, let codeFont {
      let mono: NativeFont =
        environment.layoutWidth == .compact
        ? .monospaced(size: environment.font(.footnote).pointSize)
        : codeFont.font(size: 12, weight: codeFont.isHeavier ? .medium : .regular)
      let text = NSMutableAttributedString(
        string: summary.lead + " ",
        attributes: [.font: font, .foregroundColor: NativeColor.primaryLabel])
      text.append(
        NSAttributedString(
          string: code, attributes: [.font: mono, .foregroundColor: NativeColor.primaryLabel]))
      if headline.attributedText != text { headline.attributedText = text }
      hasCode = true
    } else if headline.value != summary.plain || hasCode {
      hasCode = false
      headline.attributedText = nil
      headline.textColor = .primaryLabel
      headline.value = summary.plain
    }

    let caption =
      sheet
      ? (summary.secondary ?? row.context)
      : summary.subtitle(context: row.context, phase: row.phase)
    detail.value = caption ?? ""
    detail.isHidden = caption == nil
    detail.font = environment.font(.caption1)
    detail.maximumNumberOfLines = !sheet && environment.layoutWidth == .compact ? 2 : 1
    if case .failed = row.phase, !sheet {
      detail.textColor = tint
    } else {
      detail.textColor = .secondaryLabel
    }
    let alignment: NSTextAlignment = rtl ? .right : .left
    headline.align(alignment)
    detail.align(alignment)
    glyph.image = NativeImage.symbol(
      state.symbol, pointSize: baseSize, weight: .semibold, tint: tint)

    isEnabled = environment.isEnabled
    openAction = row.open
    selectionColor = row.isSelected ? ThemeColor.selection.resolve(in: environment) : nil
    hoverColor = ThemeColor.hover.resolve(in: environment)
    updateBackground()
    configureAccessibility(
      id: id, label: [summary.plain, caption].compactMap(\.self).joined(separator: ", "),
      help: row.showsActions || sheet
        ? String(localized: "Shows the full request") : String(localized: "Selects this request"),
      role: .button, isElement: !sheet, selected: row.isSelected)
    requestLayout()
  }

  private var sideInset: CGFloat {
    #if os(macOS)
      Theme.Spacing.extraSmall
    #else
      0
    #endif
  }

  private var textInset: CGFloat { sideInset + glyphWidth + Theme.Spacing.small }
  var idealSize: CGSize { preferredSize(in: .init(width: nil)) }

  func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let textLimit = limit.width.map { max(0, $0 - textInset - sideInset) }
    let first = headline.contentSizeThatFits(width: textLimit)
    let second = detail.isHidden ? .zero : detail.contentSizeThatFits(width: textLimit)
    let height = first.height + (detail.isHidden ? 0 : Theme.Spacing.tiny) + second.height
    let width = max(first.width, second.width) + textInset + sideInset
    return CGSize(
      width: min(limit.width ?? width, ceil(width)),
      height: sheet ? ceil(height) : max(Theme.Control.target, ceil(height)))
  }

  private func arrange(in rect: CGRect) {
    let width = max(0, rect.width - textInset - sideInset)
    let first = headline.contentSizeThatFits(width: width)
    let second = detail.isHidden ? .zero : detail.contentSizeThatFits(width: width)
    let gap: CGFloat = detail.isHidden ? 0 : Theme.Spacing.tiny
    let top = floor((rect.height - first.height - gap - second.height) / 2)
    let textLeft = rtl ? sideInset : textInset
    let glyphLeft = rtl ? rect.width - sideInset - glyphWidth : sideInset
    glyph.place(x: glyphLeft, y: top, width: glyphWidth, height: first.height)
    headline.place(x: textLeft, y: top, width: width, height: first.height)
    detail.place(x: textLeft, y: top + first.height + gap, width: width, height: second.height)
  }

  private func updateBackground() {
    setSurface(
      background: isEnabled && (hovered || isHighlighted) ? hoverColor : selectionColor,
      cornerRadius: Theme.Radius.small)
  }

  @objc private func activate() { if isEnabled { openAction?() } }
}

/// Lays out a summary button beside a trailing control, stacking them when space narrows.
private struct ResponsiveSummaryPair {
  let size: CGSize
  let lead: CGRect
  let trailing: CGRect

  @MainActor init(
    lead: DecisionSummaryButton, trailingWidth: CGFloat, measureTrailing: (CGFloat) -> CGSize,
    proposed: CGFloat?, rtl: Bool, origin: CGPoint = .zero
  ) {
    let gap: CGFloat = trailingWidth > 0 ? Theme.Spacing.medium : 0
    let natural = lead.idealSize.width + gap + trailingWidth
    let width = max(0, proposed.flatMap { $0.isFinite ? $0 : nil } ?? natural)
    let stacked = trailingWidth > 0 && natural > width
    let trailSize =
      trailingWidth > 0
      ? measureTrailing(min(trailingWidth, width)) : .zero
    let titleWidth = stacked ? width : max(0, width - trailSize.width - gap)
    let titleSize = lead.preferredSize(in: .init(width: titleWidth))
    let height =
      stacked
      ? titleSize.height + Theme.Spacing.small + trailSize.height
      : max(titleSize.height, trailSize.height)
    size = CGSize(width: width, height: height)
    self.lead = CGRect(
      x: origin.x + (rtl ? width - titleWidth : 0),
      y: origin.y + (stacked ? 0 : floor((height - titleSize.height) / 2)),
      width: titleWidth, height: titleSize.height)
    trailing = CGRect(
      x: origin.x + (rtl ? 0 : width - trailSize.width),
      y: origin.y + (stacked ? height - trailSize.height : floor((height - trailSize.height) / 2)),
      width: trailSize.width, height: trailSize.height)
  }
}

/// Inline approval row with summary button plus responsive Reject and Approve controls.
struct DecisionApprovalSummaryRow: NativeControlConfiguration {
  let row: DecisionSummaryRow
  let summary: DecisionSummary
  let codeFont: MessageCodeFont

  typealias Coordinator = Void
  typealias Control = DecisionApprovalSummaryView
  func makeControl(context: Context) -> Control { DecisionApprovalSummaryView(frame: .zero) }
  func refresh(_ view: Control, context: Context) {
    view.show(self, environment: context.environment)
  }
  func measure(_ proposal: ControlSizeLimit, control view: Control, context: Context) -> CGSize? {
    view.preferredSize(in: proposal)
  }
}

/// Keeps the same summary, Reject, and Approve controls in place as available width changes.
final class DecisionApprovalSummaryView: NativeLayoutView {
  private let lead = DecisionSummaryButton(frame: .zero)
  private let actionsRow = NativeWrapRow(spacing: Theme.Spacing.small, alignsTrailing: true)
  private var reject: BoundControl<DecisionActionButton>?
  private var approve: BoundControl<DecisionActionButton>?
  private var rtl = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(lead)
    addSubview(actionsRow)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(_ request: DecisionApprovalSummaryRow, environment: NativeViewContext) {
    let row = request.row
    let prefix = environment.decisionIDPrefix
    let id = row.card.id
    rtl = environment.layoutDirection == .rightToLeft
    lead.show(row, summary: request.summary, codeFont: request.codeFont, environment: environment)
    let decline = DecisionActionButton(
      title: String(localized: "Reject"), enabled: row.canRespond, shortcut: false,
      identifier: "\(prefix)approval-decline-\(id)", prominent: false
    ) { row.act(.decline) }
    let owner = environment.decisionShortcutCardID
    let accept = DecisionActionButton(
      title: String(localized: "Approve"), enabled: row.canRespond,
      shortcut: owner == id && environment.decisionShortcutIsLive,
      identifier: "\(prefix)approval-approve-\(id)", prominent: owner == nil || owner == id
    ) { row.act(.approve) }
    if let reject, let approve {
      reject.apply(decline, in: environment)
      approve.apply(accept, in: environment)
    } else {
      let declineControl = decline.makeView(in: environment)
      let acceptControl = accept.makeView(in: environment)
      reject = declineControl
      approve = acceptControl
      actionsRow.setViews([declineControl, acceptControl])
    }
    actionsRow.invalidateMeasurement()
    requestLayout()
  }

  private func pair(for width: CGFloat?) -> ResponsiveSummaryPair {
    ResponsiveSummaryPair(
      lead: lead, trailingWidth: actionsRow.preferredWidth,
      measureTrailing: { self.actionsRow.preferredSize(in: .init(width: $0)) },
      proposed: width, rtl: rtl)
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize { pair(for: limit.width).size }

  override func arrange(in rect: CGRect) {
    let layout = pair(for: rect.width)
    lead.place(in: layout.lead)
    actionsRow.place(in: layout.trailing)
  }
}

/// Short question paired with its answer buttons, wrapping cleanly when space narrows.
struct DecisionChoiceSummaryRow: NativeControlConfiguration {
  let row: DecisionSummaryRow
  let summary: DecisionSummary
  let options: [String]

  typealias Coordinator = Void
  typealias Control = DecisionChoiceSummaryView
  func makeControl(context: Context) -> Control { DecisionChoiceSummaryView(frame: .zero) }
  func refresh(_ view: Control, context: Context) {
    view.show(self, environment: context.environment)
  }
  func measure(_ proposal: ControlSizeLimit, control view: Control, context: Context) -> CGSize? {
    view.preferredSize(in: proposal)
  }
}

final class DecisionChoiceSummaryView: NativeLayoutView {
  private let lead = DecisionSummaryButton(frame: .zero)
  private let answers = DecisionOptionsView(frame: .zero)
  private var naturalAnswers = CGSize.zero
  private var rtl = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(lead)
    addSubview(answers)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(_ request: DecisionChoiceSummaryRow, environment: NativeViewContext) {
    let row = request.row
    rtl = environment.layoutDirection == .rightToLeft
    lead.show(row, summary: request.summary, environment: environment)
    answers.update(
      DecisionOptions(
        options: request.options, cardID: row.card.id, expanded: false, enabled: row.canRespond,
        act: row.act), environment: environment)
    naturalAnswers = answers.size(at: nil)
    requestLayout()
  }

  private func pair(for width: CGFloat?) -> ResponsiveSummaryPair {
    ResponsiveSummaryPair(
      lead: lead, trailingWidth: naturalAnswers.width,
      measureTrailing: { self.answers.size(at: $0) }, proposed: width, rtl: rtl)
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize { pair(for: limit.width).size }

  override func arrange(in rect: CGRect) {
    let layout = pair(for: rect.width)
    lead.place(in: layout.lead)
    answers.place(in: layout.trailing)
  }
}

// MARK: - Unified Decision Request List

/// Cross-platform selectable request list shared by the expanded dock and compact review sheet.
struct DecisionRequestList: NativeControlConfiguration {
  let rows: [DecisionSummaryRow]
  var sheet = false

  typealias Coordinator = Void
  typealias Control = DecisionRequestListView
  func makeControl(context: Context) -> Control { DecisionRequestListView(sheet: sheet) }
  func refresh(_ view: Control, context: Context) {
    view.apply(rows, environment: context.environment)
  }
  func measure(_ proposal: ControlSizeLimit, control view: Control, context: Context) -> CGSize? {
    guard !sheet, let width = proposal.width, width.isFinite else { return nil }
    return CGSize(width: width, height: view.dockHeight(at: width))
  }
}

final class DecisionRequestListView: NativeLayoutView {
  private struct RowSnapshot: Equatable {
    let card: DecisionCard
    let phase: DecisionPhase
    let context: String?
    let selected: Bool
  }

  private struct StyleKey: Equatable {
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
  private var rowsByID: [String: DecisionSummaryRow] = [:]
  private var snapshots: [String: RowSnapshot] = [:]
  private var order: [String] = []
  private var styleKey: StyleKey?
  private var environment = NativeViewContext()
  private var codeFont = MessageCodeFont()
  private let measuring = DecisionRequestRowView()
  private var heights: [String: CGFloat] = [:]
  private var measuredWidth: CGFloat?

  init(sheet: Bool) {
    self.sheet = sheet
    list = NativeListView(
      style: sheet ? .insetGrouped : .plain, scrolls: true, nestedScrolling: !sheet,
      rowHeight: .automatic(estimated: sheet ? 56 : 44))
    super.init(frame: .zero)
    list.rowHeight = .measured(estimated: sheet ? 56 : 44) { [weak self] id, width in
      self?.measuredRowHeight(id, at: width) ?? (sheet ? 56 : 44)
    }
    list.showsSeparators = sheet
    list.selectionMode = .none
    list.highlightStyle = .none
    list.allowsInnerControlFocus = true
    list.activationPolicy = sheet ? .singleClick : .none
    if !sheet {
      list.contentInsets = ContentInsets(
        top: Theme.Spacing.extraSmall, leading: 0, bottom: Theme.Spacing.extraSmall, trailing: 0)
      list.maximumHeight = 156
      #if os(iOS)
        list.tableView.contentInsetAdjustmentBehavior = .never
        list.tableView.alwaysBounceVertical = false
      #endif
    }
    list.onActivate = { [weak self] id, _ in
      if self?.environment.isEnabled == true { self?.rowsByID[id]?.open() }
    }
    list.makeRow = { _ in DecisionRequestRowView() }
    list.configureRow = { [weak self] view, id, _ in
      guard let self, let rowView = view as? DecisionRequestRowView, let row = self.rowsByID[id]
      else { return }
      rowView.show(row, sheet: self.sheet, codeFont: self.codeFont, environment: self.environment)
    }
    addSubview(list)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func apply(_ next: [DecisionSummaryRow], environment: NativeViewContext) {
    self.environment = environment
    codeFont = MessageCodeFont()
    let actions = environment.conversationActions
    let nextStyle = StyleKey(
      type: environment.dynamicTypeSize, direction: environment.layoutDirection,
      width: environment.layoutWidth, bold: environment.legibilityWeight == .bold,
      increasedContrast: environment.colorSchemeContrast == .increased,
      theme: environment.omnigentTheme, scheme: environment.colorScheme,
      enabled: environment.isEnabled,
      links: actions.openChild != nil || actions.openSession != nil,
      prefix: environment.decisionIDPrefix, code: codeFont)
    let restyle = nextStyle != styleKey
    if restyle { heights.removeAll(keepingCapacity: true) }
    styleKey = nextStyle
    #if os(iOS)
      let attribute: UISemanticContentAttribute =
        environment.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      semanticContentAttribute = attribute
      list.tableView.semanticContentAttribute = attribute
      list.tableView.backgroundColor =
        sheet && !environment.transcriptAppearance.isCLI ? .systemGroupedBackground : .clear
    #endif
    list.isEnabled = environment.isEnabled
    let ids = next.map(\.card.id)
    var changed = Set<String>()
    var nextSnapshots: [String: RowSnapshot] = [:]
    for row in next {
      let id = row.card.id
      let snapshot = RowSnapshot(
        card: row.card, phase: row.phase, context: row.context, selected: row.isSelected)
      nextSnapshots[id] = snapshot
      if restyle || snapshots[id] != snapshot {
        heights[id] = nil
        changed.insert(id)
      }
    }
    rowsByID = Dictionary(next.map { ($0.card.id, $0) }, uniquingKeysWith: { first, _ in first })
    guard ids != order || !changed.isEmpty else { return }
    snapshots = nextSnapshots
    heights = heights.filter { rowsByID[$0.key] != nil }
    order = ids
    list.apply(rows: ids)
    if !changed.isEmpty { list.invalidateRowHeights(changed) }
    invalidateMeasurement()
  }

  private func measuredRowHeight(_ id: String, at width: CGFloat) -> CGFloat {
    if measuredWidth != width {
      measuredWidth = width
      heights.removeAll(keepingCapacity: true)
    }
    if let cached = heights[id] { return cached }
    guard let row = rowsByID[id] else { return sheet ? 56 : 44 }
    measuring.show(row, sheet: sheet, codeFont: codeFont, environment: environment)
    let value = ceil(measuring.preferredSize(in: .init(width: width)).height)
    heights[id] = value
    return value
  }

  func dockHeight(at width: CGFloat) -> CGFloat {
    var total = list.contentInsets.vertical
    for id in order {
      total += measuredRowHeight(id, at: width)
      if total >= 156 { return 156 }
    }
    return total
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    if !sheet, let width = limit.width, width.isFinite {
      return CGSize(width: width, height: dockHeight(at: width))
    }
    return list.preferredSize(in: limit)
  }

  override func arrange(in rect: CGRect) { list.place(in: rect) }
}

private final class DecisionRequestRowView: NativeLayoutView {
  private let lead = DecisionSummaryButton(frame: .zero)
  private let statusLabel = NativeLabel("", secondary: true, lines: 1)
  private let spinner = NativeSpinner(size: .small, spinning: false)
  private let requesterLabel = NativeLabel("", secondary: true, lines: 1)
  private let requesterLink = ContentAction("", in: .init()) {}
  private let disclosure = NativeIcon(
    symbol: "chevron.right", pointSize: 12, tintColor: .tertiaryLabel)
  private var rtl = false
  private var sheet = false
  private var openAction: (@MainActor () -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    for child in [lead, statusLabel, spinner, requesterLabel, requesterLink, disclosure]
      as [NativeView]
    {
      addSubview(child)
      if child !== lead { child.isHidden = true }
    }
    spinner.configureAccessibility(
      label: String(localized: "Sending your response"), isElement: true)
    requesterLink.configureAccessibility(role: .link)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(
    _ row: DecisionSummaryRow, sheet: Bool, codeFont: MessageCodeFont,
    environment: NativeViewContext
  ) {
    self.sheet = sheet
    openAction = row.open
    rtl = environment.layoutDirection == .rightToLeft
    #if os(iOS)
      backgroundColor = sheet ? .secondarySystemGroupedBackground : .clear
    #endif
    let prefix = environment.decisionIDPrefix
    let summary = DecisionSummary(row.card)
    lead.show(row, summary: summary, codeFont: codeFont, environment: environment, sheet: sheet)
    disclosure.isHidden = !sheet

    let captionFont = environment.font(.caption1)
    let alignment: NSTextAlignment = rtl ? .right : .left
    for label in [statusLabel, requesterLabel] {
      label.font = captionFont
      label.align(alignment)
    }

    let resolving = !sheet && row.phase == .resolving
    spinner.isHidden = !resolving
    spinner.isSpinning = resolving
    if !sheet, case .answered(let text, _) = row.phase {
      statusLabel.value = text
      statusLabel.isHidden = false
    } else {
      statusLabel.isHidden = true
    }

    let actions = environment.conversationActions
    if !sheet && row.card.isMirrored {
      let label = DecisionRequesterLine.label(for: row.card)
      if let open = actions.openChild ?? actions.openSession {
        let targetID = row.card.targetSessionId
        requesterLabel.isHidden = true
        requesterLink.isHidden = false
        requesterLink.isEnabled = environment.isEnabled
        requesterLink.invoke = { open(targetID) }
        #if os(macOS)
          requesterLink.title = label
          requesterLink.font = captionFont
          requesterLink.alignment = alignment
          requesterLink.contentTintColor = .controlAccent
          requesterLink.cell?.lineBreakMode = .byTruncatingTail
        #else
          var config = UIButton.Configuration.plain()
          config.contentInsets = .zero
          config.titleLineBreakMode = .byTruncatingTail
          config.attributedTitle = AttributedString(
            label, attributes: AttributeContainer().font(captionFont))
          requesterLink.configuration = config
          requesterLink.contentHorizontalAlignment = rtl ? .right : .left
        #endif
        requesterLink.configureAccessibility(
          id: "\(prefix)decision-requester-\(row.card.id)", label: label, role: .link)
      } else {
        requesterLink.isHidden = true
        requesterLabel.value = label
        requesterLabel.isHidden = false
      }
    } else {
      requesterLabel.isHidden = true
      requesterLink.isHidden = true
    }

    if sheet {
      configureAccessibility(
        id: "\(prefix)decision-select-\(row.card.id)",
        label: [summary.plain, summary.secondary ?? row.context].compactMap(\.self).joined(
          separator: ", "),
        help: String(localized: "Shows the full request"), role: .button, isElement: true)
    } else {
      #if os(macOS)
        let groupElement = true
      #else
        let groupElement = false
      #endif
      configureAccessibility(
        id: "\(prefix)decision-row-\(row.card.id)", role: .group, isElement: groupElement)
    }
    requestLayout()
  }

  private var activeStatus: NativeView? {
    !spinner.isHidden ? spinner : (!statusLabel.isHidden ? statusLabel : nil)
  }

  private var activeRequester: NativeView? {
    !requesterLink.isHidden ? requesterLink : (!requesterLabel.isHidden ? requesterLabel : nil)
  }

  private func layout(for width: CGFloat, placing: Bool) -> CGFloat {
    let side = sheet ? Theme.Spacing.medium : Theme.Spacing.extraSmall
    let vertical = sheet ? Theme.Spacing.medium : Theme.Spacing.tiny
    let chevron: CGFloat = sheet ? 16 : 0
    let chevronGap: CGFloat = sheet ? Theme.Spacing.small : 0
    let available = max(0, width - side * 2 - chevron - chevronGap)
    let statusView = activeStatus
    let originX = rtl ? side + chevron + chevronGap : side
    let pair = ResponsiveSummaryPair(
      lead: lead, trailingWidth: statusView?.contentSizeThatFits().width ?? 0,
      measureTrailing: { statusView?.contentSizeThatFits(width: $0) ?? .zero },
      proposed: available, rtl: rtl, origin: CGPoint(x: originX, y: vertical))
    var bottom = max(pair.lead.maxY, pair.trailing.maxY)
    var requesterFrame = CGRect.zero
    if let requesterView = activeRequester {
      let size = requesterView.contentSizeThatFits(width: available)
      let reqWidth = min(available, size.width)
      requesterFrame = CGRect(
        x: rtl ? originX + available - reqWidth : originX, y: bottom + Theme.Spacing.tiny,
        width: reqWidth, height: size.height)
      bottom = requesterFrame.maxY
    }
    let totalHeight = ceil(bottom + vertical)
    if placing {
      lead.place(in: pair.lead)
      statusView?.place(in: pair.trailing)
      activeRequester?.place(in: requesterFrame)
      if sheet {
        disclosure.place(
          x: rtl ? side : width - side - chevron, y: floor((totalHeight - chevron) / 2),
          width: chevron, height: chevron)
      }
    }
    return totalHeight
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? max(lead.idealSize.width + Theme.Spacing.medium * 2, 200)
    return CGSize(width: width, height: layout(for: width, placing: false))
  }

  override func arrange(in rect: CGRect) { _ = layout(for: rect.width, placing: true) }

  #if os(iOS)
    override func accessibilityActivate() -> Bool {
      guard sheet else { return super.accessibilityActivate() }
      openAction?()
      return true
    }
  #endif
}
