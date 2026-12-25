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
      if case .tools(_, let entries) = item { total + max(entries.count, 1) } else { total + 1 }
    }
    return count == 1 ? "1 step" : "\(count) steps"
  }
  func makeView(in ctx: TabCtx) -> NativeView {
    let (disc, key) = (RowDisclosure(ctx), Self.disclosureKey(items: items))
    return ObservedContent {
      let open = disc.isExpanded(key, default: isLive)
      let btn = ctx.button(
        Self.title(items: items), symbol: open ? "chevron.down" : "chevron.right",
        help: duration.map(TurnElapsed.worked), id: "worked-fold-\(items.first?.id ?? "empty")"
      ) { disc.choose(!open, for: key) }
      btn.a11y(value: open ? "Expanded" : "Collapsed")
      let height: CGFloat
      #if os(macOS)
        let font = NSFont.systemFont(ofSize: ctx.typeRamp.body)
        (btn.font, btn.imagePosition, btn.contentTintColor) = (font, .imageTrailing, .secondaryText)
        height = TranscriptTableFoldButton.controlHeight(font: font)
      #else
        height = Theme.Control.target
        (btn.configuration?.imagePlacement, btn.tintColor) = (.trailing, .secondaryText)
      #endif
      let stack = vCol()
      stack.append(hRow(0, [btn]).tabWith { $0.appendSpace() }, fixed: height)
      stack.append(contentDivider(), fixed: 1)
      if open {
        let view = WorkedFoldItems(items: items, decorations: decorations).makeView(in: ctx)
        stack.append(view)
      }
      return stack
    }
  }
}
struct WorkedFoldItems {
  let items: [TranscriptItem]
  let decorations: [String: MessageDecoration]
  func makeView(in ctx: TabCtx) -> NativeView {
    let row = hRow(Gap.medium - 1, alignment: .fill)
    row.append(contentDivider(vertical: true), fixed: 1)
    let views = items.map {
      TranscriptItemView(item: $0, decorations: decorations).makeView(in: ctx)
    }
    row.append(vCol(Gap.medium, views), share: 1)
    return row
  }
}
struct TranscriptItemView {
  let item: TranscriptItem
  let decorations: [String: MessageDecoration]
  func makeView(in ctx: TabCtx) -> NativeView {
    switch item {
    case .message(let row):
      MessageRowView(row: row, decoration: decorations[row.id] ?? .init()).makeView(in: ctx)
    case .toolFragment(let frag): frag.makeView(in: ctx)
    case .tools(_, let entries): ToolGroupView(entries: entries).makeView(in: ctx)
    case .activity(let row): ActivityRowView(row: row).makeView(in: ctx)
    }
  }
}
struct WorkingIndicator {
  static let identifier = "transcript-working"
  let isBlocked: Bool
  var startedAt: Date?
  func makeView(in ctx: TabCtx) -> NativeView {
    let glyph =
      isBlocked
      ? contentIcon("hand.raised.fill", color: ctx.tint(Theme.attention))
      : TypingIndicator.makeView(in: ctx)
    let label: NativeView =
      isBlocked
      ? ctx.muted("Waiting for your response to the request below.")
      : ElapsedTimeline(start: startedAt, font: ctx.font(.callout)) {
        TurnElapsed.label(since: startedAt, now: $0)
      }
    return TurnStatusRow.make(glyph: glyph, label: label).named(Self.identifier)
  }
}
struct PlanCard {
  let section: EventSection
  static func disclosureKey(_ section: EventSection) -> String { "plan-\(section.id)" }
  private final class PinnedCard: NativeSlot {
    let obs = NativeObservation()
    let (fallback, cardView) = (TranscriptDisclosures(), NativePlanCardView())
    override init(frame: CGRect) {
      super.init(frame: frame)
      content = cardView
    }
  }
  func makeView(in ctx: TabCtx) -> NativeView { PinnedCard().tabWith { update($0, in: ctx) } }
  func update(_ view: NativeView, in ctx: TabCtx) {
    guard let card = view as? PinnedCard else { return }
    let (key, store) = (Self.disclosureKey(section), ctx.transcriptDisclosures ?? card.fallback)
    let disc = RowDisclosure(ctx.setting(\.transcriptDisclosures, store))
    card.obs.bind(
      { disc.isExpanded(key) },
      update: { [weak card] open in
        let plan = card?.cardView
        plan?.update(section, expanded: open, environment: ctx) { disc.choose($0, for: key) }
        card?.invalidateMeasurement()
      })
  }
}
struct InlineDecisions {
  let state: ConvState
  let actions: ConversationActions
  func makeView(in ctx: TabCtx) -> NativeView {
    let drafts = ctx.decisionDrafts ?? DecisionDrafts()
    return vCol(
      Gap.row,
      state.decisions.filter { !$0.answered }.map { card in
        InlineDecisionReporter(
          DecisionCardView(
            card: card, phase: state.phase(of: card), isReadOnly: state.header.readOnly,
            respond: actions.respond.map { run in { run(card, $0) } },
            validate: actions.validateForm.map { check in { check(card, $0) } },
            draft: drafts.binding(card.id)
          ).makeView(in: ctx), id: card.id, showsApprove: true, in: ctx
        ).named("inline-\(card.id)")
      })
  }
}
extension NativeViewContext {
  private enum RevealedKey: NativeContextKey { static let defaultValue = true }
  var decisionDrafts: DecisionDrafts? {
    get { self[TypeKey<DecisionDrafts>.self] }
    set { self[TypeKey<DecisionDrafts>.self] = newValue }
  }
  var messageActionsRevealed: Bool {
    get { self[RevealedKey.self] }
    set { self[RevealedKey.self] = newValue }
  }
}
@Observable final class DecisionDrafts {
  var drafts: [String: FormDraft] = [:]
  func binding(_ id: String) -> NativeValue<FormDraft> {
    NativeValue({ self.drafts[id, default: FormDraft()] }, { self.drafts[id] = $0 })
  }
}
nonisolated enum TurnElapsed {
  static func start(in state: ConvState) -> Date? {
    guard state.header.status == .running else { return nil }
    return state.turnStartedAt
      ?? state.rows.last { $0.role == .user }.flatMap { state.timestamps[$0.id] ?? $0.createdAt }
  }
  static func elapsed(since start: Date, now: Date) -> String {
    TurnLayout.duration(max(0, now.timeIntervalSince(start)).rounded(.down))
  }
  static func label(since start: Date?, now: Date) -> String {
    start.map { "Working \u{00B7} \(elapsed(since: $0, now: now))" } ?? "Working"
  }
  static func worked(_ dur: TimeInterval) -> String { "Worked for \(TurnLayout.duration(dur))" }
}
final class ElapsedTimeline: NativeSlot {
  private var ticking: Task<Void, Never>?
  private let label: ContentLabel
  private let render: @MainActor (Date) -> String
  init(
    start: Date?, font: NativeFont, color: NativeColor = .secondaryText,
    render: @escaping @MainActor (Date) -> String
  ) {
    (self.render, label) = (render, contentLabel(render(Date()), font: font, color: color))
    super.init(frame: .zero)
    content = label
    guard start != nil else { return }
    attachmentDidChange = { [weak self] attached in
      guard let self else { return }
      ticking?.cancel()
      guard attached else { return }
      ticking = Task { [weak self] in
        while !Task.isCancelled {
          self?.label.setContent(self?.render(Date()) ?? "")
          self?.contentParent?.requestLayout()
          do { try await Task.sleep(for: .seconds(1)) } catch { return }
        }
      }
    }
  }
  required init?(coder: NSCoder) { nil }
  isolated deinit { ticking?.cancel() }
}
extension TypingIndicator {
  static func makeView(in ctx: TabCtx) -> NativeView {
    let view = LoopingIndicator(shape: shape, motion: motion).makeView(in: ctx)
    return SizedContent(view, width: size.width, height: size.height)
  }
}
extension LiveIndicator {
  static func makeView(in ctx: TabCtx, color: ThemeColor = .running) -> NativeView {
    let view = LoopingIndicator(shape: shape, motion: motion, color: color).makeView(in: ctx)
    return SizedContent(view, width: size.width, height: size.height)
  }
}
enum TurnStatusRow {
  static let glyphWidth: CGFloat = 26
  static func make(glyph: NativeView, label: NativeView) -> NativeView {
    let col = vCol(0, alignment: .start, [glyph])
    return NativeStack.iconRow(
      col, fixed: glyphWidth, label, spacing: Gap.small, alignment: .center)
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
  func makeView(in ctx: TabCtx) -> NativeView {
    macAccessory(.startupDelivery(outcome), rowID: rowID, in: ctx)
      ?? hRow([contentIcon(Self.symbol), ctx.muted(String(localized: title), style: .caption1)])
      .named(identifier)
  }
}
struct RespondingLabel {
  static let title: LocalizedStringResource = "Responding"
  static let preparingTitle: LocalizedStringResource = "Preparing a reply"
  var preparing = false
  func makeView(in ctx: TabCtx) -> NativeView {
    TurnStatusRow.make(
      glyph: preparing ? TypingIndicator.makeView(in: ctx) : LiveIndicator.makeView(in: ctx),
      label: ctx.muted(String(localized: preparing ? Self.preparingTitle : Self.title)))
  }
}
final class NativePlanCardView: NativeLayoutView {
  private struct Style: Equatable {
    let rows: PlanChecklistStyle
    let surface, border, accent: NativeColor
    let borderWidth: CGFloat
    let locale: Locale
    let enabled: Bool
    init(_ env: TabCtx) {
      (rows, surface, border) = (PlanChecklistStyle(env), env.tint(.surface), env.tint(.border))
      borderWidth = env.colorSchemeContrast == .increased ? 1.5 : 0.5
      (accent, locale, enabled) = (env.controlAccent, env.locale, env.isEnabled)
    }
  }
  private var (scroll, section) = (nil as PlanChecklistScroll?, nil as EventSection?)
  private var style: Style?
  private var (todos, choose) = ([] as [SectionReading.Todo], nil as ((Bool) -> Void)?)
  private(set) var expanded = false
  private let (padX, padY, indicator) = (Gap.medium, Gap.small, NativeIcon())
  override init(frame: CGRect) {
    super.init(frame: frame)
    setupHeader()
  }
  func update(
    _ next: EventSection, expanded: Bool, environment: TabCtx, choose: @escaping (Bool) -> Void
  ) {
    self.choose = choose
    let app = Style(environment)
    let (secChanged, styleChanged) = (section != next, style != app)
    guard styleChanged || secChanged || self.expanded != expanded else { return }
    if secChanged {
      if section?.id != next.id { resetScrollOffset() }
      (section, todos) = (next, SectionReading.todos(next))
    }
    (self.expanded, style) = (expanded, app)
    setSurface(
      background: app.surface, border: app.border, borderWidth: app.borderWidth,
      cornerRadius: Theme.Radius.large)
    let text = app.locale.loc("Plan (\(todos.count { $0.state == .completed })/\(todos.count))")
    button.a11y(label: text)
    button.isEnabled = app.enabled
    applyHeader(text, app: app, styleChanged: styleChanged)
    if expanded {
      let list = scroll ?? PlanChecklistScroll(frame: .zero)
      let model = PlanChecklist(
        todos: todos, maxHeight: 150, horizontalInset: 0, verticalInset: padY)
      list.update(model, style: app.rows)
      display(list, when: true)
      scroll = list
      setAccessibleElements([button, list])
    } else {
      resetScrollOffset()
      scroll?.removeFromSuperview()
      setAccessibleElements([button])
    }
    invalidateMeasurement()
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize { size(at: limit.width) }
  func size(at proposedWidth: CGFloat?) -> CGSize {
    let bodyW = expanded ? (scroll?.size(at: nil).width ?? 0) + 2 * padX : 0
    let width =
      proposedWidth.flatMap { $0.isFinite ? max(0, $0) : nil } ?? max(naturalHeaderWidth, bodyW)
    let inner = max(0, width - 2 * padX)
    let bodyH =
      expanded ? (scroll?.size(at: inner).height ?? 0) + platformValue(mac: 0, ios: padY) : 0
    return cgSize(width, headerHeight(at: width) + bodyH)
  }
  @objc private func toggle() { if button.isEnabled { choose?(!expanded) } }
  #if os(macOS)
    private let button = MacPressButton(frame: .zero)
    private let (title, symbol) = (NativeLabel(lines: 1), NativeIcon())
    private var rtl = false
    private func setupHeader() {
      configureAccessibility(id: "plan-card", role: .group, isElement: true)
      (button.cell, button.isBordered) = (MacPressButton.AccessibleCell(textCell: ""), false)
      button.setPrimaryAction(target: self, action: #selector(toggle))
      button.configureAccessibility(id: "plan-card-toggle", isElement: true)
      button.cell?.setAccessibilityRole(.disclosureTriangle)
      button.cell?.setAccessibilityIdentifier("plan-card-toggle")
      addPassive([title, symbol, indicator])
      addSubview(button)
    }
    private func applyHeader(_ text: String, app: Style, styleChanged: Bool) {
      let rows = app.rows
      (title.value, rtl) = (text, rows.rtl)
      if styleChanged {
        (title.font, title.textColor) = (rows.activeFont, rows.primary)
        indicator.contentTintColor = rows.secondary
        symbol.show(symbol: "checklist", tintColor: rows.primary)
      }
      let sym = TranscriptChevron.symbol(expanded: expanded, rtl: rtl)
      indicator.showSymbol(sym, pointSize: 9, weight: .bold)
      button.setAccessibilityExpanded(expanded)
      button.cell?.setAccessibilityExpanded(expanded)
    }
    private func resetScrollOffset() {
      guard let scroll, scroll.contentView.bounds.origin != .zero else { return }
      scroll.contentView.scroll(to: .zero)
      scroll.reflectScrolledClipView(scroll.contentView)
    }
    private var labelHeight: CGFloat { ceil(title.intrinsicContentSize.height) }
    private var headerH: CGFloat { labelHeight + 2 * Gap.extraSmall }
    private var naturalHeaderWidth: CGFloat {
      padX * 2 + 2 * Gap.large + Gap.extraSmall + ceil(title.intrinsicContentSize.width)
    }
    private func headerHeight(at _: CGFloat) -> CGFloat { 2 * padY + headerH }
    override func arrange(in rect: CGRect) {
      let rem = max(0, rect.width - 2 * padX)
      func box(_ offset: CGFloat, _ width: CGFloat) -> CGRect {
        .rtl(
          leading: padX + offset, top: padY + Gap.extraSmall,
          width: min(max(0, rem - offset), width), height: labelHeight, in: rect.width, rtl: rtl)
      }
      indicator.place(in: box(0, 12))
      symbol.place(in: box(Gap.large, Gap.large))
      title.place(in: box(2 * Gap.large + Gap.extraSmall, rem))
      button.place(x: padX, y: padY, width: rem, height: headerH)
      if expanded, let scroll {
        scroll.place(x: padX, y: padY + headerH, width: rem, height: scroll.size(at: rem).height)
      }
    }
  #else
    private let button = TouchPrimaryActionButton(type: .system)
    private var measuredHeader: (width: CGFloat, height: CGFloat)?
    private func setupHeader() {
      configureAccessibility(id: "plan-card")
      configureSemanticGroup()
      (shouldGroupAccessibilityChildren, button.isPointerInteractionEnabled) = (true, true)
      button.contentHorizontalAlignment = .leading
      button.identify("plan-card-toggle")
      button.setPrimaryAction(target: self, action: #selector(toggle))
      addSubviews([button, indicator])
    }
    private func applyHeader(_ text: String, app: Style, styleChanged: Bool) {
      let (rtl, font) = (app.rows.rtl, app.rows.activeFont)
      indicator.image = UIImage(
        systemName: TranscriptChevron.symbol(expanded: expanded, rtl: rtl),
        withConfiguration: UIImage.SymbolConfiguration(font: font, scale: .small))
      indicator.tintColor = app.enabled ? app.accent : app.rows.tertiary
      var attr = AttributedString(text)
      attr.font = font
      var cfg = UIButton.Configuration.plain()
      (cfg.attributedTitle, cfg.titleLineBreakMode) = (attr, .byWordWrapping)
      (cfg.image, cfg.imagePadding) = (.sym("checklist"), Gap.small)
      cfg.baseForegroundColor = app.rows.primary
      cfg.preferredSymbolConfigurationForImage = .init(font: font)
      cfg.contentInsets = NSDirectionalEdgeInsets(
        top: padY, leading: padX, bottom: padY, trailing: padX + indicatorSize + Gap.small)
      button.applyLayoutDirection(rtl)
      (button.configuration, button.titleLabel?.numberOfLines, measuredHeader) = (cfg, 0, nil)
      button.accessibilityExpandedStatus = expanded ? .expanded : .collapsed
    }
    private func resetScrollOffset() { scroll?.contentOffset = .zero }
    private var indicatorSize: CGFloat { ceil(style?.rows.activeFont.pointSize ?? 0) }
    private var naturalHeaderWidth: CGFloat { ceil(button.intrinsicContentSize.width) }
    private func headerHeight(at width: CGFloat) -> CGFloat {
      if let measured = measuredHeader, measured.width == width { return measured.height }
      let fit = button.sizeThatFits(cgSize(width, .greatestFiniteMagnitude)).height
      let hgt = max(Theme.Control.target, ceil(fit))
      measuredHeader = (width, hgt)
      return hgt
    }
    override func arrange(in rect: CGRect) {
      let (hgt, width) = (headerHeight(at: rect.width), max(0, rect.width - 2 * padX))
      button.place(x: 0, y: 0, width: rect.width, height: hgt)
      let side = min(indicatorSize, width)
      indicator.place(
        x: style?.rows.rtl == true ? padX : rect.width - padX - side, y: floor((hgt - side) / 2),
        width: side, height: side)
      if expanded, let scroll {
        scroll.place(x: padX, y: hgt, width: width, height: scroll.size(at: width).height)
      }
    }
  #endif
}
struct MessageActionItem: Identifiable {
  enum Kind: String { case copy, edit, fork, link, reply, askSideChat }
  let kind: Kind
  let title, menuTitle, systemImage, identifier: String
  var unavailableReason: String?
  let perform: @MainActor () -> Void
  var id: Kind { kind }
  private static func make(
    _ kind: Kind, _ title: String, _ menu: String, _ sym: String, _ suffix: String, _ rowID: String,
    reason: String? = nil, _ run: @escaping @MainActor () -> Void
  ) -> Self {
    Self(
      kind: kind, title: title, menuTitle: menu, systemImage: sym,
      identifier: "message-\(suffix)-\(rowID)", unavailableReason: reason, perform: run)
  }
  static func items(
    for row: Row, actions: ConversationActions, copy: CopyAction = CopyAction(presenter: nil)
  ) -> [Self] {
    let (id, text) = (row.id, row.text)
    let copyItem =
      text.isEmpty
      ? nil : make(.copy, "Copy", "Copy", "doc.on.doc", "copy", id) { Pasteboard.copy(text) }
    guard row.startupDelivery == nil else { return [copyItem].compactMap(\.self) }
    let reason = actions.forkFrom == nil ? actions.forkUnavailableReason : nil
    let fork = actions.forkFrom
    return [
      copyItem,
      isEditable(row, viewerID: actions.viewerID)
        ? actions.editSentMessage.map { edit in
          make(.edit, "Edit and resend", "Edit and Resend", "pencil", "edit", id) { edit(row) }
        } : nil,
      (fork != nil || reason != nil) && isForkPoint(row)
        ? make(
          .fork, "Fork from here", "Fork from Here\u{2026}", "arrow.triangle.branch", "fork", id,
          reason: reason
        ) { fork?(row) } : nil,
      actions.messageURL?(row).map { url in
        make(.link, "Copy link", "Copy Link", "link", "link", id) {
          copy(url.absoluteString, confirmation: "Link copied")
        }
      },
    ].compactMap(\.self)
  }
  static func quoteItems(for row: Row, actions: ConversationActions) -> [Self] {
    let text = row.text.trimmed
    guard !text.isEmpty, !row.isStreaming else { return [] }
    return [
      actions.replyWithSelection.map { reply in
        make(.reply, "Reply", "Reply", "arrowshape.turn.up.left", "reply", row.id) { reply(text) }
      },
      actions.askInSideChat.map { ask in
        make(
          .askSideChat, "Ask in side chat", "Ask in Side Chat", "bubble.left.and.bubble.right",
          "side-chat", row.id
        ) { ask(text) }
      },
    ].compactMap(\.self)
  }
  static func isEditable(_ row: Row, viewerID: String?) -> Bool {
    row.role == .user && row.startupDelivery == nil && !row.isEphemeral && !row.isStreaming
      && row.activity == nil && !row.text.trimmed.isEmpty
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
    state: PromptRunState, reason: String?, font: NativeFont, locale: Locale, in ctx: TabCtx
  ) -> AttrStr {
    let tint = ctx.tint(state.color)
    let med = NativeFont.systemFont(ofSize: font.pointSize, weight: .medium)
    let result = MutAttrStr()
    if let img = NativeImage.symbol(
      state.symbol, pointSize: font.pointSize * 0.9, weight: .medium, tint: tint)
    {
      let att = NSTextAttachment()
      att.image = img
      att.bounds = CGRect(origin: cgPoint(0, (med.capHeight - img.size.height) / 2), size: img.size)
      result.append(AttrStr(attachment: att))
      result.add(" ", font: med)
    }
    result.add(state.title(locale: locale), font: med, color: tint)
    if let reason { result.add(" \u{00B7} \(reason)", font: font, color: .secondaryText) }
    return result
  }
  let row: Row
  let actions: ConversationActions
  var timestamp: Date?
  var promptState: PromptRunState?
  var focus: NativeValue<Bool>
  func makeView(in ctx: TabCtx) -> NativeView {
    let (area, sent) = (vCol(Gap.tiny, alignment: .end), row.awaitingAgentSince)
    let items = MessageActionItem.items(for: row, actions: actions, copy: ctx.copyWithConfirmation)
    if sent != nil {
      let state = promptState ?? (row.isQueuedPending ? .queued : .submitted)
      let sub = actions.pendingSubmission?(row.id)
      let note = NativeLabel("", lines: 0)
      note.attributedText = Self.awaitingAttributed(
        state: state, reason: sub?.unavailableReason, font: ctx.font(.caption1), locale: ctx.locale,
        in: ctx)
      note.identify("awaiting-agent-\(row.id)")
      if let resolve = actions.pendingSubmission, let sub {
        let btn = ctx.button(
          sub.title(locale: ctx.locale), id: "message-submit-now-\(row.id)", enabled: sub.isEnabled
        ) { if let cur = resolve(row.id), cur.isEnabled { cur.submit() } }
        #if os(macOS)
          TranscriptAwaitingPrompt.configure(btn)
        #endif
        let status = hRow([note])
        status.append(
          SizedContent(btn, height: Theme.Control.target),
          fixed: ceil(btn.intrinsicContentSize.width))
        area.append(status)
      } else {
        area.append(note)
      }
    }
    #if os(macOS)
      let controls = TranscriptMessageActionsView()
      controls.show(items, timestamp: timestamp ?? sent, hover: ctx.tint(.hover))
      controls.focusChanged = { [weak controls] in
        guard let controls else { return }
        focus.value =
          ((unsafe controls.window)?.firstResponder as? NSView)?.isDescendant(of: controls) == true
        ctx.messageActionVisibility?.refresh()
      }
      controls.setShown(true, animated: false)
      let box = controls.frame
      area.append(SizedContent(controls, width: box.width, height: box.height))
      if let vis = ctx.messageActionVisibility {
        vis.controls = area
        vis.refresh()
      } else {
        area.fade(ctx.messageActionsRevealed || sent != nil ? 1 : 0)
      }
      return area
    #else
      guard ctx.messageActionsRevealed || sent != nil else { return NativeSlot() }
      let line = hRow()
      for item in items {
        let btn = ContentAction(
          item.title, symbol: item.systemImage, iconOnly: true, in: ctx, action: item.perform)
        btn.isEnabled = item.unavailableReason == nil
        btn.explain(item.unavailableReason ?? item.title)
        line.append(btn.named(item.identifier), fixed: Theme.Control.target)
      }
      if let date = timestamp ?? sent {
        line.append(ctx.muted(MessageTimestamp.format(date, now: Date()), style: .caption1))
      }
      area.append(line)
      return area
    #endif
  }
}
final class MessageActionsHost: ContentMenuHost {
  init(
    row: Row, pinned: Bool, showsOnTouch: Bool, in ctx: TabCtx,
    build: (TabCtx, NativeValue<Bool>) -> NativeView
  ) {
    super.init(nil) { host in
      let (actions, copy) = (ctx.conversationActions, ctx.copyWithConfirmation)
      var result: [TabMenuEntry] = []
      #if os(iOS)
        if let select = ctx.selectAcrossMessages, !row.text.isEmpty, !row.isStreaming {
          result.append(
            .item(TranscriptQuotePicker.actionTitle, symbol: "text.cursor") { select(row.id, nil) })
        }
        result += MessageActionItem.quoteItems(for: row, actions: actions).map {
          .item($0.menuTitle, symbol: $0.systemImage, run: $0.perform)
        }
        if !result.isEmpty { result.append(.divider) }
      #endif
      return result
        + MessageActionItem.items(for: row, actions: actions, copy: copy).map {
          .item(
            $0.menuTitle, symbol: $0.systemImage, id: $0.identifier, help: $0.unavailableReason,
            enabled: $0.unavailableReason == nil, run: $0.perform)
        } + [
          .item("Share", symbol: "square.and.arrow.up", enabled: !row.text.isEmpty) { [weak host] in
            host?.shareContent(row.text)
          },
          .divider,
          .item("Copy Message ID", symbol: "number") {
            copy(row.id, confirmation: "Message ID copied")
          },
        ]
    }
    var local = ctx
    #if os(macOS)
      visibility.pinned =
        pinned || row.awaitingAgentSince != nil || local.accessibilityVoiceOverEnabled
      local.messageActionVisibility = visibility
      let focus = NativeValue<Bool>(
        { [weak visibility] in visibility?.focused ?? false },
        { [weak visibility] in
          visibility?.focused = $0
          visibility?.refresh()
        })
    #else
      local.messageActionsRevealed = showsOnTouch || local.accessibilityVoiceOverEnabled
      let focus = NativeValue<Bool>.constant(false)
    #endif
    content = build(local, focus)
  }
  required init?(coder: NSCoder) { nil }
  #if os(macOS)
    private let visibility = MessageActionVisibility()
    private var hover: NSTrackingArea?
    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      ensureHoverTracking(&hover)
    }
    override var acceptsFirstResponder: Bool { true }
    private func mark(_ path: ReferenceWritableKeyPath<MessageActionVisibility, Bool>, _ val: Bool) {
      visibility[keyPath: path] = val
      visibility.refresh()
    }
    override func becomeFirstResponder() -> Bool {
      mark(\.focused, true)
      return true
    }
    override func resignFirstResponder() -> Bool {
      mark(\.focused, false)
      return true
    }
    override func mouseEntered(with event: NSEvent) { mark(\.hovered, true) }
    override func mouseExited(with event: NSEvent) { mark(\.hovered, false) }
  #endif
}
#if os(macOS)
  final class MessageActionVisibility {
    weak var controls: NativeView?
    var (pinned, hovered, focused) = (false, false, false)
    func refresh() {
      let shown = pinned || hovered || focused
      controls?.fade(shown ? 1 : 0)
      controls?.setAccessibilityElement(shown)
    }
  }
  extension NativeViewContext {
    var messageActionVisibility: MessageActionVisibility? {
      get { self[TypeKey<MessageActionVisibility>.self] }
      set { self[TypeKey<MessageActionVisibility>.self] = newValue }
    }
  }
#endif
