import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct WorkedFold {
  let items: [TranscriptItem]
  let isLive: Bool
  let duration: TimeInterval?
  let decorations: [String: MessageDecoration]
  static func disclosureKey(items: [TranscriptItem]) -> String { "worked-\(items.first?.id ?? "")" }
  static func title(items: [TranscriptItem]) -> String {
    let count = items.reduce(0) { total, item in
      if case .tools(_, let entries) = item { return total + max(entries.count, 1) }
      return total + 1
    }
    return count == 1 ? "1 step" : "\(count) steps"
  }
  func makeView(in context: NativeViewContext) -> NativeView {
    let disclosure = RowDisclosure(context)
    let key = Self.disclosureKey(items: items)
    return ObservedContent {
      let expanded = disclosure.isExpanded(key, default: isLive)
      let stack = NativeStack(.vertical, spacing: Theme.Spacing.small)
      let button = ContentAction(
        Self.title(items: items), symbol: expanded ? "chevron.down" : "chevron.right", in: context
      ) { disclosure.choose(!expanded, for: key) }
      button.configureAccessibility(
        id: "worked-fold-\(items.first?.id ?? "empty")", value: expanded ? "Expanded" : "Collapsed")
      button.explain(duration.map(TurnElapsed.worked))
      let height: CGFloat
      #if os(macOS)
        let font = NSFont.systemFont(ofSize: context.typeRamp.body)
        (button.font, button.imagePosition, button.contentTintColor) = (
          font, .imageTrailing, .secondaryText
        )
        height = TranscriptTableFoldButton.controlHeight(font: font)
      #else
        height = Theme.Control.target
        button.configuration?.imagePlacement = .trailing
        button.tintColor = .secondaryText
      #endif
      let header = NativeStack(.horizontal, alignment: .center, views: [button])
      header.appendSpace()
      stack.append(header, fixed: height)
      stack.append(contentDivider(), fixed: 1)
      if expanded {
        stack.append(WorkedFoldItems(items: items, decorations: decorations).makeView(in: context))
      }
      return stack
    }
  }
}

struct WorkedFoldItems {
  let items: [TranscriptItem]
  let decorations: [String: MessageDecoration]
  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(
      .vertical, spacing: Theme.Spacing.medium,
      views: items.map {
        TranscriptItemView(item: $0, decorations: decorations).makeView(in: context)
      })
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.medium - 1)
    row.append(contentDivider(vertical: true), fixed: 1)
    row.append(stack, share: 1)
    return row
  }
}

struct TranscriptItemView {
  let item: TranscriptItem
  let decorations: [String: MessageDecoration]
  func makeView(in context: NativeViewContext) -> NativeView {
    switch item {
    case .message(let row):
      MessageRowView(row: row, decoration: decorations[row.id] ?? MessageDecoration()).makeView(
        in: context)
    case .toolFragment(let fragment): ToolRunFragmentView(fragment: fragment).makeView(in: context)
    case .tools(_, let entries): ToolGroupView(entries: entries).makeView(in: context)
    case .activity(let row): ActivityRowView(row: row).makeView(in: context)
    }
  }
}

struct WorkingIndicator {
  static let identifier = "transcript-working"
  let isBlocked: Bool
  var startedAt: Date?
  func makeView(in context: NativeViewContext) -> NativeView {
    let row: NativeView
    if isBlocked {
      row = TurnStatusRow.make(
        glyph: contentIcon("hand.raised.fill", color: Theme.attention.resolve(in: context)),
        label: contentLabel(
          "Waiting for your response to the request below.", font: context.font(.callout),
          color: .secondaryText))
    } else {
      let timer = ElapsedTimeline(start: startedAt, font: context.font(.callout)) { now in
        TurnElapsed.label(since: startedAt, now: now)
      }
      row = TurnStatusRow.make(glyph: TypingIndicator.makeView(in: context), label: timer)
    }
    return row.named(Self.identifier)
  }
}

