import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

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
