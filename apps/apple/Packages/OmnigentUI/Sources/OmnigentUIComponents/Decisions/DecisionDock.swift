import Foundation
public import Observation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The dock's choices, kept out of the view so they can be tested.
struct DecisionDockModel {
  /// Rows shown before "Show N more".
  static let compactLimit = 3
  /// On a phone: one actionable request and the count.
  static let phoneCompactLimit = 1

  let state: ConversationViewState
  let selectedID: String?
  let isExpanded: Bool
  let layoutWidth: LayoutWidth
  /// The inline cards on screen; the dock leaves those to the transcript.
  var inline = InlineDecisionVisibility()

  /// Every card, unanswered first, so a pending card is always on top. The iPhone sheet lists
  /// these.
  var cards: [DecisionCard] {
    state.decisions.filter { !$0.answered } + state.decisions.filter(\.answered)
  }

  /// The cards the dock answers: every card except those on screen inline.
  var dockCards: [DecisionCard] { cards.filter { !inline.onScreen.contains($0.id) } }

  /// Pending cards answered inline right now.
  var aboveCount: Int { cards.count { inline.onScreen.contains($0.id) } }

  var compactLimit: Int { layoutWidth == .compact ? Self.phoneCompactLimit : Self.compactLimit }

  var compactCards: [DecisionCard] { Array(dockCards.prefix(compactLimit)) }

  var hiddenCount: Int { max(0, dockCards.count - compactLimit) }

  /// The selected dock card, else the first pending one.
  var selected: DecisionCard? {
    dockCards.first { $0.id == selectedID } ?? dockCards.first
  }

  var headline: String {
    let pending = state.pendingDecisions.count
    if pending == cards.count {
      return "\(pending) \(pending == 1 ? "request needs" : "requests need") you"
    }
    return "\(pending) of \(cards.count) requests \(pending == 1 ? "needs" : "need") you"
  }

  /// The headline, plus how many are answered above when the dock lists the rest.
  var dockHeadline: String {
    aboveCount == 0 ? headline : "\(headline) \u{00B7} \(aboveCount) above"
  }

  /// The agent, or "Subagent" for a card mirrored from a child session.
  func context(for card: DecisionCard) -> String? {
    if let child = SubagentGroup.context(for: card, in: state) { return child }
    return state.header.settings.map { HarnessAppearance(harness: $0.harness).label }
  }

  func canRespond(_ card: DecisionCard, hasResponder: Bool) -> Bool {
    guard hasResponder, !state.header.readOnly else { return false }
    switch state.phase(of: card) {
    case .pending, .failed: return true
    case .resolving, .answered: return false
    }
  }

  /// The one Approve that answers Command-Return, on whichever surface shows it: the selected
  /// approval when the dock is expanded, else the first pending approval whose Approve is in
  /// view, inline or in a dock row. Plan reviews never take it.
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
}

/// Pending and just-answered decision cards, docked above the composer so they can never be
/// scrolled out of view. The cards also stay inline in the transcript; while a card is on screen
/// there, the dock leaves it to the card and names it in one line ("1 request needs you · Answer
/// it above"), so a request never offers its actions twice.
///
/// Compact (the default): one line per request with the agent or session; simple approvals and
/// short questions are answered right there, anything substantial shows "Review". Expanded: a
/// selectable request list above the selected card in full. At compact width (iPhone) a request
/// opens in a native sheet instead. Drafts are shared with the inline cards.
public struct DecisionDock {
  fileprivate let state: ConversationViewState
  fileprivate let actions: ConversationActions

  var onShortcutChange: (@MainActor (DecisionShortcutTarget?) -> Void)?

