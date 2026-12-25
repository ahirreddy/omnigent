import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentWorkspaceUI

#if os(macOS)
  import AppKit
  typealias MacInboxExpandedCell = InboxExpandedCell
#else
  import UIKit
#endif
struct InboxRow {
  let item: InboxItem
  let now: Date?
  let actions: InboxActions
  let isSelected: Bool
  let select: () -> Void
  @NativeValue var isExpanded: Bool
  @NativeValue var reply: String
  var requestedReply: NativeValue<String?> = .constant(nil)
  var reviewingDecision = false
  func toggle() {
    select()
    isExpanded.toggle()
    if isExpanded, item.kind == .suggestion, item.isUnread { actions.markRead?(item) }
  }
  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = InboxSingleRow(frame: .zero)
    view.show(self, in: context)
    return view
  }
  struct ReplyNotice {
    let text: String
    let identifier: String
    let failed: Bool
  }
  var showsReplyEditor: Bool { item.reply != .sent && item.canReply && actions.reply != nil }
  var fullReplyText: String? { item.reply == .sent ? nil : item.fullText }
  var replyNotice: ReplyNotice? {
    switch item.reply {
    case .sent:
      ReplyNotice(
        text: String(localized: "Reply sent. The agent\u{2019}s answer will show up here."),
        identifier: "inbox-reply-sent-\(item.id)", failed: false)
    case .failed(let message) where showsReplyEditor:
      ReplyNotice(text: message, identifier: "inbox-reply-error-\(item.id)", failed: true)
    default: nil
    }
  }
  func editDraft(_ text: String) {
    guard showsReplyEditor, item.reply != .sending, reply != text else { return }
    reply = text
    if case .failed = item.reply { actions.editReply?(item) }
  }
  func canSend(_ text: String) -> Bool {
    showsReplyEditor && item.reply != .sending && !text.trimmed.isEmpty
  }
  func submitDraft(_ text: String) { if canSend(text) { actions.reply?(item, text) } }
}
private final class InboxSingleRow: NativeSlot {
  private let observation = NativeObservation()
  func show(_ row: InboxRow, in context: NativeViewContext) {
    let state = InboxViewState(items: [row.item], now: row.now)
    let commandReturn = StoredPreference(
      ComposerPreferences.submitWithCommandReturnKey, default: false,
      store: context.settingsDefaults)
    observation.observe { [weak self] in
      let feed = InboxFeed(
        groups: [.init(title: "", items: state.items)],
        selection: row.isSelected ? row.item.id : nil,
        expanded: row.isExpanded ? [row.item.id] : [], now: row.now, actions: row.actions,
        paging: .init(state: state, actions: row.actions, filter: .all, hasItems: true),
        row: { _ in row }, commandReturnSends: commandReturn.value)
      self?.mount(feed, in: context)
    }
  }
}
extension InboxItem {
  private var tileSpec: (symbol: String, tone: ThemeColor) {
    switch kind {
    case .approval, .question: ("hand.raised", Theme.warning)
    case .comment: ("text.bubble", isError ? Theme.failure : Theme.secondary)
    case .unread:
      (
        isError ? "exclamationmark.circle" : "checkmark.circle",
        isError ? Theme.failure : Theme.secondary
      )
    case .suggestion: ("lightbulb", isError ? Theme.failure : Theme.secondary)
    case .automationFailure: ("exclamationmark.triangle", Theme.failure)
    }
  }
  var tileSymbol: String { tileSpec.symbol }
  var tileTone: ThemeColor { tileSpec.tone }
  var hasReplyDetail: Bool {
    kind == .unread && decision == nil && comment == nil && suggestion == nil
      && automationFailure == nil
  }
}
struct InboxSummary: Equatable {
  let kind: String
  let headline: String
  let source: String
  let execution: String
  let age: String
  let pinned: Bool
  let unread: Bool
  let unresolved: Bool
  init(_ item: InboxItem, now: Date) {
    if item.isUnresolved {
      kind = "Needs you"
    } else if let suggestion = item.suggestion {
      kind = suggestion.kindLabel
    } else if !item.isUnread {
      kind = "Read"
    } else if item.kind == .unread {
      kind = item.isError ? "Error" : "Done"
    } else {
      kind = item.kind.title
    }
    let (preview, fallback) = (item.preview.trimmed, item.decision?.title ?? "")
    headline = preview.isEmpty ? (fallback.isEmpty ? item.kind.title : fallback) : preview
    source = [item.sessionTitle, item.agentName].filter { !$0.isEmpty }.joined(separator: " · ")
    execution = item.executionContext
    if item.isUnresolved, let since = item.waitingSince {
      age = "Waiting \(RelativeTime.short(since, now: now))"
    } else if item.kind == .suggestion || item.kind == .automationFailure {
      age = RelativeTime.short(item.date, now: now)
    } else {
      age = "Last activity \(RelativeTime.short(item.date, now: now))"
    }
    (pinned, unread, unresolved) = (item.isPinned, item.isUnread, item.isUnresolved)
  }
  var lines: [String] {
    [kind, pinned ? "Pinned" : "", unread ? "Unread" : "", age, headline, source, execution].filter
    { !$0.isEmpty }
  }
}
struct InboxSummaryStyle: Equatable {
  let caption: PlatformFont
  let kind: PlatformFont
  let body: PlatformFont
  let headline: PlatformFont
  let primary: PlatformColor
  let secondary: PlatformColor
  let attention: PlatformColor
  let unread: PlatformColor
  let rtl: Bool
  init(_ environment: NativeViewContext) {
    (body, caption) = (environment.font(.callout), environment.font(.caption1))
    (headline, kind) = (
      .systemFont(ofSize: body.pointSize, weight: .medium),
      .systemFont(ofSize: caption.pointSize, weight: .semibold)
    )
    (primary, secondary, attention, unread, rtl) = (
      ThemeColor.primary.resolve(in: environment), Theme.secondary.resolve(in: environment),
      Theme.brandAccent.resolve(in: environment), Theme.unread.resolve(in: environment),
      environment.layoutDirection == .rightToLeft
    )
  }
  func text(_ value: String, font: PlatformFont, color: PlatformColor) -> NSAttributedString {
    let paragraph = NSMutableParagraphStyle()
    (paragraph.alignment, paragraph.baseWritingDirection, paragraph.lineBreakMode) = (
      rtl ? .right : .left, rtl ? .rightToLeft : .leftToRight, .byWordWrapping
    )
    return NSAttributedString(
      string: value, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
  }
  func markers(_ summary: InboxSummary) -> NSAttributedString {
    let result = NSMutableAttributedString(
      attributedString: text(
        summary.kind, font: kind, color: summary.unresolved ? attention : secondary))
    if summary.pinned {
      result.append(text("  ", font: caption, color: secondary))
      let attachment = NSTextAttachment()
      attachment.image = .symbol("pin.fill", pointSize: caption.pointSize, tint: secondary)
      attachment.bounds = CGRect(x: 0, y: 0, width: caption.capHeight, height: caption.capHeight)
      result.append(NSAttributedString(attachment: attachment))
      result.append(text(" Pinned", font: caption, color: secondary))
    }
    if summary.unread {
      result.append(text("  ● ", font: caption, color: unread))
      result.append(text("Unread", font: caption, color: secondary))
    }
    return result
  }
}
final class InboxSummaryFace: NativeLayoutView {
  private(set) var summary: InboxSummary?
  private var style: InboxSummaryStyle?
  private var markers = NSAttributedString(string: "")
  private var age = NSAttributedString(string: "")
  private var (lines, measuredWidth): ([NSAttributedString], CGFloat?) = ([], nil)
  private var (measuredSize, frames): (CGSize, [CGRect]) = (.zero, [])
  override init(frame: CGRect) {
    super.init(frame: frame)
    hitTestBehavior = .ignoreAll
    setTransparentForRedraw()
  }
  #if os(macOS)
    @objc var drawnText: String { summary?.lines.joined(separator: "\n") ?? "" }
  #endif
  @discardableResult func update(_ summary: InboxSummary, environment: NativeViewContext) -> Bool {
    let style = InboxSummaryStyle(environment)
    guard self.summary != summary || self.style != style else { return false }
    (self.summary, self.style, markers, age) = (
      summary, style, style.markers(summary),
      style.text(summary.age, font: style.caption, color: style.secondary)
    )
    lines = [style.text(summary.headline, font: style.headline, color: style.primary)]
    if !summary.source.isEmpty {
      lines.append(style.text(summary.source, font: style.body, color: style.secondary))
    }
    if !summary.execution.isEmpty {
      lines.append(style.text(summary.execution, font: style.caption, color: style.secondary))
    }
    measuredWidth = nil
    setNeedsRedraw()
    return true
  }
  func size(for proposedWidth: CGFloat?) -> CGSize {
    let idealWidth = ceil(
      max(
        markers.size().width + age.size().width + Theme.Spacing.small,
        lines.map { $0.size().width }.max() ?? 0))
    let width = max(1, proposedWidth.flatMap { $0.isFinite ? $0 : nil } ?? idealWidth)
    guard width != measuredWidth else { return measuredSize }
    let (gap, rtl) = (Theme.Spacing.extraSmall, style?.rtl == true)
    let (markerWidth, ageWidth) = (ceil(markers.size().width), ceil(age.size().width))
    let sameLine = markerWidth + Theme.Spacing.small + ageWidth <= width
    let markerSize = measured(markers, width: sameLine ? markerWidth : width)
    let ageSize = measured(age, width: min(width, ageWidth))
    let ageY = sameLine ? 0 : markerSize.height + gap
    frames = [
      CGRect(
        x: rtl ? width - markerSize.width : 0, y: 0, width: markerSize.width,
        height: markerSize.height),
      CGRect(
        x: rtl ? 0 : width - ageSize.width, y: ageY, width: ageSize.width, height: ageSize.height),
    ]
    var rowBottom = max(markerSize.height, ageY + ageSize.height)
    for line in lines {
      rowBottom += gap
      let size = measured(line, width: width)
      frames.append(CGRect(x: 0, y: rowBottom, width: width, height: size.height))
      rowBottom += size.height
    }
    (measuredWidth, measuredSize) = (width, CGSize(width: width, height: ceil(rowBottom)))
    return measuredSize
  }
  private func measured(_ text: NSAttributedString, width: CGFloat) -> CGSize {
    let rect = text.boundingRect(
      with: CGSize(width: max(width, 1), height: .greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
    return CGSize(width: width, height: ceil(rect.height))
  }
  override func draw(_ rect: CGRect) {
    _ = size(for: bounds.width)
    for (text, frame) in zip([markers, age] + lines, frames) where frame.intersects(rect) {
      text.draw(with: frame, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
    }
  }
}
func inboxFeedBanners(
  state: InboxViewState, actions: InboxActions, filter: InboxFilter, in ctx: NativeViewContext
) -> NativeView? {
  let (banners, tint) = (vCol(Theme.Spacing.small, []), Theme.failure.resolve(in: ctx))
  func banner(
    _ message: String, retry: String = "Retry", action: (@MainActor () -> Void)? = nil, id: String
  ) {
    let row = NativeStack.iconRow(
      contentIcon("exclamationmark.triangle", color: tint),
      contentLabel(message, font: ctx.font(.callout), color: tint),
      trailing: [action.map { ContentAction(retry, in: ctx, action: $0) }],
      spacing: Theme.Spacing.small, alignment: .fill)
    banners.append(row.named(id))
  }
  if state.failedSessionCount > 0 {
    banner(
      "Couldn’t load inbox items from \(state.failedSessionCount) \(state.failedSessionCount == 1 ? "session." : "sessions.")",
      action: actions.retry, id: "inbox-load-error")
  }
  if state.suggestionWriteFailed {
    banner(
      "Couldn’t save your response to this suggestion. Try again.",
      id: "inbox-suggestion-write-error")
  }
  if filter == .advisor, state.advisorSettingsFailed {
    banner(
      "Couldn’t load Omni Advisor settings, so its suggestions are not shown.",
      retry: "Retry settings", action: actions.retryAdvisorSettings,
      id: "inbox-advisor-settings-error")
  }
  if state.suggestionsFailed {
    banner(
      "Couldn’t load suggestions.", retry: "Retry suggestions", action: actions.retrySuggestions,
      id: "inbox-suggestions-error")
  }
  if state.automationsFailed, filter != .awaiting {
    banner(
      "Couldn’t load automation failures.", retry: "Retry automations",
      action: actions.retryAutomations, id: "inbox-automations-error")
  }
  return banners.subviews.isEmpty ? nil : banners
}
struct InboxFeedPaging {
  enum Page: CaseIterable { case sessions, suggestions, automations }
  struct Command {
    let id: String
    let title: String
    let load: (@MainActor () -> Void)?
    init(_ id: String, _ title: String, loading: Bool, load: @escaping @MainActor () -> Void) {
      (self.id, self.title, self.load) = (
        id, loading ? String(localized: "Loading…") : title, loading ? nil : load
      )
    }
  }
  static let checkingTitle = String(localized: "Checking remaining sessions…")
  let checking: Bool
  private(set) var commands: [Page: Command] = [:]
  var isEmpty: Bool { !checking && commands.isEmpty }
  init(state: InboxViewState, actions: InboxActions, filter: InboxFilter, hasItems: Bool) {
    checking = state.isAssembling && hasItems
    if state.hasMoreSessions, let load = actions.loadMoreSessions {
      commands[.sessions] = Command(
        "inbox-load-more", String(localized: "Load more sessions"),
        loading: state.isLoadingMoreSessions, load: load)
    }
    guard filter != .awaiting else { return }
    if state.hasMoreSuggestions, let load = actions.loadMoreSuggestions {
      commands[.suggestions] = Command(
        "inbox-load-more-suggestions", String(localized: "Load more suggestions"),
        loading: state.isLoadingMoreSuggestions, load: load)
    }
    if state.hasMoreAutomations, let load = actions.loadMoreAutomations {
      commands[.automations] = Command(
        "inbox-check-more-automations", String(localized: "Check more automations"),
        loading: state.isLoadingMoreAutomations, load: load)
    }
  }
}
final class InboxPagingCell: InboxAutoSizedRow {
  private let spinner = NativeSpinner(size: .small, spinning: false)
  private let caption = NativeLabel(InboxFeedPaging.checkingTitle, secondary: true, lines: 0)
  private let status = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
  private let buttons = InboxFeedPaging.Page.allCases.map {
    (page: $0, button: NativeButton("", role: .standard))
  }
  private let column = NativeStack(
    spacing: Theme.Spacing.small,
    insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small),
    alignment: .start)
  private var paging: InboxFeedPaging?
  override init(frame: CGRect) {
    super.init(frame: frame)
    identify("inbox-paging")
    spinner.configureAccessibility(isElement: false)
    caption.font = .preferredFont(forTextStyle: .callout)
    caption.identify("inbox-checking")
    status.append(spinner)
    status.append(caption, share: 1)
    status.isHidden = true
    column.append(status)
    for (page, button) in buttons {
      button.isHidden = true
      button.onPress = { [weak self] in self?.paging?.commands[page]?.load?() }
      column.append(button)
    }
    content = column
  }
  func show(_ next: InboxFeedPaging, environment: NativeViewContext, width: CGFloat = 0) {
    let previous = paging
    paging = next
    var needsMeasure = previous?.checking != next.checking
    caption.font = environment.font(.callout)
    if previous?.checking != next.checking {
      (status.isHidden, spinner.isSpinning) = (!next.checking, next.checking)
    }
    for (page, button) in buttons {
      let command = next.commands[page]
      button.isEnabled = environment.isEnabled && command?.load != nil
      if let previous, previous.commands[page]?.title == command?.title { continue }
      needsMeasure = true
      button.isHidden = command == nil
      button.identify(command?.id)
      button.setTitle(command?.title ?? "")
      #if os(iOS)
        if var config = button.configuration {
          config.baseForegroundColor = Theme.accent.resolve(in: environment)
          button.configuration = config
        }
      #endif
    }
    column.invalidateMeasurement()
    updateWidth(width)
    if needsMeasure { notifyHeightChanged() }
    requestLayout()
  }
}
final class InboxExpandedCell: InboxAutoSizedRow {
  private let detail = InboxExpandedContent(frame: .zero)
  override init(frame: CGRect) {
    super.init(frame: frame)
    content = detail
  }
  func show(_ row: InboxRow, environment: NativeViewContext, width: CGFloat) {
    identify("inbox-detail-\(row.item.id)")
    detail.sizeDidChange = nil
    detail.show(row, in: environment.setting(\.presentationAnchor, self))
    updateWidth(width)
    detail.sizeDidChange = { [weak self] in self?.notifyHeightChanged() }
    requestLayout()
  }
}
private final class InboxExpandedContent: NativeSlot {
  private let (body, commands) = (NativeSlot(), InboxDetailCommands(frame: .zero))
  private let column = NativeStack(
    spacing: Theme.Spacing.small,
    insets: platformValue(
      mac: .init(
        leading: Theme.Spacing.medium, bottom: Theme.Spacing.small, trailing: Theme.Spacing.medium),
      ios: .init(horizontal: 16, vertical: Theme.Spacing.small)))
  private var (current, rendered): (InboxRow?, DecisionInputs?) = (nil, nil)
  private var interactionEnabled = true
  private struct DecisionInputs: Equatable {
    let id: String
    let decision: DecisionCard
    let phase: DecisionPhase
    let readOnly: Bool
    let reviewing: Bool
    let shortcut: Bool
    let name: String
    let enabled: Bool
    let responds: Bool
    let validates: Bool
    let opensSessions: Bool
    let style: InboxSummaryStyle
  }
  override init(frame frameRect: CGRect) {
    super.init(frame: frameRect)
    column.setViews([body, commands])
    content = column
    attachContextMenu { [weak self] in
      guard let self, let row = current else { return [] }
      return InboxItemAction.menuItems(
        for: row.item, actions: row.actions, enabled: interactionEnabled
      ) { [weak self] option in
        guard let latest = self?.current, latest.item.id == row.item.id else { return }
        option.perform(on: latest.item, actions: latest.actions)
      }
    }
  }
  func show(_ row: InboxRow, in context: NativeViewContext) {
    let item = row.item
    (current, interactionEnabled) = (row, context.isEnabled)
    if let decision = item.decision {
      showDecision(decision, row: row, in: context)
    } else {
      (rendered, body.content) = (nil, detail(item, actions: row.actions, in: context))
    }
    if item.suggestion == nil && item.automationFailure == nil {
      commands.show(row, enabled: context.isEnabled)
    } else {
      commands.isHidden = true
    }
    invalidateMeasurement()
  }
  private func showDecision(_ card: DecisionCard, row: InboxRow, in context: NativeViewContext) {
    let item = row.item
    let name = [item.agentName, item.sessionTitle].filter { !$0.isEmpty }.joined(separator: " · ")
    let shortcut = row.isSelected && item.approvesDirectly
    let key = DecisionInputs(
      id: item.id, decision: card, phase: item.phase, readOnly: item.isReadOnly,
      reviewing: row.reviewingDecision, shortcut: shortcut, name: name, enabled: context.isEnabled,
      responds: row.actions.respond != nil, validates: row.actions.validateForm != nil,
      opensSessions: row.actions.openTaggedSession != nil, style: InboxSummaryStyle(context))
    guard rendered != key else { return }
    let respond: ((DecisionResponse) -> Void)? =
      row.actions.respond != nil
      ? { [weak self] response in
        guard let row = self?.current, row.item.decision == card else { return }
        row.actions.respond?(card, response)
      } : nil
    let validate: (([String: ElicitationValue]) -> DecisionFormProblem?)? =
      row.actions.validateForm != nil
      ? { [weak self] in self?.current?.actions.validateForm?(card, $0) } : nil
    let model = DecisionCardView(
      card: card, phase: item.phase, isReadOnly: item.isReadOnly, style: .compact, context: name,
      respond: respond, validate: validate, draft: nil, initiallyExpanded: row.reviewingDecision)
    var values = context.decisionApproveShortcut(shortcut ? card.id : nil)
    values.decisionIDPrefix = "inbox-"
    var conversation = ConversationActions()
    if row.actions.openTaggedSession != nil {
      conversation.openSession = { [weak self] in self?.current?.actions.openTaggedSession?($0) }
    }
    values.conversationActions = conversation
    if let existing = body.content, rendered?.id == item.id, rendered?.decision.id == card.id {
      model.update(existing, in: values)
    } else {
      body.content = model.makeView(in: values)
    }
    rendered = key
  }
  private func detail(_ item: InboxItem, actions: InboxActions, in ctx: NativeViewContext)
    -> NativeView?
  {
    if item.isUnresolved {
      return ctx.muted(
        "Open the session to review this request. Details are not available yet.", style: .callout)
    }
    if let comment = item.comment {
      var rows: [NativeView] = [
        ctx.muted("\(comment.author) commented on \(comment.path)", style: .callout)
      ]
      if let anchor = comment.anchor {
        rows.append(
          contentLabel(anchor.trimmed, font: Theme.codeFont, color: .secondaryText, lines: 1))
      }
      rows.append(contentLabel(comment.body, font: ctx.font(.body), selectable: true))
      return vCol(Theme.Spacing.extraSmall, rows).named("inbox-comment-\(item.id)")
    }
    if let suggestion = item.suggestion {
      return suggestionDetail(item: item, suggestion: suggestion, actions: actions, in: ctx)
    }
    if let failure = item.automationFailure {
      var rows: [NativeView] = [
        contentLabel(failure.name, font: ctx.font(.body, weight: .semibold)),
        ctx.muted(failure.reason, style: .callout),
      ]
      var items: [NativeView] = []
      if let open = actions.openAutomation {
        let button = ContentAction("Open automation", symbol: "arrow.up.forward.app", in: ctx) {
          open(item)
        }
        button.applyProminentChrome(primary: true, in: ctx)
        items.append(button.named("inbox-open-automation-\(item.id)"))
      }
      if let markRead = actions.markRead {
        let button = ContentAction("Mark as read", symbol: "envelope.open", in: ctx) {
          markRead(item)
        }
        button.applyProminentChrome(primary: false, in: ctx)
        items.append(button.named("inbox-mark-read-\(item.id)"))
      }
      if !items.isEmpty { rows.append(NativeWrapRow(spacing: Theme.Spacing.small, views: items)) }
      return vCol(Theme.Spacing.small, rows).named("inbox-automation-failure-\(item.id)")
    }
    return nil
  }
  private func suggestionDetail(
    item: InboxItem, suggestion: InboxSuggestion, actions: InboxActions, in ctx: NativeViewContext
  ) -> NativeView {
    var rows: [NativeView] =
      [
        contentLabel(suggestion.title, font: ctx.font(.body, weight: .semibold)),
        MarkdownView(suggestion.body).makeView(in: ctx),
      ] + suggestion.charts.map { inboxChartView($0, in: ctx) }
    if !suggestion.links.isEmpty {
      rows.append(
        contentLabel("Source", font: ctx.font(.caption1, weight: .medium), color: .secondaryText))
      rows += suggestion.links.map { link in
        let button = ContentAction(link.title, in: ctx) { actions.openLink?(link) }
        button.isEnabled = ctx.isEnabled && actions.openLink != nil
        return button.named("inbox-suggestion-link-\(link.id)")
      }
    }
    if !suggestion.isAdvisor {
      let title = suggestion.sourceTitle
      let link = ContentAction(title, in: ctx) { actions.openSource?(item) }
      link.isEnabled = ctx.isEnabled && actions.openSource != nil
      link.identify("inbox-suggestion-source-\(item.id)")
      var items: [NativeView] = [ctx.muted("Posted from", style: .callout), link]
      if !item.agentName.isEmpty, item.agentName != title {
        items.append(ctx.muted("· \(item.agentName)", style: .callout))
      }
      rows.append(NativeWrapRow(spacing: Theme.Spacing.small, views: items))
    }
    var items: [NativeView] = []
    if let dismiss = actions.dismissSuggestion {
      let menu = contentMenu("Dismiss", symbol: "chevron.down", iconOnly: false, in: ctx) {
        suggestion.dismissChoices.map { choice in
          .action(.init(title: choice.title) { dismiss(item, choice) })
        }
      }
      items.append(menu.named("inbox-suggestion-dismiss-\(item.id)"))
    }
    if let take = actions.takeSuggestionAction {
      for (index, label) in suggestion.actions.enumerated() {
        let button = ContentAction(label, in: ctx) { take(item, index) }
        button.applyProminentChrome(primary: index == 0, in: ctx)
        items.append(button.named("inbox-suggestion-action-\(item.id)-\(index)"))
      }
    }
    if !items.isEmpty { rows.append(NativeWrapRow(spacing: Theme.Spacing.small, views: items)) }
    return vCol(Theme.Spacing.medium, rows).named("inbox-suggestion-\(item.id)")
  }
}
private func inboxChartView(_ chart: InboxChart, in ctx: NativeViewContext) -> NativeView {
  let column = vCol(
    Theme.Spacing.small, [contentLabel(chart.title, font: ctx.font(.callout, weight: .medium))])
  column.append(InboxChartPlot(chart: chart, context: ctx), fixed: 192)
  if let source = chart.source {
    let label = "Source: \(source)"
    column.append(
      chart.sourceURL.map { url in ContentAction(label, in: ctx) { ctx.openURL(url) } }
        ?? ctx.muted(label))
  }
  return column.named("inbox-chart")
}
private nonisolated func formatInboxChartValue(_ value: Double, unit: String?) -> String {
  let text: String
  if value.rounded() == value, abs(value) < 1e15 {
    text = String(Int64(value))
  } else {
    let hundredths = (value * 100).rounded() / 100
    text =
      hundredths.rounded() == hundredths && abs(hundredths) < 1e15
      ? String(Int64(hundredths)) : "\(hundredths)"
  }
  guard let unit, !unit.isEmpty else { return text }
  return unit == "%" ? "\(text)%" : "\(text) \(unit)"
}
private final class InboxChartPlot: NativeLayoutView {
  private struct Point {
    let index: Int
    let value: Double
    let start: Double
    var end: Double { start + value }
  }
  private let chart: InboxChart
  private let series: [[Point]]
  private let lower: Double
  private let upper: Double
  private let font: NativeFont
  private let colors: [NativeColor]
  private let muted = NativeColor.secondaryText
  init(chart: InboxChart, context: NativeViewContext) {
    self.chart = chart
    var positive = [Double](repeating: 0, count: chart.labels.count)
    var negative = positive
    var (high, low) = (0.0, 0.0)
    series = chart.series.map { data in
      data.values.prefix(chart.labels.count).enumerated().compactMap { index, value in
        guard let value, value.isFinite else { return nil }
        let point = Point(
          index: index, value: value, start: value >= 0 ? positive[index] : negative[index])
        guard point.end.isFinite else { return nil }
        if chart.isBar {
          if value >= 0 { positive[index] = point.end } else { negative[index] = point.end }
        }
        (high, low) = (max(high, point.end), min(low, point.end))
        return point
      }
    }
    (lower, upper, font) = (low, high > low ? high : low + 1, context.font(.caption2))
    colors = [
      context.controlAccent, .systemOrange, .systemTeal, .systemPink, .systemGreen, .systemPurple,
    ]
    super.init(frame: .zero)
    let values = series.enumerated().map { index, points in
      ([chart.series[index].name]
        + points.map {
          "\(chart.labels[$0.index]) \(formatInboxChartValue($0.value, unit: chart.unit))"
        }).joined(separator: ", ")
    }.joined(separator: ". ")
    setTransparentForRedraw()
    configureAccessibility(label: chart.title, value: values, role: .image, isElement: true)
  }
  private func label(_ text: String, color: NativeColor? = nil) -> NSAttributedString {
    NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color ?? muted])
  }
  override func draw(_ rect: CGRect) {
    guard let drawing = currentGraphicsContext, !chart.labels.isEmpty else { return }
    let ticks = (0...4).map {
      label(formatInboxChartValue(lower + Double($0) * (upper - lower) / 4, unit: chart.unit))
    }
    let axis = min(bounds.width / 3, ticks.map { ceil($0.size().width) }.max() ?? 0)
    let line = font.lineHeight + 5
    let top = chart.markers.isEmpty ? line / 2 : line
    let bottom = chart.series.count > 1 ? 2 * line : line
    let plot = CGRect(
      x: 0, y: top, width: bounds.width - axis - 8, height: bounds.height - top - bottom)
    guard plot.width > 0, plot.height > 0 else { return }
    let step = plot.width / CGFloat(chart.labels.count)
    if let band = chart.highlight {
      let start = step * CGFloat(max(0, band.lowerBound))
      let end = step * CGFloat(min(chart.labels.count - 1, band.upperBound) + 1)
      drawing.setFillColor(colors[0].applyingOpacity(0.12).cgColor)
      drawing.fill(CGRect(x: start, y: top, width: max(0, end - start), height: plot.height))
    }
    drawTicks(ticks, in: plot, step: step, drawing: drawing)
    for index in series.indices { drawSeries(index, in: plot, step: step, drawing: drawing) }
    drawMarkers(in: plot, step: step, drawing: drawing)
    if chart.series.count > 1 {
      let width = bounds.width / CGFloat(chart.series.count)
      for (index, item) in chart.series.enumerated() {
        label("● \(item.name)", color: colors[index % colors.count]).draw(
          in: CGRect(x: CGFloat(index) * width, y: bounds.maxY - line, width: width, height: line))
      }
    }
  }
  private func drawTicks(
    _ ticks: [NSAttributedString], in plot: CGRect, step: CGFloat, drawing: CGContext
  ) {
    drawing.setLineWidth(0.5)
    drawing.setLineDash(phase: 0, lengths: [3, 3])
    drawing.setStrokeColor(muted.applyingOpacity(0.45).cgColor)
    for (index, text) in ticks.enumerated() {
      let lineY = plot.maxY - CGFloat(index) * plot.height / 4
      drawing.move(to: CGPoint(x: 0, y: lineY))
      drawing.addLine(to: CGPoint(x: plot.maxX, y: lineY))
      drawing.strokePath()
      text.draw(at: CGPoint(x: plot.maxX + 6, y: lineY - text.size().height / 2))
    }
    drawing.setLineDash(phase: 0, lengths: [])
    var next: CGFloat = 0
    for (index, value) in chart.labels.enumerated() {
      let text = label(value)
      let left = min(
        max(0, (CGFloat(index) + 0.5) * step - text.size().width / 2), plot.maxX - text.size().width
      )
      if left >= next {
        text.draw(at: CGPoint(x: left, y: plot.maxY + 2))
        next = left + text.size().width + 6
      }
    }
  }
  private func drawSeries(_ index: Int, in plot: CGRect, step: CGFloat, drawing: CGContext) {
    let (color, heavy) = (colors[index % colors.count], chart.series[index].emphasis)
    drawing.setFillColor(color.applyingOpacity(heavy || chart.series.count == 1 ? 1 : 0.6).cgColor)
    drawing.setStrokeColor(color.cgColor)
    drawing.setLineWidth(heavy ? 3 : 1.5)
    var previous: CGPoint?
    func pos(_ value: Double) -> CGFloat {
      plot.maxY - plot.height * (value - lower) / (upper - lower)
    }
    for point in series[index] {
      let (center, end) = ((CGFloat(point.index) + 0.5) * step, pos(point.end))
      if chart.isBar {
        let start = pos(point.start)
        drawing.fill(
          CGRect(
            x: center - step * 0.36, y: min(start, end), width: 0.72 * step,
            height: abs(start - end)))
      } else {
        let next = CGPoint(x: center, y: end)
        if let previous {
          let mid = (previous.x + center) / 2
          drawing.addCurve(
            to: next, control1: CGPoint(x: mid, y: previous.y), control2: CGPoint(x: mid, y: end))
        } else {
          drawing.move(to: next)
        }
        previous = next
        if series[index].count == 1 {
          drawing.fillEllipse(in: CGRect(x: center - 2, y: end - 2, width: 4, height: 4))
        }
      }
    }
    drawing.strokePath()
  }
  private func drawMarkers(in plot: CGRect, step: CGFloat, drawing: CGContext) {
    drawing.setLineDash(phase: 0, lengths: [4, 3])
    drawing.setLineWidth(1)
    drawing.setStrokeColor(muted.cgColor)
    for (index, title) in chart.markers.sorted(by: { $0.key < $1.key })
    where chart.labels.indices.contains(index) {
      let center = (CGFloat(index) + 0.5) * step
      drawing.move(to: CGPoint(x: center, y: plot.minY))
      drawing.addLine(to: CGPoint(x: center, y: plot.maxY))
      drawing.strokePath()
      let text = label(title)
      text.draw(
        at: CGPoint(
          x: max(0, min(center - text.size().width / 2, plot.width - text.size().width)), y: 0))
    }
  }
}
