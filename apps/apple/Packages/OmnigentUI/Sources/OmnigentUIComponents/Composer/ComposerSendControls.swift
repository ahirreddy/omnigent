import SwiftUI

/// What Send does in the composer's current state, and why it cannot.
struct ComposerSendRules {
  let state: ComposerViewState
  let draft: String
  /// The host keeps a queue.
  let canQueue: Bool
  /// Touch has no Escape key to mention.
  var layout: ComposerLayoutStyle = .platformDefault

  private var offersQueue: Bool { canQueue && (!state.isRunning || state.canQueueWhileRunning) }

  private var firstContentScalar: Unicode.Scalar? {
    draft.unicodeScalars.first { !CharacterSet.whitespacesAndNewlines.contains($0) }
  }

  /// What Send does now.
  var intent: ComposerSendIntent {
    let regularIntent = ComposerSendIntent.resolve(
      isRunning: state.isRunning, canSteer: state.canSteer, hasQueue: !state.queue.isEmpty,
      canQueue: offersQueue, prefersSteer: state.prefersSteer)
    guard regularIntent != .send else { return .send }
    if state.attachments.isEmpty, state.mentions.isEmpty, state.reviewComments.isEmpty {
      let nativeSlash =
        state.configuration?.harness?.hasSuffix("-native") == true
        && firstContentScalar == "/"
        && draft.trimmingCharacters(in: .whitespacesAndNewlines)
          .range(of: #"^/[A-Za-z0-9][\w:-]*(\s|$)"#, options: .regularExpression) != nil
      if state.shellHint != nil || nativeSlash
        || ComposerTokens.command(in: draft, commands: state.slashCommands) != nil
      {
        return .send
      }
    }
    return regularIntent
  }

  /// The other choice while the agent works (⌥⌘Return and the Send button's menu).
  var alternative: ComposerSendIntent? {
    intent.alternative(canSteer: state.canSteer, canQueue: offersQueue)
  }

  /// Why nothing can be sent now, or `nil`.
  var sendBlockedReason: String? {
    if let reason = state.availability.reason { return reason }
    // A `/btw` answer holds the composer until it is closed, as on the web.
    if state.quickAnswer != nil { return "Close the quick answer to send." }
    // A shell command that can't go out keeps the draft; the hint under the card says why.
    if let refusal = state.shellHint?.refusal { return refusal }
    switch state.delivery {
    case .sending:
      // A message sent while another is on its way waits in the queue behind it.
      if state.purpose == .start { return "Starting session" }
      if state.isRunning { return "Sending" }
      if !canQueue || !hasContent { return "Sending" }
    case .uncertain: return "Check the conversation before sending again."
    case .idle, .failed: break
    }
    if state.attachments.contains(where: { $0.state.failureMessage != nil }) {
      return "Resolve the attachments that failed."
    }
    if state.attachments.contains(where: { if case .uploading = $0.state { true } else { false } })
    {
      return "Waiting for attachments to upload."
    }
    if !state.sendsWithoutText, firstContentScalar == nil,
      state.attachments.isEmpty, state.mentions.isEmpty, state.quotes.isEmpty,
      state.reviewComments.isEmpty
    {
      return state.purpose == .start ? "Enter a message to get started" : "Type a message."
    }
    return nil
  }

  /// Why `intent` cannot run now, or `nil`. A queued message takes the draft's files with it.
  /// - Parameter intent: The intent.
  /// - Returns: The reason.
  func blockedReason(for intent: ComposerSendIntent) -> String? {
    if let reason = sendBlockedReason { return reason }
    if state.isRunning, intent == .queue, !state.canQueueWhileRunning {
      return "This harness hasn't reported support for queued follow-ups."
    }
    return nil
  }

  /// The draft has text, files, `@` paths or quotes.
  var hasContent: Bool {
    state.sendsWithoutText || !draft.isEmpty || !state.attachments.isEmpty
      || !state.mentions.isEmpty || !state.quotes.isEmpty || !state.reviewComments.isEmpty
  }

  /// The placeholder, in the web's words: what needs the user first, why sending waits, or what
  /// a send does while a turn runs. The Mac's default one also names the keys ("↵ to send now,
  /// ⌥⌘↵ to queue for later", ⌘↵ with the Command-Return setting) and Esc while running.
  var placeholder: String {
    if let status = state.statusPlaceholder { return status }
    if state.purpose == .session, let reason = state.availability.reason { return reason }
    guard state.placeholder == ComposerViewState().placeholder else { return state.placeholder }
    let lead =
      switch state.isRunning ? intent : .send {
      case .steer: "Steer the agent"
      case .queue: "Send a follow-up (queued)"
      case .send: "Send a message"
      }
    guard layout != .touch else { return lead + "\u{2026}" }
    return "\(lead) \u{2014} \(keyHints)" + (state.isRunning ? ", Esc to stop" : "")
  }

  /// What Return does, then Option-Command-Return's alternative (or the newline key while idle).
  private var keyHints: String {
    let send = state.submitWithCommandReturn ? "\u{2318}\u{21B5}" : "\u{21B5}"
    let primary = "\(send) to \(Self.verb(intent))"
    if let alternative {
      return "\(primary), \u{2325}\u{2318}\u{21B5} to \(Self.verb(alternative))"
    }
    guard intent == .send else { return primary }
    let newline = state.submitWithCommandReturn ? "\u{21B5}" : "\u{21E7}\u{21B5}"
    return "\(primary), \(newline) for a new line"
  }

  private static func verb(_ intent: ComposerSendIntent) -> String {
    switch intent {
    case .send: "send"
    case .steer: "send now"
    case .queue: "queue for later"
    }
  }

  /// The Send button's accessibility label.
  func title(for intent: ComposerSendIntent) -> String {
    switch intent {
    case .send: state.purpose == .start ? "Start session" : "Send"
    case .steer: "Send now and steer"
    case .queue: canQueue ? "Queue after this turn" : "Send after this turn"
    }
  }
}

extension DeliveryState {
  /// Whether a send may start, were there something to send: not while an unclear send awaits
  /// review, and during a send only where the message can wait in the queue behind it.
  func acceptsSend(canQueue: Bool) -> Bool {
    switch self {
    case .idle, .failed: true
    case .sending: canQueue
    case .uncertain: false
    }
  }
}

/// Stop and Send. While the agent works Stop is always there, and Send says what it will do
/// ("Send now · steer" or "Queued · after this turn"); its menu offers the other choice. The
/// Mac's pill keeps Send in place as the draft crosses the empty boundary.
struct ComposerSendControls: View {
  let state: ComposerViewState
  let rules: ComposerSendRules
  let hasDraft: Bool
  let perform: (ComposerSendIntent) -> Void
  let interrupt: (@MainActor () -> Void)?
  var editor: ComposerEditorActions?
  @Environment(\.commandReturnOwner) private var commandReturnOwner
  @Environment(\.composerLayoutStyle) private var layout