  /// Creates the request surface for this conversation.
  public init(state: ConversationViewState, actions: ConversationActions) {
    self.state = state
    self.actions = actions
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
  private var shortcut: DecisionShortcutTarget?
  private var display: Display?
  private var visibility = InlineDecisionVisibility()
  private var sheet: NativeSheet?
  private weak var requests: DecisionSheetControl?
  private let drafts = DecisionDrafts()
  private let observation = NativeObservation()
  #if os(macOS)
    private var requestList: BoundControl<MacDecisionRequestList>?
  #else
    private var requestList: BoundControl<MobileDecisionRequestList>?
  #endif

  func apply(_ next: DecisionDock, in values: NativeViewContext) {
    if source?.state.header.id != next.state.header.id {
      sheet?.dismiss()
      sheet = nil
      requests = nil
      selectedID = nil
      expansion = .automatic
      display = nil
      drafts.drafts.removeAll()
    }
    source = next
    context = values
    context.presentationAnchor = self
    context.decisionDrafts = values.decisionDrafts ?? drafts
    context.conversationActions = next.actions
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
      owner: context.commandReturnOwner,
      width: context.layoutWidth, short: context.usesCompactHeightComposer,
      size: context.dynamicTypeSize, dark: context.isDark,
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
      content = nil
      requestList = nil
      isHidden = true
      return
    }
    isHidden = false
    let values = context.decisionApproveShortcut(
      target, on: .dock, owner: context.commandReturnOwner
    )
    .setting(\.decisionIDPrefix, "dock-")
    describeContent(model.headline)
    identify("decision-dock")
    if values.usesCompactHeightComposer {
      requestList = nil
      let cards = model.state.pendingDecisions
      let selection = cards.count == 1 ? cards.first?.id : nil
      let review = ContentAction("Review", symbol: "hand.raised.fill", in: values) { [weak self] in
        self?.open(selection)
      }
      review.describeContent(model.headline)
      content = review.named("decision-dock-review")
      return
    }
    let stack = NativeStack(insets: .init(top: Theme.Spacing.small))
    if model.dockCards.isEmpty {
      stack.append(summary(model, in: values))
    } else if model.isExpanded {
      stack.append(expandedView(model, in: values))
    } else {
      stack.append(compact(model, in: values))
    }
    if !model.isExpanded || model.dockCards.count < 2 { requestList = nil }
    content = stack
  }

  private func summary(_ model: DecisionDockModel, in values: NativeViewContext) -> NativeView {
    let row = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small))
    row.backdrop = ThemeBackdrop(.card(), in: values, radius: Theme.Radius.large)
    row.append(contentIcon("arrow.up", color: Theme.brandAccent.resolve(in: values)))
    let detail = model.aboveCount == 1 ? "Answer it above" : "Answer them above"
    row.append(
      contentLabel(
        "\(model.headline) · \(detail)", font: Theme.Typography.section,
        color: .secondaryText, lines: 1), share: 1)
    return row.named("decision-dock-summary")
  }

  private func header(_ model: DecisionDockModel, in values: NativeViewContext) -> NativeView {
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    row.append(
      contentLabel(model.dockHeadline, font: Theme.Typography.section, color: .secondaryText)
        .named("decision-dock-headline"), share: 1)
    if model.isExpanded {
      row.append(
        ContentAction("Collapse", symbol: "chevron.down", in: values) { [weak self] in
          self?.expansion = .closed
          self?.refresh()
        }.named("decision-dock-collapse"))
    } else {
      let button = ContentAction("Show all", symbol: "chevron.up", in: values) { [weak self] in
        self?.open(nil)
      }
      button.explain("Lists every request with the selected one in full")
      row.append(button.named("decision-dock-expand"))
    }
    return row
  }

  private func compact(_ model: DecisionDockModel, in values: NativeViewContext) -> NativeView {
    let stack = NativeStack(spacing: Theme.Spacing.extraSmall, insets: .init(Theme.Spacing.small))
    stack.backdrop = ThemeBackdrop(.card(), in: values, radius: Theme.Radius.large)
    if model.dockCards.count > 1 || model.aboveCount > 0 { stack.append(header(model, in: values)) }
    for (index, card) in model.compactCards.enumerated() {
      if index > 0 { stack.append(contentDivider()) }
      stack.append(row(card, model: model, showsActions: true).makeView(in: values))
    }
    if model.hiddenCount > 0, values.layoutWidth != .compact {
      stack.append(contentDivider())
      stack.append(
        ContentAction("Show \(model.hiddenCount) more", in: values) { [weak self] in self?.open(nil)
        }
        .named("decision-dock-show-more"))
    }
    return stack
  }

  private func expandedView(_ model: DecisionDockModel, in values: NativeViewContext) -> NativeView
  {
    let stack = NativeStack(spacing: Theme.Spacing.small, views: [header(model, in: values)])
    if model.dockCards.count > 1 { stack.append(list(model, in: values)) }
    if let card = model.selected, let source {
      let view = model.fullCard(card, actions: source.actions, in: values)
      let height =
        values.layoutWidth == .compact ? Theme.Control.compactDockHeight : Theme.Control.dockHeight
      stack.append(
        NativeScrollPane(content: view, maximumHeight: height).named("decision-dock-scroll"))
    }
    return stack
  }

  private func list(_ model: DecisionDockModel, in values: NativeViewContext) -> NativeView {
    let stack = NativeStack()
    stack.backdrop = ThemeBackdrop(.card(), in: values, radius: Theme.Radius.large)
    let selected = model.selected?.id
    #if os(macOS)
      let rows = model.dockCards.map {
        row($0, model: model, showsActions: false, selected: selected)
      }
      let list = MacDecisionRequestList(rows: rows)
      let scrollRows = values.dynamicTypeSize != .large || values.layoutWidth == .compact
      if scrollRows {
        let column = NativeStack(
          spacing: Theme.Spacing.tiny, insets: .init(Theme.Spacing.extraSmall),
          views: rows.map { $0.makeView(in: values) })
        stack.append(NativeScrollPane(content: column, maximumHeight: 156))
      }
    #else
      let list = MobileDecisionRequestList(
        cards: model.dockCards, model: model, selected: selected,
        sheet: false
      ) { [weak self] in self?.open($0) }
      let scrollRows = false
    #endif
    if !scrollRows {
      if let requestList {
        requestList.apply(list, in: values)
      } else {
        requestList = list.makeView(in: values)
      }
      if let requestList { stack.append(requestList) }
    }
    stack.describeContent("Requests")
    return stack.named("decision-dock-list")
  }

  private func row(
    _ card: DecisionCard, model: DecisionDockModel, showsActions: Bool,
    selected: String? = nil
  ) -> DecisionSummaryRow {
    DecisionSummaryRow(
      card: card, phase: model.state.phase(of: card),
      context: card.isMirrored ? nil : model.context(for: card),
      canRespond: showsActions
        && model.canRespond(card, hasResponder: source?.actions.respond != nil),
      showsActions: showsActions, isSelected: selected == card.id,
      act: { [weak self] response in self?.source?.actions.respond?(card, response) },
      open: { [weak self] in self?.open(card.id) })
  }

}

