public import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// One event from a session's stream, as it arrived.
nonisolated public struct ExecutionStreamEvent: Hashable, Sendable, Identifiable {
  /// Its place in the session's log, from 0.
  public var index: UInt64
  /// When it arrived.
  public var receivedAt: Date
  /// The event on one line.
  public var compact: String
  /// The event indented.
  public var pretty: String

  /// Its place in the log.
  public var id: UInt64 { index }

  /// Creates an event.
  /// - Parameters:
  ///   - index: Its place in the log.
  ///   - receivedAt: When it arrived.
  ///   - compact: One line.
  ///   - pretty: Indented.
  public init(index: UInt64, receivedAt: Date, compact: String, pretty: String) {
    self.index = index
    self.receivedAt = receivedAt
    self.compact = compact
    self.pretty = pretty
  }
}

/// What the execution logs show: the stored items, or the live stream's events.
enum ExecutionLogMode: Hashable, CaseIterable {
  case items
  case stream

  var title: String {
    switch self {
    case .items: "Items"
    case .stream: "SSE"
    }
  }
}

/// The live stream's events for one session (the web's SSE view of its execution logs panel):
/// numbered from the first kept, with the time each arrived, one line each until opened. New
/// events are read every second and the list follows the newest.
struct ExecutionStreamLogView {
  let sessionID: String
  let read: @MainActor (String, UInt64?) -> [ExecutionStreamEvent]
  static let limit = 500

  func makeView(in context: NativeViewContext) -> NativeView {
    let table = ExecutionLogList(stream: true, in: context)
    table.identify("execution-logs-stream")
    table.empty = contentCaption(
      "No SSE Events Yet\nEvents are captured while the agent runs.",
      symbol: "dot.radiowaves.left.and.right", in: context)
    table.follow { [weak table] in
      var events = [ExecutionStreamEvent]()
      while !Task.isCancelled {
        let incoming = read(sessionID, events.last?.index)
        if !incoming.isEmpty {
          events = Self.merged(events, incoming)
          table?.replace(
            events.map { event in
              .init(
                number: event.index &+ 1, timestamp: Self.time(event.receivedAt),
                compact: event.compact, pretty: event.pretty)
            })
        }
        do { try await Task.sleep(for: .seconds(1)) } catch { return }
      }
    }
    return table
  }

  static func merged(_ shown: [ExecutionStreamEvent], _ newer: [ExecutionStreamEvent])
    -> [ExecutionStreamEvent]
  {
    guard let first = newer.first else { return shown }
    let restarted = shown.last.map { first.index <= $0.index } ?? false
    return Array(((restarted ? [] : shown) + newer).suffix(limit))
  }

  /// "14:03:27.512", in the reader's time zone.
  static func time(_ date: Date) -> String { timeFormatter.string(from: date) }

  private static let timeFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "HH:mm:ss.SSS"
    return formatter
  }()
}