struct PlanCard {
  let section: EventSection
  static func disclosureKey(_ section: EventSection) -> String { "plan-\(section.id)" }
  private var disclosureKey: String { Self.disclosureKey(section) }
  private final class PinnedCard: NativeSlot {
    let observation = NativeObservation()
    let fallback = TranscriptDisclosures()
  }
  func makeView(in context: NativeViewContext) -> NativeView {
    let card = PinnedCard(frame: .zero)
    update(card, in: context)
    return card
  }
  func update(_ view: NativeView, in context: NativeViewContext) {
    guard let card = view as? PinnedCard else { return }
    let store = context.transcriptDisclosures ?? card.fallback
    let disclosure = RowDisclosure(context.setting(\.transcriptDisclosures, store))
    card.observation.bind {
      disclosure.isExpanded(disclosureKey)
    } update: { [weak card] expanded in
      let model = NativePlanCard(section: section, expanded: expanded) {
        disclosure.choose($0, for: disclosureKey)
      }
      card?.mount(model, in: context)
    }
  }
}

struct InlineDecisions {
  let state: ConversationViewState
  let actions: ConversationActions
  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(.vertical, spacing: Theme.Spacing.row)
    let drafts = context.decisionDrafts ?? DecisionDrafts()
    for card in state.decisions where !card.answered {
      let view = DecisionCardView(
        card: card, phase: state.phase(of: card), isReadOnly: state.header.readOnly,
        respond: actions.respond.map { respond in { respond(card, $0) } },
        validate: actions.validateForm.map { validate in { validate(card, $0) } },
        draft: drafts.binding(card.id)
      ).makeView(in: context)
      stack.append(
        InlineDecisionReporter(view, id: card.id, showsApprove: true, in: context).named(
          "inline-\(card.id)"))
    }
    return stack
  }
}

extension NativeViewContext {
  private enum DraftsKey: NativeContextKey { static let defaultValue: DecisionDrafts? = nil }
  var decisionDrafts: DecisionDrafts? {
    get { self[DraftsKey.self] }
    set { self[DraftsKey.self] = newValue }
  }
}

@Observable final class DecisionDrafts {
  var drafts: [String: FormDraft] = [:]
  func binding(_ id: String) -> NativeValue<FormDraft> {
    NativeValue(get: { self.drafts[id, default: FormDraft()] }, set: { self.drafts[id] = $0 })
  }
}

nonisolated enum TurnElapsed {
  static func start(in state: ConversationViewState) -> Date? {
    guard state.header.status == .running else { return nil }
    if let started = state.turnStartedAt { return started }
    guard let prompt = state.rows.last(where: { $0.role == .user }) else { return nil }
    return state.timestamps[prompt.id] ?? prompt.createdAt
  }
  static func elapsed(since start: Date, now: Date) -> String {
    TurnLayout.duration(max(0, now.timeIntervalSince(start)).rounded(.down))
  }
  static func label(since start: Date?, now: Date) -> String {
    guard let start else { return "Working" }
    return "Working \u{00B7} \(elapsed(since: start, now: now))"
  }
  static func worked(_ duration: TimeInterval) -> String {
    "Worked for \(TurnLayout.duration(duration))"
  }
}

final class ElapsedTimeline: NativeSlot {
  private var ticking: Task<Void, Never>?
  private let label: ContentLabel
  private let render: @MainActor (Date) -> String
  init(
    start: Date?, font: NativeFont, color: NativeColor = .secondaryText,
    render: @escaping @MainActor (Date) -> String
  ) {
    self.render = render
    label = contentLabel(render(Date()), font: font, color: color)
    super.init(frame: .zero)
    content = label
    guard start != nil else { return }
    attachmentDidChange = { [weak self] attached in self?.schedule(attached) }
  }
  required init?(coder: NSCoder) { nil }
  isolated deinit { ticking?.cancel() }
  private func schedule(_ attached: Bool) {
    ticking?.cancel()
    guard attached else { return }
    ticking = Task { [weak self] in
      while !Task.isCancelled {
        self?.refresh()
        do { try await Task.sleep(for: .seconds(1)) } catch { return }
      }
    }
  }
  private func refresh() {
    label.setContent(render(Date()))
    contentParent?.requestLayout()
  }
}

extension TypingIndicator {
  static func makeView(in context: NativeViewContext) -> NativeView {
    SizedContent(
      LoopingIndicator(shape: shape, motion: motion).makeView(in: context), width: size.width,
      height: size.height)
  }
}

extension LiveIndicator {
  static func makeView(in context: NativeViewContext, color: ThemeColor = .running) -> NativeView {
    SizedContent(
      LoopingIndicator(shape: shape, motion: motion, color: color).makeView(in: context),
      width: size.width, height: size.height)
  }
}