extension DecisionDockControl {
  private func open(_ id: String?) {
    guard let source else { return }
    if context.layoutWidth == .compact {
      guard sheet == nil else { return }
      #if os(iOS)
        window?.endEditing(true)
        let title = ""  // DecisionSheetControl provides its own navigation header.
      #else
        let title = "Requests"
      #endif
      sheet = context.presentSheet(
        title, size: CGSize(width: 580, height: 560), showsDone: false,
        onDismiss: { [weak self] in
          self?.sheet = nil
          self?.requests = nil
        },
        content: { values in
          let sheet = DecisionSheetControl(
            state: source.state, actions: source.actions, selection: id,
            close: values.dismiss, in: values)
          requests = sheet
          return sheet
        })
    } else {
      selectedID = id ?? display?.selected
      expansion = .open
      refresh()
    }
  }
}

extension DecisionDockModel {
  func fullCard(_ card: DecisionCard, actions: ConversationActions, in values: NativeViewContext)
    -> NativeView
  {
    DecisionCardView(
      card: card, phase: state.phase(of: card), isReadOnly: state.header.readOnly,
      context: card.isMirrored ? nil : context(for: card),
      respond: actions.respond.map { respond in { respond(card, $0) } },
      validate: actions.validateForm.map { validate in { validate(card, $0) } },
      draft: values.decisionDrafts?.binding(card.id)
    ).makeView(in: values)
  }
}

// One decision surface at a time. A pending request is answered from its inline card while that
// card is on screen, and from the dock otherwise; the dock then shows it as one summary line.

/// Where a pending request's actions are shown.
nonisolated enum DecisionSurface: Hashable, Sendable {
  /// The card inline in the transcript (or a sub-agent group's row).
  case inline
  /// The dock above the composer (or its iPhone sheet).
  case dock
}

/// The one Approve that answers Command-Return, and the surface that shows it.
nonisolated struct DecisionShortcutTarget: Hashable, Sendable {
  let cardID: String
  let surface: DecisionSurface
}

/// An inline card's frame and the part of its scroll view that isn't under a bar (the dock and
/// composer inset the scroll view), in the card's own coordinates.
nonisolated struct InlineDecisionPlacement: Hashable, Sendable {
  var card: CGRect
  var viewport: CGRect
}