  /// A pending request's Approve has Command-Return; Send gives it up and says so.
  private var approveOwnsCommandReturn: Bool { commandReturnOwner == .approve }

  var body: some View {
    let intent = rules.intent
    let send =
      layout == .card || !state.isRunning || hasDraft
      ? sendFace(intent) : nil
    let group = ComposerActionGroup(
      stop: state.isRunning ? stopFace : nil, send: send,
      caption: layout == .card && state.isRunning ? intent.label : nil,
      perform: perform, interrupt: interrupt, editor: editor)
    group
      #if os(iOS)
        .background {
          // Let the window arbitrate shortcuts with a pending approval and the focused text editor.
          ZStack {
            if let dictate = editor?.dictate {
              ComposerEditorShortcut(command: dictate.command, action: dictate.action)
              .disabled(editor?.dictateEnabled == false)
            }
            if let expand = editor?.expand {
              ComposerEditorShortcut(command: expand.command, action: expand.action)
            }
            if let stop = group.stop {
              Button(stop.title) { interrupt?() }
              .keyboardShortcut(".", modifiers: .command)
              .disabled(!stop.enabled)
            }
            if let send, !approveOwnsCommandReturn {
              Button(send.title) { perform(intent) }
              .keyboardShortcut(.return, modifiers: .command)
              .disabled(!send.enabled)
            }
          }
          .buttonStyle(.plain)
          .frame(width: 0, height: 0)
          .opacity(0)
          .accessibilityHidden(true)
          .allowsHitTesting(false)
        }
      #endif
  }

  private var stopFace: ComposerActionFace {
    ComposerActionFace(
      kind: .stop, title: "Stop", help: layout == .touch ? "Stop" : "Stop (Esc)",
      hint: "Stops the agent's current turn", busy: state.isStopping,
      enabled: interrupt != nil && !state.isStopping)
  }

  private func sendFace(_ intent: ComposerSendIntent) -> ComposerActionFace {
    let blocked = rules.blockedReason(for: intent)
    let alternative = rules.alternative.map {
      ComposerActionFace.Alternative(
        intent: $0, title: $0.label ?? rules.title(for: $0),
        enabled: rules.blockedReason(for: $0) == nil)
    }
    let title = rules.title(for: intent)
    var help = blocked ?? (intent.label ?? title)
    if blocked == nil, let other = alternative?.intent.label {
      help += ". Option-Command-Return: \(other)."
    }
    if approveOwnsCommandReturn { help += " Command-Return approves the request." }
    return ComposerActionFace(
      kind: .submit(intent), title: title, help: help, value: blocked,
      busy: state.delivery == .sending && blocked != nil, enabled: blocked == nil,
      alternative: alternative)
  }
}
