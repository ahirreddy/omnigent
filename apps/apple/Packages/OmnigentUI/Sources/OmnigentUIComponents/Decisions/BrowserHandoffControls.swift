public import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The current conversation can open a typed handoff request in its own tab.
public struct DecisionBrowserAction: Sendable {
  let open: @MainActor @Sendable (String) -> Void

  /// Opens a request by its elicitation id.
  public init(_ open: @escaping @MainActor @Sendable (String) -> Void) { self.open = open }
}

extension NativeViewContext {
  /// Opens the pending request's existing browser tab in the current app.
  public var openDecisionBrowser: DecisionBrowserAction? {
    get { self[OpenDecisionBrowserOption.self] }
    set { self[OpenDecisionBrowserOption.self] = newValue }
  }

  private enum OpenDecisionBrowserOption: NativeContextKey {
    static let defaultValue: DecisionBrowserAction? = nil
  }
}

struct BrowserHandoffControls {
  let card: DecisionCard
  let canRespond: Bool
  let act: (DecisionResponse) -> Void
  func makeView(in context: NativeViewContext) -> NativeView {
    let row = FlowLayout(spacing: Theme.Spacing.small)
    let idPrefix = context.decisionIDPrefix
    if let open = context.openDecisionBrowser {
      row.addSubview(
        ContentAction("Open Browser", in: context) { open.open(card.id) }
          .named("\(idPrefix)handoff-open-\(card.id)"))
    }
    let enabled = context.setting(\.isEnabled, context.isEnabled && canRespond)
    row.addSubview(
      ContentAction("Done", in: enabled) { act(.approve) }
        .named("\(idPrefix)approval-approve-\(card.id)"))
    row.addSubview(
      ContentAction("I Can’t", in: enabled) { act(.decline) }
        .named("\(idPrefix)approval-decline-\(card.id)"))
    return row
  }
}