enum TurnStatusRow {
  static let glyphWidth: CGFloat = 26
  static func make(glyph: NativeView, label: NativeView) -> NativeView {
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    row.append(NativeStack(.vertical, alignment: .start, views: [glyph]), fixed: glyphWidth)
    row.append(label, share: 1)
    return row
  }
}

struct StartupDeliveryLabel {
  let outcome: StartupDelivery
  let rowID: String
  var title: LocalizedStringResource {
    outcome == .notDelivered ? "Not delivered" : "Delivery unconfirmed"
  }
  static let symbol = "exclamationmark.circle"
  var identifier: String { "message-undelivered-\(rowID)" }
  func makeView(in context: NativeViewContext) -> NativeView {
    MessageAccessoryHost.view(.startupDelivery(outcome), rowID: rowID, in: context)
      ?? NativeStack(
        .horizontal, spacing: Theme.Spacing.small, alignment: .center,
        views: [
          contentIcon(Self.symbol),
          contentLabel(
            String(localized: title), font: context.font(.caption1), color: .secondaryText),
        ]
      ).named(identifier)
  }
}

struct RespondingLabel {
  static let title: LocalizedStringResource = "Responding"
  static let preparingTitle: LocalizedStringResource = "Preparing a reply"
  var preparing = false
  func makeView(in context: NativeViewContext) -> NativeView {
    TurnStatusRow.make(
      glyph: preparing
        ? TypingIndicator.makeView(in: context) : LiveIndicator.makeView(in: context),
      label: contentLabel(
        String(localized: preparing ? Self.preparingTitle : Self.title),
        font: context.font(.callout), color: .secondaryText))
  }
}

struct NativePlanCard: NativeControlConfiguration {
  let section: EventSection
  let expanded: Bool
  let choose: (Bool) -> Void
  typealias Coordinator = Void
  typealias Control = NativePlanCardView
  func makeControl(context: Context) -> NativePlanCardView { NativePlanCardView(frame: .zero) }
  func refresh(_ view: NativePlanCardView, context: Context) {
    view.update(section, expanded: expanded, environment: context.environment, choose: choose)
  }
  func measure(_ proposal: ControlSizeLimit, control view: NativePlanCardView, context: Context)
    -> CGSize?
  { view.size(at: proposal.width) }
}

