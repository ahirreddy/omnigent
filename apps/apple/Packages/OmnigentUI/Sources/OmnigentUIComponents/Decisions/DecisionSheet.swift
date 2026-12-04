import SwiftUI

/// The iPhone presentation: every request in a list, each opening the full card. Answering the
/// open request returns to the list, or closes the sheet when nothing else is waiting.
struct DecisionSheet: View {
  let state: ConversationViewState
  let actions: ConversationActions
  @Binding var path: [String]
  let close: () -> Void
  @Environment(DecisionDrafts.self) private var drafts: DecisionDrafts?

  #if os(iOS)
    @Environment(\.transcriptAppearance) private var appearance
    @Environment(\.cliPalette) private var palette

    private var canvas: Color? { appearance.isCLI ? palette.canvas.color : nil }
  #endif

  private var model: DecisionDockModel {
    DecisionDockModel(state: state, selectedID: path.last, isExpanded: true, layoutWidth: .compact)
  }

  var body: some View {
    NavigationStack(path: $path) {
      requestList
        .navigationTitle("Requests")
        .navigationDestination(for: String.self) { id in
          detail(id)
            #if os(iOS)
              .background(canvas)
            #endif
        }
        .toolbar {
          ToolbarItem(placement: .confirmationAction) {
            Button("Done", action: close).accessibilityIdentifier("decision-sheet-done")
          }
        }
    }
    .presentationDetents([.medium, .large])
    .presentationDragIndicator(.visible)
    #if os(macOS)
      // A narrow Mac window has no detents; a list on its own would collapse to no rows.
      .frame(minWidth: 480, minHeight: 560)
    #endif
    .environment(\.decisionIDPrefix, "sheet-")
    .accessibilityIdentifier("decision-sheet")
    .onChange(of: state.pendingDecisions.map(\.id)) { _, pending in
      if pending.isEmpty {
        close()
      } else if let open = path.last, !pending.contains(open) {
        path = []
      }
    }
  }

  @ViewBuilder private var requestList: some View {
    #if os(iOS)
      MobileDecisionRequestList(cards: model.cards, model: model, selected: nil, sheet: true) {
        path.append($0)
      }
      .background(canvas)
    #else
      List(model.cards) { card in
        NavigationLink(value: card.id) {
          SheetRow(card: card, phase: state.phase(of: card), context: model.context(for: card))
        }
        .accessibilityIdentifier("sheet-decision-select-\(card.id)")
      }
    #endif
  }

  @ViewBuilder private func detail(_ id: String) -> some View {
    if let card = model.cards.first(where: { $0.id == id }) {
      ScrollView {
        DecisionCardView(
          card: card, phase: state.phase(of: card), isReadOnly: state.header.readOnly,
          context: card.isMirrored ? nil : model.context(for: card),
          respond: actions.respond.map { respond in { respond(card, $0) } },
          validate: actions.validateForm.map { validate in { validate(card, $0) } },
          draft: drafts?.binding(card.id)
        )
        .padding(Theme.Spacing.compactGutter)
      }
      .navigationTitle(DecisionSummary(card).plain)
      #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
      #endif
    } else {
      ContentUnavailableView(
        "Request answered", systemImage: "checkmark.circle",
        description: Text("This request is no longer waiting for you."))
    }
  }
}

private struct SheetRow: View {
  let card: DecisionCard
  let phase: DecisionPhase
  let context: String?

  var body: some View {
    let summary = DecisionSummary(card)
    HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.small) {
      DecisionStateGlyph(card: card, phase: phase)
      VStack(alignment: .leading, spacing: Theme.Spacing.tiny) {
        SummaryText(summary: summary).lineLimit(2)
        if let secondary = [summary.secondary, context].compactMap(\.self).first {
          Text(secondary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
      }
    }
  }
}
