import OmnigentPlatform

#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import Observation

  @testable import OmnigentUIComponents

  /// Everything a card sent, and every link it opened.
  @MainActor
  final class DecisionResponseLog {
    var responses: [DecisionResponse] = []
    var openedURLs: [URL] = []
    var validator: (([String: ElicitationValue]) -> DecisionFormProblem?)?

    var respond: (DecisionResponse) -> Void {
      { [self] in responses.append($0) }
    }
  }

  /// A card's inputs, which a test changes as the app's store would.
  @MainActor @Observable
  final class DecisionCardModel {
    var phase: DecisionPhase
    var isReadOnly: Bool

    init(phase: DecisionPhase = .pending, isReadOnly: Bool = false) {
      self.phase = phase
      self.isReadOnly = isReadOnly
    }
  }

  /// One card as a screen hosts it.
  struct DecisionCardScreen {
    let card: DecisionCard
    let model: DecisionCardModel
    let log: DecisionResponseLog
    var style = DecisionCardStyle.full
    var context: String?
    var layoutWidth = LayoutWidth.regular
    var responds = true

    func makeView(in parent: NativeViewContext = .init()) -> NSView {
      var values = parent
      values.layoutWidth = layoutWidth
      values.openURL = { [log] url in log.openedURLs.append(url) }
      let slot = DecisionTestSurface {
        DecisionCardView(
          card: card, phase: model.phase, isReadOnly: model.isReadOnly, style: style,
          context: context, respond: responds ? log.respond : nil, validate: log.validator
        )
      } show: { input, root in
        if let content = root.content {
          input.update(content, in: values)
        } else {
          root.content = input.makeView(in: values)
        }
      }
      let stack = NativeStack(insets: .init(16), views: [slot])
      stack.appendSpace()
      return stack
    }
  }

  extension DecisionCard {
    /// A pending approval in one session, with only what a test cares about.
    static func sample(
      id: String = "card", title: String = "Approval requested", detail: String = "",
      kind: DecisionKind = .approval, permissions: PermissionOptions = PermissionOptions(),
      policyName: String? = nil, acceptsFeedback: Bool = false, answered: Bool = false,
      message: String? = nil, toolInput: String? = nil, targetSessionId: String? = nil
    ) -> DecisionCard {
      DecisionCard(
        id: id, carryingSessionId: "session", targetSessionId: targetSessionId, title: title,
        detail: detail, kind: kind, permissions: permissions, policyName: policyName,
        acceptsFeedback: acceptsFeedback, answered: answered, message: message,
        toolInput: toolInput)
    }

    /// A pending command approval.
    static func command(
      _ line: String = "cargo test", id: String = "card", permissions: PermissionOptions? = nil,
      acceptsFeedback: Bool = false
    ) -> DecisionCard {
      var options = permissions ?? PermissionOptions()
      options.command = options.command ?? CommandApproval(command: line)
      return sample(
        id: id, detail: line, permissions: options, acceptsFeedback: acceptsFeedback)
    }
  }
#else
  import UIKit
#endif

/// Pass store changes through the existing renderer so keyboard focus and drafts survive updates.
@MainActor final class DecisionTestSurface: NativeSlot {
  private let updates = NativeObservation()

  init<Input>(
    _ input: @escaping @MainActor () -> Input,
    show: @escaping @MainActor (Input, DecisionTestSurface) -> Void
  ) {
    super.init(frame: .zero)
    updates.start(input) { [weak self] input in
      if let self { show(input, self) }
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
}
