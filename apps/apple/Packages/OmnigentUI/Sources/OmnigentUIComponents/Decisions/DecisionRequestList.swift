import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
  private typealias OptionButton = MacDecisionButton
#else
  import UIKit
  private typealias OptionButton = UIButton
#endif

struct DecisionActionButton: NativeControlConfiguration {
  enum Size {
    case small, regular, large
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
  func makeControl(context: Context) -> Control { Control(frame: .zero) }
  func refresh(_ button: Control, context: Context) {
    configure(button, environment: context.environment)
  }
}
final class DecisionSummaryButton: InteractiveRowButton {
  fileprivate let glyph = NativeIcon()
  private let headline = NativeLabel("", lines: 1)
  private let detail = NativeLabel("", secondary: true, lines: 1)
  private let glyphWidth: CGFloat = 18
  private var (rtl, sheet) = (false, false)
  private var hoverColor: NativeColor = .clear
  private var (selectionColor, currentID): (NativeColor?, String?) = (nil, nil)
  private var hasCode = false
  override init(frame: CGRect) {
    super.init(frame: frame)
    for child: NativeView in [glyph, headline, detail] {
      child.configureAccessibility(isElement: false)
      addSubview(child)
    }
    configurePlatformSummary()
  }
  func show(
    _ row: DecisionSummaryRow, summary: DecisionSummary, codeFont: MessageCodeFont? = nil,
    environment: NativeViewContext, sheet: Bool = false
  ) {
    self.sheet = sheet
    let id =
      "\(environment.decisionIDPrefix)decision-\(row.showsActions ? "open" : "select")-\(row.card.id)"
    if currentID != id {
      cancelButtonTracking()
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
      (hasCode, headline.attributedText, headline.textColor, headline.value) = (
        false, nil, .primaryLabel, summary.plain
      )
    }
    let caption =
      sheet
      ? (summary.secondary ?? row.context)
      : summary.subtitle(context: row.context, phase: row.phase)
    let detailColor: NativeColor =
      if case .failed = row.phase, !sheet { tint } else { .secondaryLabel }
    (detail.value, detail.isHidden, detail.font, detail.maximumNumberOfLines, detail.textColor) = (
      caption ?? "", caption == nil, environment.font(.caption1),
      !sheet && environment.layoutWidth == .compact ? 2 : 1, detailColor
    )
    let alignment: NSTextAlignment = rtl ? .right : .left
    headline.align(alignment)
    detail.align(alignment)
    glyph.image = .symbol(state.symbol, pointSize: baseSize, weight: .semibold, tint: tint)
    (isEnabled, onPress, selectionColor, hoverColor) = (
      environment.isEnabled, row.open,
      row.isSelected ? ThemeColor.selection.resolve(in: environment) : nil,
      ThemeColor.hover.resolve(in: environment)
    )
    updateHighlight()
    configureAccessibility(
      id: id, label: [summary.plain, caption].compactMap(\.self).joined(separator: ", "),
      help: row.showsActions || sheet
        ? String(localized: "Shows the full request") : String(localized: "Selects this request"),
      role: .button, isElement: !sheet, selected: row.isSelected)
    requestLayout()
  }
  private var textInset: CGFloat { Self.sideInset + glyphWidth + Theme.Spacing.small }
  var idealSize: CGSize { preferredSize(in: .init(width: nil)) }
  private func measureLines(_ textWidth: CGFloat?) -> (CGSize, CGSize, CGFloat) {
    let first = headline.contentSizeThatFits(width: textWidth)
    let second = detail.isHidden ? .zero : detail.contentSizeThatFits(width: textWidth)
    return (first, second, detail.isHidden ? 0 : Theme.Spacing.tiny)
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let (first, second, gap) = measureLines(
      limit.width.map { max(0, $0 - textInset - Self.sideInset) })
    let width = max(first.width, second.width) + textInset + Self.sideInset
    let height = first.height + gap + second.height
    return CGSize(
      width: min(limit.width ?? width, ceil(width)),
      height: sheet ? ceil(height) : max(Theme.Control.target, ceil(height)))
  }
  override func arrange(in rect: CGRect) {
    let width = max(0, rect.width - textInset - Self.sideInset)
    let (first, second, gap) = measureLines(width)
    let top = floor((rect.height - first.height - gap - second.height) / 2)
    let textLeft = rtl ? Self.sideInset : textInset
    glyph.place(
      x: rtl ? rect.width - Self.sideInset - glyphWidth : Self.sideInset, y: top, width: glyphWidth,
      height: first.height)
    headline.place(x: textLeft, y: top, width: width, height: first.height)
    detail.place(x: textLeft, y: top + first.height + gap, width: width, height: second.height)
  }
  override func updateHighlight() {
    setSurface(
      background: isEnabled && (isHovered || isHighlighted) ? hoverColor : selectionColor,
      cornerRadius: Theme.Radius.small)
  }
}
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
    let trailSize = trailingWidth > 0 ? measureTrailing(min(trailingWidth, width)) : .zero
    let titleWidth = stacked ? width : max(0, width - trailSize.width - gap)
    let titleSize = lead.preferredSize(in: .init(width: titleWidth))
    let height =
      stacked
      ? titleSize.height + Theme.Spacing.small + trailSize.height
      : max(titleSize.height, trailSize.height)
    size = CGSize(width: width, height: height)
    self.lead = CGRect(
      x: origin.x + (rtl ? width - titleWidth : 0),
      y: origin.y + (stacked ? 0 : floor((height - titleSize.height) / 2)), width: titleWidth,
      height: titleSize.height)
    trailing = CGRect(
      x: origin.x + (rtl ? 0 : width - trailSize.width),
      y: origin.y + (stacked ? height - trailSize.height : floor((height - trailSize.height) / 2)),
      width: trailSize.width, height: trailSize.height)
  }
}
class DecisionSummaryPairView<Trailing: NativeView>: NativeLayoutView {
  let lead = DecisionSummaryButton(frame: .zero)
  let trailing: Trailing
  var rtl = false
  init(trailing: Trailing) {
    self.trailing = trailing
    super.init(frame: .zero)
    addSubviews([lead, trailing])
  }
  var naturalTrailingWidth: CGFloat { 0 }
  func measureTrailing(width: CGFloat) -> CGSize { .zero }
  private func pair(for width: CGFloat?) -> ResponsiveSummaryPair {
    ResponsiveSummaryPair(
      lead: lead, trailingWidth: naturalTrailingWidth,
      measureTrailing: { self.measureTrailing(width: $0) }, proposed: width, rtl: rtl)
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize { pair(for: limit.width).size }
  override func arrange(in rect: CGRect) {
    let layout = pair(for: rect.width)
    lead.place(in: layout.lead)
    trailing.place(in: layout.trailing)
  }
}
struct DecisionApprovalSummaryRow: NativeControlConfiguration {
  let row: DecisionSummaryRow
  let summary: DecisionSummary
  let codeFont: MessageCodeFont
  typealias Coordinator = Void
  typealias Control = DecisionApprovalSummaryView
  func makeControl(context: Context) -> Control { Control(frame: .zero) }
  func refresh(_ view: Control, context: Context) {
    view.show(self, environment: context.environment)
  }
  func measure(_ proposal: ControlSizeLimit, control view: Control, context: Context) -> CGSize? {
    view.preferredSize(in: proposal)
  }
}
final class DecisionApprovalSummaryView: DecisionSummaryPairView<NativeWrapRow> {
  private var reject: BoundControl<DecisionActionButton>?
  private var approve: BoundControl<DecisionActionButton>?
  init(frame: CGRect) {
    super.init(trailing: NativeWrapRow(spacing: Theme.Spacing.small, alignsTrailing: true))
  }
  override var naturalTrailingWidth: CGFloat { trailing.preferredWidth }
  override func measureTrailing(width: CGFloat) -> CGSize {
    trailing.preferredSize(in: .init(width: width))
  }
  func show(_ request: DecisionApprovalSummaryRow, environment: NativeViewContext) {
    let (row, prefix) = (request.row, environment.decisionIDPrefix)
    let (id, owner) = (row.card.id, environment.decisionShortcutCardID)
    rtl = environment.layoutDirection == .rightToLeft
    lead.show(row, summary: request.summary, codeFont: request.codeFont, environment: environment)
    let decline = DecisionActionButton(
      title: String(localized: "Reject"), enabled: row.canRespond, shortcut: false,
      identifier: "\(prefix)approval-decline-\(id)", prominent: false
    ) { row.act(.decline) }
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
      (reject, approve) = (declineControl, acceptControl)
      trailing.setViews([declineControl, acceptControl])
    }
    trailing.invalidateMeasurement()
    requestLayout()
  }
}
struct DecisionChoiceSummaryRow: NativeControlConfiguration {
  let row: DecisionSummaryRow
  let summary: DecisionSummary
  let options: [String]
  typealias Coordinator = Void
  typealias Control = DecisionChoiceSummaryView
  func makeControl(context: Context) -> Control { Control(frame: .zero) }
  func refresh(_ view: Control, context: Context) {
    view.show(self, environment: context.environment)
  }
  func measure(_ proposal: ControlSizeLimit, control view: Control, context: Context) -> CGSize? {
    view.preferredSize(in: proposal)
  }
}
final class DecisionChoiceSummaryView: DecisionSummaryPairView<DecisionOptionsView> {
  private var naturalAnswers = CGSize.zero
  init(frame: CGRect) { super.init(trailing: DecisionOptionsView(frame: .zero)) }
  override var naturalTrailingWidth: CGFloat { naturalAnswers.width }
  override func measureTrailing(width: CGFloat) -> CGSize { trailing.size(at: width) }
  func show(_ request: DecisionChoiceSummaryRow, environment: NativeViewContext) {
    let row = request.row
    rtl = environment.layoutDirection == .rightToLeft
    lead.show(row, summary: request.summary, environment: environment)
    trailing.update(
      DecisionOptions(
        options: request.options, cardID: row.card.id, expanded: false, enabled: row.canRespond,
        act: row.act), environment: environment)
    naturalAnswers = trailing.size(at: nil)
    requestLayout()
  }
}
struct DecisionRequestList: NativeControlConfiguration {
  let rows: [DecisionSummaryRow]
  var sheet = false
  typealias Coordinator = Void
  typealias Control = DecisionRequestListView
  func makeControl(context: Context) -> Control { Control(sheet: sheet) }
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
  fileprivate let sheet: Bool
  private var rowsByID: [String: DecisionSummaryRow] = [:]
  private var snapshots: [String: RowSnapshot] = [:]
  private var order: [String] = []
  private var styleKey: StyleKey?
  private var (environment, codeFont) = (NativeViewContext(), MessageCodeFont())
  private let measuring = DecisionRequestRowView()
  private var heights: [String: CGFloat] = [:]
  private var measuredWidth: CGFloat?
  init(sheet: Bool) {
    self.sheet = sheet
    let estimated: CGFloat = sheet ? 56 : 44
    list = NativeListView(
      style: sheet ? .insetGrouped : .plain, scrolls: true, nestedScrolling: !sheet,
      rowHeight: .automatic(estimated: estimated))
    super.init(frame: .zero)
    list.rowHeight = .measured(estimated: estimated) { [weak self] id, width in
      self?.measuredRowHeight(id, at: width) ?? estimated
    }
    (list.showsSeparators, list.selectionMode, list.highlightStyle) = (sheet, .none, .none)
    (list.allowsInnerControlFocus, list.activationPolicy) = (true, sheet ? .singleClick : .none)
    if !sheet {
      list.contentInsets = ContentInsets(horizontal: 0, vertical: Theme.Spacing.extraSmall)
      list.maximumHeight = 156
      configureInlineListPlatform()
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
    (self.environment, codeFont) = (environment, MessageCodeFont())
    let actions = environment.conversationActions
    let nextStyle = StyleKey(
      type: environment.dynamicTypeSize, direction: environment.layoutDirection,
      width: environment.layoutWidth, bold: environment.legibilityWeight == .bold,
      increasedContrast: environment.colorSchemeContrast == .increased,
      theme: environment.omnigentTheme, scheme: environment.colorScheme,
      enabled: environment.isEnabled, links: actions.openChild != nil || actions.openSession != nil,
      prefix: environment.decisionIDPrefix, code: codeFont)
    let restyle = nextStyle != styleKey
    if restyle { heights.removeAll(keepingCapacity: true) }
    styleKey = nextStyle
    applyListAppearance(environment)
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
    (snapshots, heights, order) = (nextSnapshots, heights.filter { rowsByID[$0.key] != nil }, ids)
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
}
private final class DecisionRequestRowView: NativeLayoutView {
  private let lead = DecisionSummaryButton(frame: .zero)
  private let statusLabel = NativeLabel("", secondary: true, lines: 1)
  private let spinner = NativeSpinner(size: .small, spinning: false)
  private let requesterLabel = NativeLabel("", secondary: true, lines: 1)
  private let requesterLink = ContentAction("", in: .init()) {}
  private let disclosure = NativeIcon(
    symbol: "chevron.right", pointSize: 12, tintColor: .tertiaryLabel)
  private var (rtl, sheet) = (false, false)
  private var openAction: (@MainActor () -> Void)?
  override init(frame: CGRect) {
    super.init(frame: frame)
    for child: NativeView in [
      lead, statusLabel, spinner, requesterLabel, requesterLink, disclosure,
    ] {
      addSubview(child)
      if child !== lead { child.isHidden = true }
    }
    spinner.configureAccessibility(
      label: String(localized: "Sending your response"), isElement: true)
    requesterLink.configureAccessibility(role: .link)
  }
  func show(
    _ row: DecisionSummaryRow, sheet: Bool, codeFont: MessageCodeFont,
    environment: NativeViewContext
  ) {
    (self.sheet, openAction, rtl) = (sheet, row.open, environment.layoutDirection == .rightToLeft)
    applyRowSurface(sheet: sheet)
    let (prefix, summary) = (environment.decisionIDPrefix, DecisionSummary(row.card))
    lead.show(row, summary: summary, codeFont: codeFont, environment: environment, sheet: sheet)
    disclosure.isHidden = !sheet
    let (captionFont, alignment): (NativeFont, NSTextAlignment) = (
      environment.font(.caption1), rtl ? .right : .left
    )
    for label in [statusLabel, requesterLabel] {
      label.font = captionFont
      label.align(alignment)
    }
    let resolving = !sheet && row.phase == .resolving
    (spinner.isHidden, spinner.isSpinning) = (!resolving, resolving)
    if !sheet, case .answered(let text, _) = row.phase {
      (statusLabel.value, statusLabel.isHidden) = (text, false)
    } else {
      statusLabel.isHidden = true
    }
    let actions = environment.conversationActions
    if !sheet && row.card.isMirrored {
      let label = decisionRequesterLabel(for: row.card)
      if let open = actions.openChild ?? actions.openSession {
        let targetID = row.card.targetSessionId
        (requesterLabel.isHidden, requesterLink.isHidden, requesterLink.isEnabled) = (
          true, false, environment.isEnabled
        )
        requesterLink.invoke = { open(targetID) }
        requesterLink.applyLinkStyle(
          title: label, font: captionFont, color: .controlAccent, rtl: rtl)
        requesterLink.configureAccessibility(
          id: "\(prefix)decision-requester-\(row.card.id)", label: label, role: .link)
      } else {
        (requesterLink.isHidden, requesterLabel.value, requesterLabel.isHidden) = (
          true, label, false
        )
      }
    } else {
      (requesterLabel.isHidden, requesterLink.isHidden) = (true, true)
    }
    if sheet {
      configureAccessibility(
        id: "\(prefix)decision-select-\(row.card.id)",
        label: [summary.plain, summary.secondary ?? row.context].compactMap(\.self)
          .joined(separator: ", "),
        help: String(localized: "Shows the full request"), role: .button, isElement: true)
    } else {
      configureAccessibility(
        id: "\(prefix)decision-row-\(row.card.id)", role: .group, isElement: Self.rowGroupIsElement)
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
    let (chevron, chevronGap): (CGFloat, CGFloat) = sheet ? (16, Theme.Spacing.small) : (0, 0)
    let available = max(0, width - side * 2 - chevron - chevronGap)
    let statusView = activeStatus
    let originX = rtl ? side + chevron + chevronGap : side
    let pair = ResponsiveSummaryPair(
      lead: lead, trailingWidth: statusView?.contentSizeThatFits().width ?? 0,
      measureTrailing: { statusView?.contentSizeThatFits(width: $0) ?? .zero }, proposed: available,
      rtl: rtl, origin: CGPoint(x: originX, y: vertical))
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
struct DecisionOptions: NativeControlConfiguration {
  let options: [String]
  let cardID: String
  let expanded: Bool
  let enabled: Bool
  let act: (DecisionResponse) -> Void
  typealias Coordinator = Void
  typealias Control = DecisionOptionsView
  func makeControl(context: Context) -> Control { Control(frame: .zero) }
  func refresh(_ view: Control, context: Context) {
    view.update(self, environment: context.environment)
  }
  func measure(_ proposal: ControlSizeLimit, control view: Control, context: Context) -> CGSize? {
    view.size(at: proposal.width)
  }
}
final class DecisionOptionsView: NativeLayoutView {
  private var (buttons, answers): ([OptionButton], [String]) = ([], [])
  private var prefix = ""
  private var cancelID: String?
  private var titles: [String] = []
  fileprivate var (expanded, rightToLeft) = (false, false)
  fileprivate var font = PlatformFont.systemFont(ofSize: 13)
  private var act: ((DecisionResponse) -> Void)?
  fileprivate var enabled = true
  private var layoutCache: (width: CGFloat?, frames: [CGRect], size: CGSize)?
  func update(_ request: DecisionOptions, environment: NativeViewContext) {
    act = request.act
    let (expanded, enabled, options) = (
      request.expanded, request.enabled && environment.isEnabled, request.options
    )
    let id = "\(environment.decisionIDPrefix)decision-option-\(request.cardID)-"
    let cancelID =
      expanded ? "\(environment.decisionIDPrefix)decision-cancel-\(request.cardID)" : nil
    let nextFont = Self.optionFont(expanded: expanded, environment: environment)
    let rtl = environment.layoutDirection == .rightToLeft
    guard
      answers != options || id != prefix || self.cancelID != cancelID || self.expanded != expanded
        || self.enabled != enabled || rightToLeft != rtl || nextFont != font
    else { return }
    (answers, prefix, self.cancelID, self.expanded, self.enabled, rightToLeft, font) = (
      options, id, cancelID, expanded, enabled, rtl, nextFont
    )
    titles = options + (cancelID != nil ? [String(localized: "Cancel")] : [])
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
  private func layout(at proposedWidth: CGFloat?) -> (
    width: CGFloat?, frames: [CGRect], size: CGSize
  ) {
    let spacing = Theme.Spacing.small
    let limit = proposedWidth.flatMap { $0.isFinite ? max(0, $0) : nil }
    if let layoutCache, layoutCache.width == limit { return layoutCache }
    var frames: [CGRect] = []
    var (leading, top, height, widest): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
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
        (leading, top, height) = (0, top + height + spacing, 0)
      }
      frames.append(CGRect(x: leading, y: top, width: width, height: buttonHeight))
      (widest, leading, height) = (
        max(widest, leading + width), leading + width + spacing, max(height, buttonHeight)
      )
    }
    let result = (limit, frames, CGSize(width: widest, height: top + height))
    layoutCache = result
    return result
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize { size(at: limit.width) }
  override func arrange(in rect: CGRect) {
    for (button, frame) in zip(buttons, layout(at: rect.width).frames) {
      var placed = frame
      if rightToLeft { placed.origin.x = rect.width - placed.maxX }
      button.place(in: placed)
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
  fileprivate var isFailed: Bool { if case .failed = phase { true } else { false } }
  func makeView(in values: NativeViewContext) -> NativeView {
    let summary = DecisionSummary(card)
    let row = inlineSummaryView(summary, in: values) ?? adaptiveRow(summary, in: values)
    let stack = NativeStack(spacing: Theme.Spacing.tiny, views: [row])
    if card.isMirrored { stack.append(decisionRequesterLine(card, in: values)) }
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
    let label = NativeLabel(summary.lead, font: Theme.Typography.label, lines: 1)
    label.lineBreakMode = .byTruncatingMiddle
    if let code = summary.code {
      let text = NSMutableAttributedString(
        string: summary.lead + " ", attributes: [.font: Theme.Typography.label])
      text.append(
        NSAttributedString(string: code, attributes: [.font: DecisionCode.font(values.layoutWidth)])
      )
      label.attributedText = text
    }
    let titles = NativeStack(spacing: Theme.Spacing.tiny, views: [label])
    let subtitle = summary.subtitle(context: context, phase: phase)
    if let subtitle {
      titles.append(
        contentLabel(
          subtitle, font: values.font(.caption1),
          color: isFailed ? Theme.failure.resolve(in: values) : .secondaryText,
          lines: values.layoutWidth == .compact ? 2 : 1))
    }
    row.append(titles, share: 1)
    let target = PressableContent(
      row, label: [summary.plain, subtitle].compactMap(\.self).joined(separator: ", "), in: values,
      action: open)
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
        return decisionBrowserHandoff(card: card, canRespond: canRespond, act: act, in: values)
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
}
#if os(macOS)
  typealias MacApprovalSummaryButton = DecisionSummaryButton
  final class MacDecisionButton: MacPressButton {
    var onPress: ((MacDecisionButton) -> Void)?
    var secondary = false
    private var accent: NSColor?
    override init(frame: CGRect) {
      super.init(frame: frame)
      setButtonType(.momentaryPushIn)
      configureAccessibility(role: .button, isElement: true)
      (isBordered, bezelStyle, focusRingType) = (false, .regularSquare, .exterior)
      (target, action) = (self, #selector(press))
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
      (accent, isEnabled, contentTintColor) = (tint, enabled, tint == nil ? .primaryLabel : .white)
      setNeedsRedraw()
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
  extension DecisionActionButton {
    typealias Control = MacDecisionButton
    func configure(_ button: Control, environment: NativeViewContext) {
      let help = shortcut ? "\(title) (Command-Return)" : title
      (button.secondary, button.onPress) = (borderless, { _ in action() })
      let controlSize: NSControl.ControlSize =
        size == .large ? .large : (size == .small ? .small : .regular)
      if button.controlSize != controlSize { button.controlSize = controlSize }
      button.identify(identifier, title: shortcut ? "\(title)  \u{2318}\u{21A9}" : title)
      let key = shortcut ? "\r" : ""
      if button.keyEquivalent != key {
        (button.keyEquivalent, button.keyEquivalentModifierMask) = (key, .command)
      }
      button.applyTint(
        prominent ? Theme.accent.resolve(in: environment) : nil,
        enabled: enabled && environment.isEnabled)
      button.configureAccessibility(label: title)
      if button.accessibilityHelp() != hint { button.setAccessibilityHelp(hint) }
      if button.toolTip != help { button.toolTip = help }
    }
    func measure(_ proposal: ControlSizeLimit, control button: Control, context: Context) -> CGSize?
    {
      let measured = button.intrinsicContentSize
      return CGSize(
        width: borderless ? measured.width + 8 : max(80, measured.width + 24),
        height: max(size == .large ? 32 : 24, measured.height + 6))
    }
  }
  extension DecisionSummaryButton {
    fileprivate static let sideInset = Theme.Spacing.extraSmall
    fileprivate func configurePlatformSummary() {}
  }
  extension DecisionRequestListView {
    fileprivate func configureInlineListPlatform() {}
    fileprivate func applyListAppearance(_ environment: NativeViewContext) {}
  }
  extension DecisionRequestRowView {
    fileprivate static let rowGroupIsElement = true
    fileprivate func applyRowSurface(sheet: Bool) {}
  }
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
      (button.contentTintColor, button.controlSize, button.font, button.alignment) = (
        cancels ? .secondaryLabelColor : .labelColor, expanded ? .large : .regular,
        cancels ? .preferredFont(forTextStyle: .callout) : font,
        expanded ? (rightToLeft ? .right : .left) : .center
      )
      button.identify(identifier, title: answer)
      button.configureAccessibility(label: answer)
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
  extension DecisionActionButton {
    typealias Control = DecisionTouchActionButton
    func configure(_ button: Control, environment: NativeViewContext) {
      let help = shortcut ? "\(title) (Command-Return)" : title
      button.onPress = action
      var config: UIButton.Configuration =
        prominent ? .filled() : (borderless ? .plain() : .bordered())
      config.title = title
      config.buttonSize = size == .large ? .large : (size == .small ? .small : .medium)
      config.baseBackgroundColor = prominent ? Theme.accent.resolve(in: environment) : nil
      (button.configuration, button.isEnabled) = (config, enabled && environment.isEnabled)
      button.configureAccessibility(id: identifier, label: title, help: hint ?? help)
    }
    func measure(_ proposal: ControlSizeLimit, control button: Control, context: Context) -> CGSize?
    {
      let measured = button.intrinsicContentSize
      return CGSize(
        width: ceil(measured.width), height: max(Theme.Control.target, ceil(measured.height)))
    }
  }
  extension DecisionSummaryButton {
    fileprivate static let sideInset: CGFloat = 0
    fileprivate func configurePlatformSummary() {
      (isPointerInteractionEnabled, glyph.contentMode) = (true, .center)
    }
  }
  extension DecisionRequestListView {
    fileprivate func configureInlineListPlatform() {
      list.tableView.contentInsetAdjustmentBehavior = .never
      list.tableView.alwaysBounceVertical = false
    }
    fileprivate func applyListAppearance(_ environment: NativeViewContext) {
      let attribute: UISemanticContentAttribute =
        environment.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      (semanticContentAttribute, list.tableView.semanticContentAttribute) = (attribute, attribute)
      list.tableView.backgroundColor =
        sheet && !environment.transcriptAppearance.isCLI ? .systemGroupedBackground : .clear
    }
  }
  extension DecisionRequestRowView {
    fileprivate static let rowGroupIsElement = false
    fileprivate func applyRowSurface(sheet: Bool) {
      backgroundColor = sheet ? .secondarySystemGroupedBackground : .clear
    }
  }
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
      (button.configuration, button.contentHorizontalAlignment) = (
        configuration, expanded ? (rightToLeft ? .right : .left) : .center
      )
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
