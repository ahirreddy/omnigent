import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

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
