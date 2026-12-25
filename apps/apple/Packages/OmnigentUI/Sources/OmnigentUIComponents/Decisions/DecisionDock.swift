import Foundation
public import Observation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

struct DecisionDockModel {
  static let compactLimit = 3
  static let phoneCompactLimit = 1
  let state: ConversationViewState
  let selectedID: String?
  let isExpanded: Bool
  let layoutWidth: LayoutWidth
  var inline = InlineDecisionVisibility()
  var cards: [DecisionCard] {
    state.decisions.filter { !$0.answered } + state.decisions.filter(\.answered)
  }
  var dockCards: [DecisionCard] { cards.filter { !inline.onScreen.contains($0.id) } }
  var aboveCount: Int { cards.count { inline.onScreen.contains($0.id) } }
  var compactLimit: Int { layoutWidth == .compact ? Self.phoneCompactLimit : Self.compactLimit }
  var compactCards: [DecisionCard] { Array(dockCards.prefix(compactLimit)) }
  var hiddenCount: Int { max(0, dockCards.count - compactLimit) }
  var selected: DecisionCard? { dockCards.first { $0.id == selectedID } ?? dockCards.first }
  var headline: String {
    let pending = state.pendingDecisions.count
    let verb = pending == 1 ? "needs" : "need"
    return pending == cards.count
      ? "\(pending) \(pending == 1 ? "request" : "requests") \(verb) you"
      : "\(pending) of \(cards.count) requests \(verb) you"
  }
  var dockHeadline: String {
    aboveCount == 0 ? headline : "\(headline) \u{00B7} \(aboveCount) above"
  }
  func context(for card: DecisionCard) -> String? {
    SubagentGroup.context(for: card, in: state)
      ?? state.header.settings.map { HarnessAppearance(harness: $0.harness).label }
  }
  func canRespond(_ card: DecisionCard, hasResponder: Bool) -> Bool {
    guard hasResponder, !state.header.readOnly else { return false }
    switch state.phase(of: card) {
    case .pending, .failed: return true
    case .resolving, .answered: return false
    }
  }
  var shortcutTarget: DecisionShortcutTarget? {
    if isExpanded, let selected, isPlainApproval(selected) {
      return DecisionShortcutTarget(cardID: selected.id, surface: .dock)
    }
    for card in cards where isPlainApproval(card) {
      if inline.onScreen.contains(card.id) {
        if inline.approvable.contains(card.id) {
          return DecisionShortcutTarget(cardID: card.id, surface: .inline)
        }
      } else if !isExpanded, DecisionSummary(card).answersInline,
        compactCards.contains(where: { $0.id == card.id })
      {
        return DecisionShortcutTarget(cardID: card.id, surface: .dock)
      }
    }
    return nil
  }
  var shortcutCardID: String? { shortcutTarget?.cardID }
  private func isPlainApproval(_ card: DecisionCard) -> Bool {
    guard case .approval = card.kind, card.permissions.plan == nil else { return false }
    return canRespond(card, hasResponder: true)
  }
  func fullCard(_ card: DecisionCard, actions: ConversationActions, in values: NativeViewContext)
    -> NativeView
  {
    DecisionCardView(
      card: card, phase: state.phase(of: card), isReadOnly: state.header.readOnly,
      context: card.isMirrored ? nil : context(for: card),
      respond: actions.respond.map { h in { h(card, $0) } },
      validate: actions.validateForm.map { h in { h(card, $0) } },
      draft: values.decisionDrafts?.binding(card.id)
    ).makeView(in: values)
  }
}
/// Dock pinned above the composer for pending and recently answered conversation decisions.
public struct DecisionDock {
  fileprivate let state: ConversationViewState
  fileprivate let actions: ConversationActions
  var onShortcutChange: (@MainActor (DecisionShortcutTarget?) -> Void)?
  /// Creates the request surface for this conversation.
  public init(state: ConversationViewState, actions: ConversationActions) {
    (self.state, self.actions) = (state, actions)
  }
  /// Builds a dock that tracks which inline controls are actually visible.
  public func makeView(in context: NativeViewContext) -> NativeView {
    let dock = DecisionDockControl(frame: .zero)
    dock.apply(self, in: context)
    return dock
  }
  /// Keeps the selection and any open editor through transcript updates.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? DecisionDockControl)?.apply(self, in: context)
  }
}
private final class DecisionDockControl: NativeSlot {
  private struct Display: Equatable {
    let cards: [DecisionCard]
    let phases: [String: DecisionPhase]
    let labels: [String?]
    let visible: InlineDecisionVisibility
    let selected: String?
    let expanded: Bool
    let readOnly: Bool
    let enabled: Bool
    let owner: CommandReturnOwner?
    let width: LayoutWidth
    let short: Bool
    let size: InterfaceTextSize
    let dark: Bool
    let drafts: ObjectIdentifier
  }
  private var source: DecisionDock?
  private var context = NativeViewContext()
  private var selectedID: String?
  private var expansion = DisclosureChoice.automatic
  private var (shortcut, display): (DecisionShortcutTarget?, Display?) = (nil, nil)
  private var visibility = InlineDecisionVisibility()
  private var sheet: NativeSheet?
  private weak var requests: DecisionSheetControl?
  private let (drafts, observation) = (DecisionDrafts(), NativeObservation())
  private var requestList: BoundControl<DecisionRequestList>?
  func apply(_ next: DecisionDock, in values: NativeViewContext) {
    if source?.state.header.id != next.state.header.id {
      sheet?.dismiss()
      (sheet, requests, selectedID, expansion, display) = (nil, nil, nil, .automatic, nil)
      drafts.drafts.removeAll()
    }
    (source, context) = (next, values)
    (context.presentationAnchor, context.decisionDrafts, context.conversationActions) = (
      self, values.decisionDrafts ?? drafts, next.actions
    )
    if let open = next.actions.openURL { context.openURL = open }
    observation.bind { [surfaces = context.decisionSurfaces] in
      surfaces?.visibility ?? InlineDecisionVisibility()
    } update: { [weak self] visibility in
      self?.visibility = visibility
      self?.refresh()
    }
  }
  private func refresh() {
    guard let source, let drafts = context.decisionDrafts else { return }
    let state = source.state
    let expanded = expansion.isOpen(byDefault: context.decisionDockStartsExpanded)
    let model = DecisionDockModel(
      state: state, selectedID: selectedID, isExpanded: expanded,
      layoutWidth: context.layoutWidth, inline: visibility)
    let next = Display(
      cards: state.decisions, phases: state.decisionPhases,
      labels: state.decisions.map { model.context(for: $0) }, visible: visibility,
      selected: model.selected?.id, expanded: expanded, readOnly: state.header.readOnly,
      enabled: source.actions.respond != nil && context.isEnabled,
      owner: context.commandReturnOwner, width: context.layoutWidth,
      short: context.usesCompactHeightComposer, size: context.dynamicTypeSize, dark: context.isDark,
      drafts: ObjectIdentifier(drafts))
    guard next != display else { return }
    if next.cards != display?.cards {
      let ids = Set(next.cards.map(\.id))
      if drafts.drafts.keys.contains(where: { !ids.contains($0) }) {
        drafts.drafts = drafts.drafts.filter { ids.contains($0.key) }
      }
    }
    if display?.cards != next.cards || display?.phases != next.phases
      || display?.readOnly != next.readOnly
    {
      requests?.refresh(state: state, actions: source.actions)
    }
    display = next
    let target = next.enabled ? model.shortcutTarget : nil
    if target != shortcut {
      shortcut = target
      source.onShortcutChange?(target)
    }
    show(model, target: target)
  }
  private func show(_ model: DecisionDockModel, target: DecisionShortcutTarget?) {
    if model.state.decisions.isEmpty {
      (content, requestList, isHidden) = (nil, nil, true)
      return
    }
    isHidden = false
    let ctx = context.decisionApproveShortcut(
      target, on: .dock, owner: context.commandReturnOwner
    ).setting(\.decisionIDPrefix, "dock-")
    describeContent(model.headline)
    identify("decision-dock")
    if ctx.usesCompactHeightComposer {
      requestList = nil
      let cards = model.state.pendingDecisions
      let selection = cards.count == 1 ? cards.first?.id : nil
      let review = ContentAction("Review", symbol: "hand.raised.fill", in: ctx) { [weak self] in
        self?.open(selection)
      }
      review.describeContent(model.headline)
      content = review.named("decision-dock-review")
      return
    }
    let body =
      model.dockCards.isEmpty
      ? summary(model, in: ctx)
      : (model.isExpanded ? expandedView(model, in: ctx) : compact(model, in: ctx))
    if !model.isExpanded || model.dockCards.count < 2 { requestList = nil }
    content = vCol(0, insets: .init(top: Theme.Spacing.small), [body])
  }
  private func summary(_ model: DecisionDockModel, in ctx: NativeViewContext) -> NativeView {
    let detail = model.aboveCount == 1 ? "Answer it above" : "Answer them above"
    let row = NativeStack.iconRow(
      contentIcon("arrow.up", color: Theme.brandAccent.resolve(in: ctx)),
      contentLabel(
        "\(model.headline) · \(detail)", font: Theme.Typography.section, color: .secondaryText,
        lines: 1),
      spacing: Theme.Spacing.small,
      insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small),
      alignment: .fill)
    row.backdrop = ThemeBackdrop(.card(), in: ctx, radius: Theme.Radius.large)
    return row.named("decision-dock-summary")
  }
  private func header(_ model: DecisionDockModel, in ctx: NativeViewContext) -> NativeView {
    let action: NativeView
    if model.isExpanded {
      action = ContentAction("Collapse", symbol: "chevron.down", in: ctx) { [weak self] in
        self?.expansion = .closed
        self?.refresh()
      }.named("decision-dock-collapse")
    } else {
      let button = ContentAction("Show all", symbol: "chevron.up", in: ctx) { [weak self] in
        self?.open(nil)
      }
      button.explain("Lists every request with the selected one in full")
      action = button.named("decision-dock-expand")
    }
    return NativeStack.spread(
      contentLabel(model.dockHeadline, font: Theme.Typography.section, color: .secondaryText)
        .named("decision-dock-headline"), [action], alignment: .fill)
  }
  private func compact(_ model: DecisionDockModel, in ctx: NativeViewContext) -> NativeView {
    let stack = vCol(Theme.Spacing.extraSmall, insets: .init(Theme.Spacing.small), [])
    stack.backdrop = ThemeBackdrop(.card(), in: ctx, radius: Theme.Radius.large)
    if model.dockCards.count > 1 || model.aboveCount > 0 { stack.append(header(model, in: ctx)) }
    for (index, card) in model.compactCards.enumerated() {
      if index > 0 { stack.append(contentDivider()) }
      stack.append(row(card, model: model, showsActions: true).makeView(in: ctx))
    }
    if model.hiddenCount > 0, ctx.layoutWidth != .compact {
      stack.append(contentDivider())
      stack.append(
        ContentAction("Show \(model.hiddenCount) more", in: ctx) { [weak self] in self?.open(nil) }
          .named("decision-dock-show-more"))
    }
    return stack
  }
  private func expandedView(_ model: DecisionDockModel, in ctx: NativeViewContext) -> NativeView {
    let stack = vCol(Theme.Spacing.small, [header(model, in: ctx)])
    if model.dockCards.count > 1 { stack.append(list(model, in: ctx)) }
    if let card = model.selected, let source {
      let height =
        ctx.layoutWidth == .compact ? Theme.Control.compactDockHeight : Theme.Control.dockHeight
      stack.append(
        NativeScrollPane(
          content: model.fullCard(card, actions: source.actions, in: ctx), maximumHeight: height
        ).named("decision-dock-scroll"))
    }
    return stack
  }
  private func list(_ model: DecisionDockModel, in ctx: NativeViewContext) -> NativeView {
    let stack = vCol(0, [])
    stack.backdrop = ThemeBackdrop(.card(), in: ctx, radius: Theme.Radius.large)
    let selected = model.selected?.id
    let rows = model.dockCards.map {
      row($0, model: model, showsActions: false, selected: selected)
    }
    let list = DecisionRequestList(rows: rows)
    if platformValue(mac: ctx.dynamicTypeSize != .large || ctx.layoutWidth == .compact, ios: false)
    {
      let column = vCol(
        Theme.Spacing.tiny, insets: .init(Theme.Spacing.extraSmall),
        rows.map { $0.makeView(in: ctx) })
      stack.append(NativeScrollPane(content: column, maximumHeight: 156))
    } else {
      if let requestList {
        requestList.apply(list, in: ctx)
      } else {
        requestList = list.makeView(in: ctx)
      }
      if let requestList { stack.append(requestList) }
    }
    stack.describeContent("Requests")
    return stack.named("decision-dock-list")
  }
  private func row(
    _ card: DecisionCard, model: DecisionDockModel, showsActions: Bool, selected: String? = nil
  ) -> DecisionSummaryRow {
    DecisionSummaryRow(
      card: card, phase: model.state.phase(of: card),
      context: card.isMirrored ? nil : model.context(for: card),
      canRespond: showsActions
        && model.canRespond(card, hasResponder: source?.actions.respond != nil),
      showsActions: showsActions, isSelected: selected == card.id,
      act: { [weak self] in self?.source?.actions.respond?(card, $0) },
      open: { [weak self] in self?.open(card.id) })
  }
  private func open(_ id: String?) {
    guard let source else { return }
    guard context.layoutWidth == .compact else {
      (selectedID, expansion) = (id ?? display?.selected, .open)
      refresh()
      return
    }
    guard sheet == nil else { return }
    #if os(iOS)
      window?.endEditing(true)
    #endif
    sheet = context.presentSheet(
      platformValue(mac: "Requests", ios: ""), size: CGSize(width: 580, height: 560),
      showsDone: false,
      onDismiss: { [weak self] in
        self?.sheet = nil
        self?.requests = nil
      },
      content: { values in
        let sheet = DecisionSheetControl(
          state: source.state, actions: source.actions, selection: id, close: values.dismiss,
          in: values)
        requests = sheet
        return sheet
      })
  }
}
nonisolated enum DecisionSurface: Hashable, Sendable {
  case inline, dock
}
nonisolated struct DecisionShortcutTarget: Hashable, Sendable {
  let cardID: String
  let surface: DecisionSurface
}
nonisolated struct InlineDecisionPlacement: Hashable, Sendable {
  var card: CGRect
  var viewport: CGRect
}
nonisolated struct InlineDecisionVisibility: Hashable, Sendable {
  var onScreen: Set<String> = []
  var approvable: Set<String> = []
  static let minimumVisible: CGFloat = 88
  static func isOnScreen(_ placement: InlineDecisionPlacement, wasOnScreen: Bool) -> Bool {
    let (top, bottom) = (placement.viewport.minY, placement.viewport.maxY)
    guard bottom > top, placement.card.height > 0 else { return false }
    let visible = min(placement.card.maxY, bottom) - max(placement.card.minY, top)
    guard visible > 0 else { return false }
    let fraction = wasOnScreen ? 0.2 : 0.5
    let sliver = min(placement.card.height, wasOnScreen ? minimumVisible / 4 : minimumVisible)
    return visible >= max(min(placement.card.height, bottom - top) * fraction, sliver)
  }
}
/// Coordinates which inline decision cards are currently visible for one conversation.
@Observable
public final class DecisionSurfaces {
  private(set) var visibility = InlineDecisionVisibility()
  @ObservationIgnored private var reported = InlineDecisionVisibility()
  @ObservationIgnored private var awaitsLayoutEnd = false
  /// Creates an empty tracker.
  public init() {}
  func report(_ cardID: String, isOnScreen: Bool, showsApprove: Bool) {
    if isOnScreen { reported.onScreen.insert(cardID) } else { reported.onScreen.remove(cardID) }
    if isOnScreen, showsApprove {
      reported.approvable.insert(cardID)
    } else {
      reported.approvable.remove(cardID)
    }
    guard reported != visibility, !awaitsLayoutEnd else { return }
    awaitsLayoutEnd = true
    MainRunLoop.perform { [weak self] in MainActor.assumeIsolated { self?.layoutEnded() } }
  }
  func layoutEnded() {
    awaitsLayoutEnd = false
    guard reported != visibility else { return }
    #if DEBUG
      LoopProbe.record(
        "decision visibility", tag: probeTag, "on screen \(reported.onScreen.sorted())")
    #endif
    visibility = reported
  }
  #if DEBUG
    private var probeTag: Int { Int(UInt(bitPattern: ObjectIdentifier(self).hashValue) % 10_000) }
  #endif
}
extension NativeViewContext {
  private enum SurfacesKey: NativeContextKey { static let defaultValue: DecisionSurfaces? = nil }
  /// Coordinates inline and docked requests so only one surface handles each approval.
  public var decisionSurfaces: DecisionSurfaces? {
    get { self[SurfacesKey.self] }
    set { self[SurfacesKey.self] = newValue }
  }
  func decisionApproveShortcut(
    _ target: DecisionShortcutTarget?, on surface: DecisionSurface, owner: CommandReturnOwner?
  ) -> NativeViewContext {
    decisionApproveShortcut(target?.cardID, isLive: owner != .send && target?.surface == surface)
  }
}
final class InlineDecisionReporter: NativeSlot {
  private let cardID: String
  private let showsApprove: Bool
  private let surfaces: DecisionSurfaces?
  private let viewport: TranscriptTableViewport?
  private let observation = NativeObservation()
  private var isOnScreen = false
  init(_ card: NativeView, id: String, showsApprove: Bool, in context: NativeViewContext) {
    (cardID, self.showsApprove, surfaces, viewport) = (
      id, showsApprove, context.decisionSurfaces, context.transcriptTableViewport
    )
    super.init(frame: .zero)
    content = card
    attachmentDidChange = { [weak self] attached in
      guard let self else { return }
      if attached {
        self.observation.observe { [weak self] in self?.report() }
      } else {
        self.observation.cancel()
        self.publish(false)
      }
    }
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  override func arrange(in rect: CGRect) {
    super.arrange(in: rect)
    report()
  }
  private func report() {
    guard isAttachedToWindow, surfaces != nil else { return }
    let visible = viewport?.footer
    var ancestor = parentView
    while let parent = ancestor {
      if let visible, parent is TranscriptPieceSlot {
        publish(
          InlineDecisionVisibility.isOnScreen(
            .init(card: convert(bounds, to: parent), viewport: visible), wasOnScreen: isOnScreen))
        return
      }
      #if os(macOS)
        let isScroll = parent is NSClipView
      #else
        let isScroll = parent is UIScrollView
      #endif
      if isScroll {
        publish(
          InlineDecisionVisibility.isOnScreen(
            .init(card: convert(bounds, to: parent), viewport: parent.bounds),
            wasOnScreen: isOnScreen))
        return
      }
      ancestor = parent.parentView
    }
    publish(false)
  }
  private func publish(_ visible: Bool) {
    guard visible != isOnScreen else { return }
    isOnScreen = visible
    surfaces?.report(cardID, isOnScreen: visible, showsApprove: showsApprove)
  }
}
private final class DecisionSheetControl: NativeSlot {
  var onSelect: ((String?) -> Void)?
  private var state: ConversationViewState
  private var actions: ConversationActions
  private var selection: String?
  private let close: @MainActor () -> Void
  private var values: NativeViewContext
  init(
    state: ConversationViewState, actions: ConversationActions, selection: String?,
    close: @escaping @MainActor () -> Void, in context: NativeViewContext
  ) {
    (self.state, self.actions, self.selection, self.close) = (state, actions, selection, close)
    values = context.setting(\.decisionIDPrefix, "sheet-")
    values.decisionDrafts = context.decisionDrafts ?? DecisionDrafts()
    super.init(frame: .zero)
    values.presentationAnchor = self
    identify("decision-sheet")
    showSelection()
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  func refresh(state: ConversationViewState, actions: ConversationActions) {
    (self.state, self.actions) = (state, actions)
    let pending = state.pendingDecisions
    if pending.isEmpty {
      close()
      return
    }
    if let selection, !pending.contains(where: { $0.id == selection }) {
      select(nil)
    } else {
      showSelection()
    }
  }
  private func select(_ id: String?) {
    selection = id
    onSelect?(id)
    showSelection()
  }
  private func showSelection() {
    let model = DecisionDockModel(
      state: state, selectedID: selection, isExpanded: true, layoutWidth: .compact)
    let header = hRow(
      Theme.Spacing.small,
      insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small),
      alignment: .fill, [])
    if selection != nil {
      header.append(
        ContentAction("Requests", symbol: "chevron.backward", in: values) { [weak self] in
          self?.select(nil)
        }.named("decision-sheet-back"))
    }
    let card = model.cards.first { $0.id == selection }
    header.append(
      contentLabel(
        card.map { DecisionSummary($0).plain } ?? "Requests", font: values.font(.headline), lines: 1
      ), share: 1)
    header.append(ContentAction("Done", in: values, action: close).named("decision-sheet-done"))
    let stack = vCol(Theme.Spacing.small, [header])
    if selection == nil {
      let rows = model.cards.map { item in
        DecisionSummaryRow(
          card: item, phase: state.phase(of: item), context: model.context(for: item),
          canRespond: false, showsActions: false, act: { _ in },
          open: { [weak self] in self?.select(item.id) })
      }
      stack.append(DecisionRequestList(rows: rows, sheet: true).makeView(in: values), share: 1)
    } else if let card {
      let section = vCol(
        0, insets: .init(Theme.Spacing.compactGutter),
        [model.fullCard(card, actions: actions, in: values)])
      stack.append(NativeScrollPane(content: section), share: 1)
    } else {
      stack.append(
        contentCaption(
          "Request answered. This request is no longer waiting for you.",
          symbol: "checkmark.circle", in: values))
    }
    #if os(iOS)
      if values.transcriptAppearance.isCLI {
        stack.backgroundColor = values.cliPalette.canvas.color
      }
    #endif
    content = stack
  }
}
func decisionReviewScreen(
  card: DecisionCard, phase: DecisionPhase, isReadOnly: Bool, context: String?,
  respond: ((DecisionResponse) -> Void)?,
  validate: (([String: ElicitationValue]) -> DecisionFormProblem?)?,
  draft: NativeValue<FormDraft>, close: @escaping @MainActor () -> Void, in values: NativeViewContext
) -> NativeView {
  let stack = vCol(Theme.Spacing.small, insets: .init(Theme.Spacing.compactGutter), [])
  stack.backdrop = ThemeBackdrop(.canvas, in: values)
  var wraps = true
  let cardView = NativeSlot()
  func refresh() {
    let env = values.setting(\.decisionIDPrefix, "review-")
      .setting(\.decisionCodeLayout, .fullScreen(wraps: wraps))
    cardView.content = DecisionCardView(
      card: card, phase: phase, isReadOnly: isReadOnly, context: context, respond: respond,
      validate: validate, draft: draft
    ).makeView(in: env)
  }
  let button = NativeButton(
    "Scroll long lines", symbol: "arrow.left.and.right.text.vertical", id: "decision-review-wrap",
    iconOnly: true)
  button.onPress = { [weak button] in
    wraps.toggle()
    let title = wraps ? "Scroll long lines sideways" : "Wrap long lines"
    button?.setHelp(title)
    button?.setTitle(title)
    button?.setSymbol(wraps ? "arrow.left.and.right.text.vertical" : "text.append")
    refresh()
  }
  let header = hRow(
    Theme.Spacing.small, alignment: .fill,
    [ContentAction("Done", in: values, action: close).named("decision-review-done")])
  header.append(
    contentLabel(DecisionSummary(card).plain, font: values.font(.headline), lines: 1), share: 1)
  header.append(button)
  stack.append(header)
  stack.append(NativeScrollPane(content: cardView), share: 1)
  refresh()
  return stack.named("decision-review")
}