/// The inline cards on screen, as the dock and the shortcut need them.
nonisolated struct InlineDecisionVisibility: Hashable, Sendable {
  var onScreen: Set<String> = []
  /// The on-screen cards whose inline surface shows Approve.
  var approvable: Set<String> = []

  /// Whether a card counts as on screen. It enters once half of it (or half the viewport, for a
  /// card taller than that) is visible, and leaves below a fifth, so the dock resizing as a card
  /// crosses the line never makes it flicker. A sliver never counts (``minimumVisible``): over a
  /// short viewport the dock collapsing would scroll the card away and bring it back, without end.
  /// - Parameters:
  ///   - placement: The card and its viewport.
  ///   - wasOnScreen: The card counted as on screen before this change.
  /// - Returns: Whether it is on screen now.
  static func isOnScreen(_ placement: InlineDecisionPlacement, wasOnScreen: Bool) -> Bool {
    let top = placement.viewport.minY
    let bottom = placement.viewport.maxY
    guard bottom > top, placement.card.height > 0 else { return false }
    let visible = min(placement.card.maxY, bottom) - max(placement.card.minY, top)
    guard visible > 0 else { return false }
    let fraction = wasOnScreen ? 0.2 : 0.5
    let sliver = min(placement.card.height, wasOnScreen ? minimumVisible / 4 : minimumVisible)
    return visible >= max(min(placement.card.height, bottom - top) * fraction, sliver)
  }

  /// Points of a card that must show before it counts as on screen: its title and a row of
  /// actions. A quarter as many keep it there.
  static let minimumVisible: CGFloat = 88
}

/// Tracks which inline decision cards are on screen for one conversation. Each card decides for
/// itself as layout places it; the dock reads ``visibility``, which takes the cards' answers
/// once the main thread is back at its run loop. A dock resizing inside the layout pass that
/// placed the cards would move them and be answered again, without that pass ever ending.
@Observable
public final class DecisionSurfaces {
  private(set) var visibility = InlineDecisionVisibility()
  /// The cards' latest answers, which layout may change many times before it is done.
  @ObservationIgnored private var reported = InlineDecisionVisibility()
  @ObservationIgnored private var awaitsLayoutEnd = false

  /// Creates an empty tracker.
  public init() {}

  /// Records whether an inline card is on screen, and whether it shows Approve when it is.
  func report(_ cardID: String, isOnScreen: Bool, showsApprove: Bool) {
    if isOnScreen {
      reported.onScreen.insert(cardID)
    } else {
      reported.onScreen.remove(cardID)
    }
    if isOnScreen, showsApprove {
      reported.approvable.insert(cardID)
    } else {
      reported.approvable.remove(cardID)
    }
    guard reported != visibility, !awaitsLayoutEnd else { return }
    awaitsLayoutEnd = true
    MainRunLoop.perform { [weak self] in
      MainActor.assumeIsolated { self?.layoutEnded() }
    }
  }

  /// Shows the dock what the cards last answered: layout is done placing them.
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
    /// A short tag for this conversation in loop reports.
    private var probeTag: Int {
      Int(UInt(bitPattern: ObjectIdentifier(self).hashValue) % 10_000)
    }
  #endif
}

extension NativeViewContext {
  private enum SurfacesKey: NativeContextKey {
    static let defaultValue: DecisionSurfaces? = nil
  }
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

/// Compare in the table row’s coordinate system so scrolling needs no re-layout of the card.
final class InlineDecisionReporter: NativeSlot {
  private let cardID: String
  private let showsApprove: Bool
  private let surfaces: DecisionSurfaces?
  private let viewport: TranscriptTableViewport?
  private let observation = NativeObservation()
  private var isOnScreen = false

  init(_ card: NativeView, id: String, showsApprove: Bool, in context: NativeViewContext) {
    cardID = id
    self.showsApprove = showsApprove
    surfaces = context.decisionSurfaces
    viewport = context.transcriptTableViewport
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
    guard contentIsAttached, surfaces != nil else { return }
    let visible = viewport?.footer
    var ancestor = contentParent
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
      ancestor = parent.contentParent
    }
    publish(false)
  }

  private func publish(_ visible: Bool) {
    guard visible != isOnScreen else { return }
    isOnScreen = visible
    surfaces?.report(cardID, isOnScreen: visible, showsApprove: showsApprove)
  }
}