final class NativePlanCardView: NativeLayoutView {
  private struct Style: Equatable {
    let rows: PlanChecklistStyle
    let surface: NativeColor
    let border: NativeColor
    let borderWidth: CGFloat
    let accent: NativeColor
    let locale: Locale
    let enabled: Bool
    init(_ environment: NativeViewContext) {
      (rows, surface, border, borderWidth, accent, locale, enabled) = (
        PlanChecklistStyle(environment), ThemeColor.surface.resolve(in: environment),
        ThemeColor.border.resolve(in: environment),
        environment.colorSchemeContrast == .increased ? 1.5 : 0.5, environment.controlAccent,
        environment.locale, environment.isEnabled
      )
    }
  }
  private var scroll: PlanChecklistScroll?
  private var section: EventSection?
  private var todos: [SectionReading.Todo] = []
  private var style: Style?
  private var choose: ((Bool) -> Void)?
  private(set) var expanded = false
  private let horizontal = Theme.Spacing.medium
  private let vertical = Theme.Spacing.small
  override init(frame: CGRect) {
    super.init(frame: frame)
    setupHeader()
  }
  func update(
    _ next: EventSection, expanded: Bool, environment: NativeViewContext,
    choose: @escaping (Bool) -> Void
  ) {
    self.choose = choose
    let appearance = Style(environment)
    let sectionChanged = section != next
    let styleChanged = style != appearance
    guard styleChanged || sectionChanged || self.expanded != expanded else { return }
    if sectionChanged {
      if section?.id != next.id { resetScrollOffset() }
      section = next
      todos = SectionReading.todos(next)
    }
    self.expanded = expanded
    style = appearance
    setSurface(
      background: appearance.surface, border: appearance.border,
      borderWidth: appearance.borderWidth, cornerRadius: Theme.Radius.large)
    let done = todos.count { $0.state == .completed }
    let titleText = String(localized: "Plan (\(done)/\(todos.count))", locale: appearance.locale)
    applyHeader(titleText: titleText, appearance: appearance, styleChanged: styleChanged)
    if expanded {
      let list = scroll ?? PlanChecklistScroll(frame: .zero)
      list.update(
        PlanChecklist(todos: todos, maxHeight: 150, horizontalInset: 0, verticalInset: vertical),
        style: appearance.rows)
      display(list, when: true)
      scroll = list
      updateCardAccessibilityChildren(list)
    } else {
      resetScrollOffset()
      scroll?.removeFromSuperview()
      updateCardAccessibilityChildren(nil)
    }
    invalidateMeasurement()
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize { size(at: limit.width) }
  private func updateCardAccessibilityChildren(_ list: PlanChecklistScroll?) {
    setAccessibleElements(list.map { [button, $0] } ?? [button])
  }
  @objc private func toggle() {
    guard button.isEnabled else { return }
    choose?(!expanded)
  }

  #if os(macOS)
    private let button = MacPressButton(frame: .zero)
    private let title = NativeLabel(lines: 1)
    private let symbol = NativeIcon()
    private let indicator = NativeIcon()
    private var rtl = false
    private func setupHeader() {
      configureAccessibility(id: "plan-card", role: .group, isElement: true)
      (button.cell, button.isBordered) = (MacPressButton.AccessibleCell(textCell: ""), false)
      button.setPrimaryAction(target: self, action: #selector(toggle))
      button.configureAccessibility(id: "plan-card-toggle", isElement: true)
      button.setAccessibilityRole(.disclosureTriangle)
      button.cell?.setAccessibilityRole(.disclosureTriangle)
      button.cell?.setAccessibilityIdentifier("plan-card-toggle")
      for view in [title, symbol, indicator] as [NativeView] {
        view.configureAccessibility(isElement: false)
      }
      addSubviews([title, symbol, indicator, button])
    }
    private func applyHeader(titleText: String, appearance: Style, styleChanged: Bool) {
      title.value = titleText
      button.configureAccessibility(label: titleText)
      let rows = appearance.rows
      rtl = rows.rtl
      if styleChanged {
        (title.font, title.textColor) = (rows.activeFont, rows.primary)
        symbol.show(symbol: "checklist", tintColor: rows.primary)
        indicator.contentTintColor = rows.secondary
        button.isEnabled = appearance.enabled
      }
      indicator.showSymbol(
        TranscriptChevron.symbol(expanded: expanded, rtl: rtl), pointSize: 9, weight: .bold)
      button.setAccessibilityExpanded(expanded)
      button.cell?.setAccessibilityExpanded(expanded)
    }
    private func resetScrollOffset() {
      guard let scroll, scroll.contentView.bounds.origin != .zero else { return }
      scroll.contentView.scroll(to: .zero)
      scroll.reflectScrolledClipView(scroll.contentView)
    }
    private var labelHeight: CGFloat { ceil(title.intrinsicContentSize.height) }
    private var headerHeight: CGFloat { labelHeight + 2 * Theme.Spacing.extraSmall }
    private var indent: CGFloat { Theme.Spacing.large }
    func size(at proposedWidth: CGFloat?) -> CGSize {
      let natural =
        horizontal * 2 + indent + Theme.Spacing.large + Theme.Spacing.extraSmall
        + ceil(title.intrinsicContentSize.width)
      let width =
        proposedWidth.flatMap { $0.isFinite ? max(0, $0) : nil }
        ?? max(natural, expanded ? (scroll?.size(at: nil).width ?? 0) + 2 * horizontal : 0)
      let inner = max(0, width - 2 * horizontal)
      return CGSize(
        width: width,
        height: 2 * vertical + headerHeight + (expanded ? scroll?.size(at: inner).height ?? 0 : 0))
    }
    override func arrange(in rect: CGRect) {
      let remaining = max(0, rect.width - 2 * horizontal)
      func rowFrame(_ offset: CGFloat, _ width: CGFloat) -> CGRect {
        let taken = min(max(0, remaining - offset), width)
        return CGRect(
          x: rtl ? rect.width - horizontal - offset - taken : horizontal + offset,
          y: vertical + Theme.Spacing.extraSmall, width: taken, height: labelHeight)
      }
      indicator.place(in: rowFrame(0, 12))
      symbol.place(in: rowFrame(indent, Theme.Spacing.large))
      title.place(in: rowFrame(indent + Theme.Spacing.large + Theme.Spacing.extraSmall, remaining))
      button.place(x: horizontal, y: vertical, width: remaining, height: headerHeight)
      if expanded, let scroll {
        scroll.place(
          x: horizontal, y: vertical + headerHeight, width: remaining,
          height: scroll.size(at: remaining).height)
      }
    }
  #else
    private let button = TouchPrimaryActionButton(type: .system)
    private let indicator = NativeIcon()
    private var measuredHeader: (width: CGFloat, height: CGFloat)?
    private func setupHeader() {
      configureAccessibility(id: "plan-card")
      configureSemanticGroup()
      shouldGroupAccessibilityChildren = true
      button.isPointerInteractionEnabled = true
      button.contentHorizontalAlignment = .leading
      button.identify("plan-card-toggle")
      button.setPrimaryAction(target: self, action: #selector(toggle))
      addSubviews([button, indicator])
    }
    private func applyHeader(titleText: String, appearance: Style, styleChanged: Bool) {
      let rtl = appearance.rows.rtl
      let font = appearance.rows.activeFont
      indicator.image = UIImage(
        systemName: TranscriptChevron.symbol(expanded: expanded, rtl: rtl),
        withConfiguration: UIImage.SymbolConfiguration(font: font, scale: .small))
      indicator.tintColor = appearance.enabled ? appearance.accent : appearance.rows.tertiary
      var text = AttributedString(titleText)
      text.font = font
      var configuration = UIButton.Configuration.plain()
      (configuration.attributedTitle, configuration.titleLineBreakMode) = (text, .byWordWrapping)
      (configuration.image, configuration.imagePadding, configuration.baseForegroundColor) = (
        NativeImage.symbol("checklist"), Theme.Spacing.small, appearance.rows.primary
      )
      configuration.preferredSymbolConfigurationForImage = .init(font: font)
      configuration.contentInsets = NSDirectionalEdgeInsets(
        top: vertical, leading: horizontal, bottom: vertical,
        trailing: horizontal + indicatorSize + Theme.Spacing.small)
      button.applyLayoutDirection(rtl)
      button.configuration = configuration
      button.titleLabel?.numberOfLines = 0
      measuredHeader = nil
      button.configureAccessibility(label: titleText)
      (button.accessibilityExpandedStatus, button.isEnabled) = (
        expanded ? .expanded : .collapsed, appearance.enabled
      )
    }
    private func resetScrollOffset() { scroll?.contentOffset = .zero }
    private var indicatorSize: CGFloat { ceil(style?.rows.activeFont.pointSize ?? 0) }
    private func headerHeight(at width: CGFloat) -> CGFloat {
      if let measuredHeader, measuredHeader.width == width { return measuredHeader.height }
      let size = button.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
      let height = max(Theme.Control.target, ceil(size.height))
      measuredHeader = (width, height)
      return height
    }
    func size(at proposedWidth: CGFloat?) -> CGSize {
      let width =
        proposedWidth.flatMap { $0.isFinite ? max(0, $0) : nil }
        ?? max(
          ceil(button.intrinsicContentSize.width),
          expanded ? (scroll?.size(at: nil).width ?? 0) + 2 * horizontal : 0)
      let inner = max(0, width - 2 * horizontal)
      let steps = expanded ? (scroll?.size(at: inner).height ?? 0) + vertical : 0
      return CGSize(width: width, height: headerHeight(at: width) + steps)
    }
    override func arrange(in rect: CGRect) {
      let height = headerHeight(at: rect.width)
      button.place(x: 0, y: 0, width: rect.width, height: height)
      let width = max(0, rect.width - 2 * horizontal)
      let side = min(indicatorSize, width)
      let left = style?.rows.rtl == true ? horizontal : rect.width - horizontal - side
      indicator.place(x: left, y: floor((height - side) / 2), width: side, height: side)
      if expanded, let scroll {
        scroll.place(x: horizontal, y: height, width: width, height: scroll.size(at: width).height)
      }
    }
  #endif
}

extension NativeViewContext {
  private enum MessageActionsRevealedOption: NativeContextKey { static let defaultValue = true }
  var messageActionsRevealed: Bool {
    get { self[MessageActionsRevealedOption.self] }
    set { self[MessageActionsRevealedOption.self] = newValue }
  }
}

struct MessageActionItem: Identifiable {
  enum Kind: String { case copy, edit, fork, link, reply, askSideChat }
  let kind: Kind
  let title: String
  let menuTitle: String
  let systemImage: String
  let identifier: String
  var unavailableReason: String?
  let perform: @MainActor () -> Void
  var id: Kind { kind }
  static func items(
    for row: Row, actions: ConversationActions, copy: CopyAction = CopyAction(presenter: nil)
  ) -> [Self] {
    var items: [Self] = []
    if !row.text.isEmpty {
      let text = row.text
      items.append(
        Self(
          kind: .copy, title: "Copy", menuTitle: "Copy", systemImage: "doc.on.doc",
          identifier: "message-copy-\(row.id)", perform: { Pasteboard.copy(text) }))
    }
    guard row.startupDelivery == nil else { return items }
    if let edit = actions.editSentMessage, isEditable(row, viewerID: actions.viewerID) {
      items.append(
        Self(
          kind: .edit, title: "Edit and resend", menuTitle: "Edit and Resend",
          systemImage: "pencil", identifier: "message-edit-\(row.id)", perform: { edit(row) }))
    }
    let reason = actions.forkFrom == nil ? actions.forkUnavailableReason : nil
    if actions.forkFrom != nil || reason != nil, isForkPoint(row) {
      let fork = actions.forkFrom
      items.append(
        Self(
          kind: .fork, title: "Fork from here", menuTitle: "Fork from Here\u{2026}",
          systemImage: "arrow.triangle.branch", identifier: "message-fork-\(row.id)",
          unavailableReason: reason, perform: { fork?(row) }))
    }
    if let url = actions.messageURL?(row) {
      items.append(
        Self(
          kind: .link, title: "Copy link", menuTitle: "Copy Link", systemImage: "link",
          identifier: "message-link-\(row.id)",
          perform: { copy(url.absoluteString, confirmation: "Link copied") }))
    }
    return items
  }
  static func quoteItems(for row: Row, actions: ConversationActions) -> [Self] {
    let text = row.text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, !row.isStreaming else { return [] }
    var items: [Self] = []
    if let reply = actions.replyWithSelection {
      items.append(
        Self(
          kind: .reply, title: "Reply", menuTitle: "Reply", systemImage: "arrowshape.turn.up.left",
          identifier: "message-reply-\(row.id)", perform: { reply(text) }))
    }
    if let ask = actions.askInSideChat {
      items.append(
        Self(
          kind: .askSideChat, title: "Ask in side chat", menuTitle: "Ask in Side Chat",
          systemImage: "bubble.left.and.bubble.right", identifier: "message-side-chat-\(row.id)",
          perform: { ask(text) }))
    }
    return items
  }
  static func isEditable(_ row: Row, viewerID: String?) -> Bool {
    row.role == .user && row.startupDelivery == nil && !row.isEphemeral && !row.isStreaming
      && row.activity == nil && !row.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && (row.author == nil || row.author == viewerID)
  }
  static func isForkPoint(_ row: Row) -> Bool {
    row.role == .assistant && !row.isStreaming && !row.isEphemeral && row.responseId != nil
  }
}

struct MessageActionRow {
  static func awaitingCaption(state: PromptRunState, locale: Locale, reason: String?) -> String {
    let base = state.title(locale: locale)
    return reason.map { "\(base) \u{00B7} \($0)" } ?? base
  }
  static func awaitingAttributed(
    state: PromptRunState, reason: String?, font: NativeFont, locale: Locale,
    in context: NativeViewContext
  ) -> NSAttributedString {
    let tint = state.color.resolve(in: context)
    let medium = NativeFont.systemFont(ofSize: font.pointSize, weight: .medium)
    let result = NSMutableAttributedString()
    if let image = NativeImage.symbol(state.symbol, pointSize: font.pointSize * 0.9, weight: .medium, tint: tint) {
      let attachment = NSTextAttachment()
      attachment.image = image
      let offset = (medium.capHeight - image.size.height) / 2
      attachment.bounds = CGRect(x: 0, y: offset, width: image.size.width, height: image.size.height)
      result.append(NSAttributedString(attachment: attachment))
      result.append(NSAttributedString(string: " ", attributes: [.font: medium]))
    }
    result.append(
      NSAttributedString(
        string: state.title(locale: locale), attributes: [.font: medium, .foregroundColor: tint]))
    if let reason {
      result.append(
        NSAttributedString(
          string: " \u{00B7} \(reason)",
          attributes: [.font: font, .foregroundColor: NativeColor.secondaryText]))
    }
    return result
  }
  let row: Row
  let actions: ConversationActions
  var timestamp: Date?
  var promptState: PromptRunState?
  var focus: NativeValue<Bool>
  func makeView(in context: NativeViewContext) -> NativeView {
    let area = NativeStack(.vertical, spacing: Theme.Spacing.tiny, alignment: .end)
    let items = MessageActionItem.items(
      for: row, actions: actions, copy: context.copyWithConfirmation)
    let sent = row.awaitingAgentSince
    if sent != nil { area.append(pendingNote(in: context)) }
    return appendControls(to: area, items: items, sent: sent, in: context)
  }
  private func pendingNote(in context: NativeViewContext) -> NativeView {
    let state = promptState ?? (row.isQueuedPending ? .queued : .submitted)
    let submission = actions.pendingSubmission?(row.id)
    let note = NativeLabel("", lines: 0)
    note.attributedText = Self.awaitingAttributed(
      state: state, reason: submission?.unavailableReason, font: context.font(.caption1),
      locale: context.locale, in: context)
    note.identify("awaiting-agent-\(row.id)")
    guard let resolve = actions.pendingSubmission, let submission else { return note }
    let status = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    let button = ContentAction(submission.title(locale: context.locale), in: context) {
      guard let current = resolve(row.id), current.isEnabled else { return }
      current.submit()
    }
    button.isEnabled = submission.isEnabled && context.isEnabled
    Self.configurePendingButton(button)
    status.append(note)
    status.append(
      SizedContent(button.named("message-submit-now-\(row.id)"), height: Theme.Control.target),
      fixed: ceil(button.intrinsicContentSize.width))
    return status
  }
}

final class MessageActionsHost: ContentMenuHost {
  init(
    row: Row, pinned: Bool, showsOnTouch: Bool, in context: NativeViewContext,
    build: (NativeViewContext, NativeValue<Bool>) -> NativeView
  ) {
    super.init(nil) { host in
      MessageContextMenu(row: row, actions: context.conversationActions).entries(
        in: context, anchor: host)
    }
    var local = context
    let focus = configureVisibility(
      row: row, pinned: pinned, showsOnTouch: showsOnTouch, in: &local)
    content = build(local, focus)
  }
  required init?(coder: NSCoder) { nil }
  #if os(macOS)
    private let visibility = MessageActionVisibility()
    private var hover: NSTrackingArea?
    private func configureVisibility(
      row: Row, pinned: Bool, showsOnTouch: Bool, in local: inout NativeViewContext
    ) -> NativeValue<Bool> {
      visibility.pinned =
        pinned || row.awaitingAgentSince != nil || local.accessibilityVoiceOverEnabled
      local.messageActionVisibility = visibility
      return NativeValue<Bool>(
        get: { [weak visibility] in visibility?.focused ?? false },
        set: { [weak visibility] in
          visibility?.focused = $0
          visibility?.refresh()
        })
    }
    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      ensureHoverTracking(&hover)
    }
    override var acceptsFirstResponder: Bool { true }
    private func setVisibility(focused: Bool? = nil, hovered: Bool? = nil) {
      if let focused { visibility.focused = focused }
      if let hovered { visibility.hovered = hovered }
      visibility.refresh()
    }
    override func becomeFirstResponder() -> Bool {
      setVisibility(focused: true)
      return true
    }
    override func resignFirstResponder() -> Bool {
      setVisibility(focused: false)
      return true
    }
    override func mouseEntered(with event: NSEvent) { setVisibility(hovered: true) }
    override func mouseExited(with event: NSEvent) { setVisibility(hovered: false) }
  #else
    private func configureVisibility(
      row: Row, pinned: Bool, showsOnTouch: Bool, in local: inout NativeViewContext
    ) -> NativeValue<Bool> {
      local.messageActionsRevealed = showsOnTouch || local.accessibilityVoiceOverEnabled
      return .constant(false)
    }
  #endif
}

struct MessageContextMenu {
  let row: Row
  let actions: ConversationActions
  func entries(in context: NativeViewContext, anchor: NativeView) -> [TabMenuEntry] {
    let copy = context.copyWithConfirmation
    var result = leadingEntries(in: context)
    for item in MessageActionItem.items(for: row, actions: actions, copy: copy) {
      result.append(
        .action(
          .init(
            title: item.menuTitle, symbol: item.systemImage, identifier: item.identifier,
            help: item.unavailableReason, enabled: item.unavailableReason == nil, run: item.perform)
        ))
    }
    let share: @MainActor () -> Void = { [weak anchor] in anchor?.shareContent(row.text) }
    result.append(
      .action(
        .init(title: "Share", symbol: "square.and.arrow.up", enabled: !row.text.isEmpty, run: share)
      ))
    result.append(.divider)
    result.append(
      .action(
        .init(title: "Copy Message ID", symbol: "number") {
          copy(row.id, confirmation: "Message ID copied")
        }))
    return result
  }
}

#if os(macOS)
  final class MessageActionVisibility {
    weak var controls: NativeView?
    var pinned = false
    var hovered = false
    var focused = false
    func refresh() {
      let shown = pinned || hovered || focused
      controls?.fade(shown ? 1 : 0)
      controls?.setAccessibilityElement(shown)
    }
  }

  extension NativeViewContext {
    private enum VisibilityKey: NativeContextKey {
      static let defaultValue: MessageActionVisibility? = nil
    }
    var messageActionVisibility: MessageActionVisibility? {
      get { self[VisibilityKey.self] }
      set { self[VisibilityKey.self] = newValue }
    }
  }

  extension MessageActionRow {
    fileprivate static func configurePendingButton(_ button: ContentAction) {
      TranscriptAwaitingPrompt.configure(button)
    }
    fileprivate func appendControls(
      to area: NativeStack, items: [MessageActionItem], sent: Date?, in context: NativeViewContext
    ) -> NativeView {
      let controls = TranscriptMessageActionsView()
      controls.show(
        items, timestamp: timestamp ?? sent, hover: ThemeColor.hover.resolve(in: context))
      controls.focusChanged = { [weak controls] in
        guard let controls else { return }
        let window = unsafe controls.window
        let responder = window?.firstResponder as? NSView
        focus.value = responder?.isDescendant(of: controls) == true
        context.messageActionVisibility?.refresh()
      }
      controls.setShown(true, animated: false)
      area.append(
        SizedContent(controls, width: controls.frame.width, height: controls.frame.height))
      if let visibility = context.messageActionVisibility {
        visibility.controls = area
        visibility.refresh()
      } else {
        area.fade(context.messageActionsRevealed || sent != nil ? 1 : 0)
      }
      return area
    }
  }

  extension MessageContextMenu {
    fileprivate func leadingEntries(in context: NativeViewContext) -> [TabMenuEntry] { [] }
  }
#else
  extension MessageActionRow {
    fileprivate static func configurePendingButton(_ button: ContentAction) {}
    fileprivate func appendControls(
      to area: NativeStack, items: [MessageActionItem], sent: Date?, in context: NativeViewContext
    ) -> NativeView {
      guard context.messageActionsRevealed || sent != nil else { return NativeSlot(frame: .zero) }
      let line = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
      for item in items {
        let button = ContentAction(
          item.title, symbol: item.systemImage, iconOnly: true, in: context, action: item.perform)
        button.isEnabled = item.unavailableReason == nil
        button.explain(item.unavailableReason ?? item.title)
        line.append(button.named(item.identifier), fixed: Theme.Control.target)
      }
      if let date = timestamp ?? sent {
        line.append(
          contentLabel(
            MessageTimestamp.format(date, now: Date()), font: context.font(.caption1),
            color: .secondaryText))
      }
      area.append(line)
      return area
    }
  }

  extension MessageContextMenu {
    fileprivate func leadingEntries(in context: NativeViewContext) -> [TabMenuEntry] {
      var result: [TabMenuEntry] = []
      if let select = context.selectAcrossMessages, !row.text.isEmpty, !row.isStreaming {
        result.append(
          .action(
            .init(title: TranscriptQuotePicker.actionTitle, symbol: "text.cursor") {
              select(row.id, nil)
            }))
      }
      for item in MessageActionItem.quoteItems(for: row, actions: actions) {
        result.append(
          .action(.init(title: item.menuTitle, symbol: item.systemImage, run: item.perform)))
      }
      if !result.isEmpty { result.append(.divider) }
      return result
    }
  }
#endif
