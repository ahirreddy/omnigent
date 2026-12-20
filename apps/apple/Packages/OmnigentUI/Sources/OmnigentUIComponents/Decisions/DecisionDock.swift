public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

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