struct DecisionSheet {
  let state: ConversationViewState
  let actions: ConversationActions
  @NativeValue var path: [String]
  let close: @MainActor () -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    let sheet = DecisionSheetControl(
      state: state, actions: actions, selection: path.last, close: close, in: context)
    sheet.onSelect = { selected in path = selected.map { [$0] } ?? [] }
    return sheet
  }
}

final class DecisionSheetControl: NativeSlot {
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
    self.state = state
    self.actions = actions
    self.selection = selection
    self.close = close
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
    self.state = state
    self.actions = actions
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
    let stack = NativeStack(spacing: Theme.Spacing.small)
    let header = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small))
    if selection != nil {
      header.append(
        ContentAction("Requests", symbol: "chevron.backward", in: values) { [weak self] in
          self?.select(nil)
        }.named("decision-sheet-back"))
    }
    let card = model.cards.first { $0.id == selection }
    let title = card.map { DecisionSummary($0).plain } ?? "Requests"
    header.append(contentLabel(title, font: values.font(.headline), lines: 1), share: 1)
    header.append(ContentAction("Done", in: values, action: close).named("decision-sheet-done"))
    stack.append(header)
    if selection == nil {
      stack.append(requestList(model), share: 1)
    } else if let card {
      let section = NativeStack(
        insets: .init(Theme.Spacing.compactGutter),
        views: [model.fullCard(card, actions: actions, in: values)])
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

  private func requestList(_ model: DecisionDockModel) -> NativeView {
    #if os(iOS)
      return MobileDecisionRequestList(cards: model.cards, model: model, selected: nil, sheet: true)
      { [weak self] in
        self?.select($0)
      }.makeView(in: values)
    #else
      let list = NativeStack(spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.medium))
      for card in model.cards {
        let row = DecisionSummaryRow(
          card: card, phase: state.phase(of: card), context: model.context(for: card),
          canRespond: false, showsActions: false, act: { _ in },
          open: { [weak self] in self?.select(card.id) })
        list.append(row.makeView(in: values))
      }
      return NativeScrollPane(content: list)
    #endif
  }
}

/// A large request on a phone, full screen: the whole payload unfolded, a button to switch
/// code between wrapping and scrolling sideways, and the card's own actions.
struct DecisionReviewScreen {
  let card: DecisionCard
  let phase: DecisionPhase
  let isReadOnly: Bool
  let context: String?
  let respond: ((DecisionResponse) -> Void)?
  let validate: (([String: ElicitationValue]) -> DecisionFormProblem?)?
  let draft: NativeValue<FormDraft>
  let close: () -> Void

  func makeView(in values: NativeViewContext) -> NativeView {
    let stack = NativeStack(
      spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.compactGutter))
    stack.backdrop = ThemeBackdrop(.canvas, in: values)
    var wraps = true
    let cardView = NativeSlot(frame: .zero)
    let header = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    let toggle = NativeSlot(frame: .zero)
    header.append(ContentAction("Done", in: values) { close() }.named("decision-review-done"))
    header.append(
      contentLabel(DecisionSummary(card).plain, font: values.font(.headline), lines: 1), share: 1)
    header.append(toggle)
    stack.append(header)
    stack.append(NativeScrollPane(content: cardView), share: 1)
    func refresh() {
      let environment = values.setting(\.decisionIDPrefix, "review-")
        .setting(\.decisionCodeLayout, .fullScreen(wraps: wraps))
      cardView.content = DecisionCardView(
        card: card, phase: phase, isReadOnly: isReadOnly,
        context: context, respond: respond, validate: validate, draft: draft
      ).makeView(in: environment)
    }
    let button = ContentAction(
      "Scroll long lines", symbol: "arrow.left.and.right.text.vertical",
      iconOnly: true, in: values
    ) {}
    button.invoke = { [weak button] in
      wraps.toggle()
      let title = wraps ? "Scroll long lines sideways" : "Wrap long lines"
      let symbol = wraps ? "arrow.left.and.right.text.vertical" : "text.append"
      button?.explain(title)
      button?.describeContent(title)
      #if os(macOS)
        button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      #else
        button?.configuration?.image = UIImage(systemName: symbol)
      #endif
      refresh()
    }
    toggle.content = button.named("decision-review-wrap")
    refresh()
    return stack.named("decision-review")
  }
}
