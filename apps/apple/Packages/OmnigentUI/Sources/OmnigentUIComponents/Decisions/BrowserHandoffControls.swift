public import SwiftUI

/// The current conversation can open a typed handoff request in its own tab.
public struct DecisionBrowserAction: Sendable {
  let open: @MainActor @Sendable (String) -> Void

  /// Opens a request by its elicitation id.
  public init(_ open: @escaping @MainActor @Sendable (String) -> Void) { self.open = open }
}

extension EnvironmentValues {
  /// Opens the pending request's existing browser tab in the current app.
  @Entry public var openDecisionBrowser: DecisionBrowserAction?
}

struct BrowserHandoffControls: View {
  let card: DecisionCard
  let canRespond: Bool
  let act: (DecisionResponse) -> Void
  @Environment(\.openDecisionBrowser) private var open
  @Environment(\.decisionIDPrefix) private var idPrefix

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack { buttons }
      VStack(alignment: .leading) { buttons }
    }
  }

  @ViewBuilder private var buttons: some View {
    if let open {
      Button("Open Browser") { open.open(card.id) }
        .accessibilityIdentifier("\(idPrefix)handoff-open-\(card.id)")
    }
    Button("Done") { act(.approve) }
      .disabled(!canRespond)
      .accessibilityIdentifier("\(idPrefix)approval-approve-\(card.id)")
    Button("I Can’t") { act(.decline) }
      .disabled(!canRespond)
      .accessibilityIdentifier("\(idPrefix)approval-decline-\(card.id)")
  }
}
