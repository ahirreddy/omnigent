import Foundation
import SwiftUI

/// An independent session's first task or a direct send, with the delivery outcome the result proves.
nonisolated struct OutboundSessionMessage {
  enum Status {
    case sending, sent, refused, unconfirmed

    var verb: String {
      switch self {
      case .sending: "Sending to"
      case .sent: "To"
      case .refused: "Not sent to"
      case .unconfirmed: "Could not confirm send to"
      }
    }

    var symbol: String {
      switch self {
      case .sending: "clock"
      case .sent: "arrow.turn.up.right"
      case .refused: "xmark.circle"
      case .unconfirmed: "exclamationmark.triangle"
      }
    }
  }

  let recipient: String
  let body: String
  let status: Status
  let error: String?

  func detail(expanded: Bool) -> String? {
    switch status {
    case .sent: expanded ? nil : SessionOrigin.preview(body)
    case .unconfirmed: "don't resend automatically"
    case .refused: error
    case .sending: nil
    }
  }

  func showsDuration(for entry: ToolEntry) -> Bool {
    status == .sending || (status != .sent && entry.result != nil)
  }

  private struct Input: Decodable {
    var message: String
    var sessionId: String?
    var placement: String?
  }

  private enum ReceiptKey: CodingKey { case queued, denied, delivery, error, reason }

  private struct Acknowledgement: Decodable {
    let outcome: (Status, String?)

    init(from decoder: any Decoder) throws {
      let fields = try decoder.container(keyedBy: ReceiptKey.self)
      let error = try fields.decodeIfPresent(String.self, forKey: .error)
      let denied = (try? fields.decode(Bool.self, forKey: .denied)) == true
      if denied || (try? fields.decode(String.self, forKey: .delivery)) == "refused" {
        let reason = try fields.decodeIfPresent(String.self, forKey: .reason)
        outcome = (.refused, error ?? reason)
      } else {
        let acknowledged = (try? fields.decode(Bool.self, forKey: .queued)) != nil
        outcome = (acknowledged && error == nil ? .sent : .unconfirmed, error)
      }
    }

  }

  private struct Handle: Decodable {
    var conversationId: String
    var initialMessage: Acknowledgement?
    var error: String?
  }

  private static let argumentsID = "session-message-input"
  private static let receiptID = "session-message-receipt"

  static func isMetadata(_ id: String) -> Bool { id == argumentsID || id == receiptID }

  init?(entry: ToolEntry) {
    guard let activity = entry.call?.activity, activity.kind == .toolCall,
      let tool = JournalWrite.ownTool(activity.title),
      tool == "sys_session_message" || tool == "sys_session_create",
      let input = Self.decode(Input.self, activity.detail(Self.argumentsID)),
      !input.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return nil }
    body = input.message
    let receipt = entry.result?.activity?.detail(Self.receiptID)
    if tool == "sys_session_create" {
      guard let placement = input.placement, ["same_host", "host", "managed"].contains(placement),
        let handle = Self.decode(Handle.self, receipt),
        !handle.conversationId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      else { return nil }
      recipient = handle.conversationId
      (status, error) =
        handle.initialMessage?.outcome ?? (
          handle.error == nil ? .sent : .unconfirmed, handle.error
        )
    } else {
      guard let session = input.sessionId,
        !session.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      else { return nil }
      recipient = session
      if let acknowledgement = Self.decode(Acknowledgement.self, receipt) {
        (status, error) = acknowledgement.outcome
      } else if let result = entry.result {
        status = .unconfirmed
        let output = result.activity?.detail("output") ?? result.text
        error = JournalWrite.reportsError(output) ? output : nil
      } else {
        status = entry.isInLiveTurn && entry.isRunning ? .sending : .unconfirmed
        error = nil
      }
    }
  }

  private static func decode<T: Decodable>(_ type: T.Type, _ source: String?) -> T? {
    guard let source else { return nil }
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    return try? decoder.decode(type, from: Data(source.utf8))
  }
}

struct OutboundSessionMessageRow: View {
  let entry: ToolEntry
  let message: OutboundSessionMessage
  @RowDisclosure private var disclosure

  var body: some View {
    let opened = disclosure.binding("outbound-\(entry.id)")
    let sent = message.status == .sent
    VStack(alignment: .leading, spacing: Theme.Spacing.small) {
      if sent {
        header(opened, stacked: false)
      } else {
        ViewThatFits(in: .horizontal) {
          header(opened, stacked: false)
          header(opened, stacked: true)
        }
      }
      if opened.wrappedValue {
        if let error = message.error { Text(error).font(.caption).foregroundStyle(.secondary) }
        MarkdownView(message.body)
      }
    }
    .padding(.horizontal, sent ? Theme.Spacing.medium : 0)
    .padding(.vertical, sent ? Theme.Spacing.small : Theme.Spacing.tiny)
    .overlay {
      if sent { RoundedRectangle(cornerRadius: Theme.Radius.medium).strokeBorder(.separator) }
    }
    .accessibilityIdentifier("outbound-session-message-\(entry.id)")
  }

  private func header(_ opened: Binding<Bool>, stacked: Bool) -> some View {
    let detail = message.detail(expanded: opened.wrappedValue)
    let layout =
      stacked
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: Theme.Spacing.tiny))
      : AnyLayout(HStackLayout(spacing: Theme.Spacing.small))
    return layout {
      SessionOriginLine(
        sessionID: message.recipient, verb: message.status.verb, symbol: message.status.symbol,
        identifier: "message-destination", stacksRecipient: stacked)
      Button {
        opened.wrappedValue.toggle()
      } label: {
        HStack(spacing: Theme.Spacing.tiny) {
          if let detail {
            Text(detail)
              .lineLimit(stacked && message.status == .unconfirmed ? nil : 1)
              .fixedSize(horizontal: false, vertical: true)
          }
          if message.showsDuration(for: entry) {
            ToolExecutionTime(entry: entry)
          }
          Image(systemName: opened.wrappedValue ? "chevron.up" : "chevron.right").font(.caption2)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(opened.wrappedValue ? "Hide message" : "Show message")
      .accessibilityValue(detail ?? "")
    }
  }

}
