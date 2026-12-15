import Foundation
import OmnigentPlatform

/// Keeps the transcript's environment values stable across updates, as ``FocusedActionsRelay``
/// does for focused values: a new `ConversationActions` or `link handler` in the environment
/// would re-render every row that reads it on every streamed delta.
@MainActor
final class TranscriptEnvironmentRelay {
  private let relay = FocusedActionsRelay<ConversationActions>()
  private var openLink: (@MainActor (URL) -> Void)?

  /// Opens links through the latest actions' `openURL`, or the system when there is none.
  private(set) lazy var openURL: @MainActor (URL) -> Void = { [weak self] url in
    let open = self?.openLink ?? NativeViewContext().openURL
    open(url)
  }

  func context(in base: NativeViewContext) -> NativeViewContext {
    var context = base
    context.conversationActions = actions
    context.openURL = openURL
    context[TranscriptActionSource.self] = TranscriptActionSource(
      owner: ObjectIdentifier(self), generation: publications)
    return context
  }

  /// How many times new actions were published.
  var publications: Int { relay.publications }

  /// The actions ``publish(_:)`` last returned.
  private(set) var actions = ConversationActions()

  /// The actions to put in the environment: the last value while the same actions exist, with
  /// closures that call `actions`'.
  /// - Parameter actions: The current actions.
  /// - Returns: The stable actions.
  func publish(_ actions: ConversationActions) -> ConversationActions {
    openLink = actions.openURL
    self.actions = relay.publish(actions) ?? actions
    return self.actions
  }
}

/// Only handlers forwarded to the latest conversation can be kept across updates.
struct TranscriptActionSource: NativeContextKey, Equatable {
  static let defaultValue: Self? = nil
  let owner: ObjectIdentifier
  let generation: Int
}
