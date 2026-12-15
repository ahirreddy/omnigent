import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A message another session sent with `sys_session_message`, as the web shows it by default:
/// collapsed to "From @sender" and its first line until the reader opens it.
nonisolated enum SessionOrigin {
  /// Where the reader's open or closed choice for message `rowID` is kept.
  static func disclosureKey(_ rowID: String) -> String { "origin-\(rowID)" }

  /// The first non-blank line of `text`, which a collapsed message shows.
  static func preview(_ text: String) -> String {
    text.split(separator: "\n", omittingEmptySubsequences: false)
      .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
      .map(String.init) ?? ""
  }

  /// The sender's name as the line shows it: its title, "Untitled session" for a blank one.
  static func name(_ title: String?) -> String? {
    guard let title else { return nil }
    return title.isEmpty ? "Untitled session" : title
  }
}

/// "From @sender" over a message another session sent (the web's `SessionMessageOriginLine`).
/// The sender opens its session; one this app can't name reads "another session".
struct SessionOriginLine {
  let sessionID: String
  var verb = "From"
  var symbol = "arrow.turn.down.right"
  var identifier = "message-origin"
  var stacksRecipient = false

  func makeView(in context: NativeViewContext) -> NativeView {
    let actions = context.conversationActions
    let line = NativeStack(
      stacksRecipient ? .vertical : .horizontal, spacing: Theme.Spacing.tiny,
      alignment: stacksRecipient ? .start : .center)
    line.append(
      NativeStack(
        .horizontal, spacing: Theme.Spacing.tiny, alignment: .center,
        views: [
          contentIcon(symbol, size: 12),
          contentLabel(verb, font: context.font(.caption1), color: .secondaryText),
        ]))
    let name = SessionOrigin.name(actions.sessionTitle?(sessionID))
    if let name, let open = actions.openSession {
      let button = ContentAction("@\(name)", in: context) { open(sessionID) }
      button.explain("Open \(name)")
      line.append(button.named("\(identifier)-open-\(sessionID)"))
    } else {
      line.append(
        contentLabel(
          name.map { "@\($0)" } ?? "another session", font: context.font(.caption1),
          color: .secondaryText, lines: 1))
    }
    return line.named(identifier)
  }
}

struct SessionOriginHeader {
  let sessionID: String
  let collapse: @MainActor () -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    NativeStack(
      .horizontal, spacing: Theme.Spacing.medium, alignment: .center,
      views: [
        SessionOriginLine(sessionID: sessionID).makeView(in: context),
        ContentAction(
          "Collapse message", symbol: "chevron.up", iconOnly: true, in: context, action: collapse
        ).named("collapse-session-message"),
      ])
  }
}

struct CollapsedSessionMessage {
  let sessionID: String
  let preview: String
  let expand: @MainActor () -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    let line = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    line.append(SessionOriginLine(sessionID: sessionID).makeView(in: context))
    let button = ContentAction(preview, symbol: "chevron.right", in: context, action: expand)
    button.describeContent("Show message")
    button.explain(preview)
    line.append(button.named("expand-session-message"), share: 1)
    return line.named("collapsed-session-message")
  }
}

extension MessageRowView {
  /// Who VoiceOver says sent the message.
  var speaker: String {
    if row.originSessionId != nil { return "Another session said" }
    return decoration.showsAvatar ? "\(row.author ?? "Someone") said" : "You said"
  }
}
