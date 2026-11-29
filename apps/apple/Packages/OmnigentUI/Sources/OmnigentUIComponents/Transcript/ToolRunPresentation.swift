import Foundation
import SwiftUI

/// One line of a tool run the reader watched. A summary and its first execution have distinct IDs.
nonisolated enum ToolRunFragment: Hashable, Sendable {
  case summary([ToolEntry])
  case execution(ToolEntry)

  var id: String {
    switch self {
    case .summary(let entries): "tool-summary:\(entries.first?.id ?? "")"
    case .execution(let entry): "tool:\(entry.id)"
    }
  }

  var entries: [ToolEntry] {
    switch self {
    case .summary(let entries): entries
    case .execution(let entry): [entry]
    }
  }
}

/// Remembers the runs this transcript saw live so completing a call or receiving the final
/// reply updates its status in place. A newly opened transcript can still fold old turns.
nonisolated struct ToolRunPresentation {
  private var watched: Set<String> = []
  private var starts: [String: Date] = [:]
  private var finishes: [String: Date] = [:]

  mutating func segments(
    for rows: [Row], timestamps: [String: Date], isRunning: Bool, closesLastTurn: Bool = false,
    now: Date = Date()
  ) -> [TurnSegment] {
    let items = TranscriptLayout.items(for: rows)
    if !closesLastTurn,
      case .tools(let id, let entries) = items.last(where: { !$0.isActivityMarker }),
      isRunning || entries.contains(where: { $0.call?.isStreaming == true && $0.isRunning })
    {
      watched.insert(id)
    }
    let presented = items.flatMap { item -> [TranscriptItem] in
      guard case .tools(let id, let entries) = item else { return [item] }
      let tail = watched.contains(id)
      guard tail || entries.contains(where: { $0.isPersistent }) else { return [item] }
      let timed = entries.map { timedEntry($0, timestamps: timestamps, watching: tail, now: now) }
      return Self.fragments(timed, showsTail: tail).map {
        .toolFragment($0)
      }
    }
    return TurnLayout.segments(presented, isRunning: isRunning, closesLastTurn: closesLastTurn)
  }

  /// Prefer a pair of server timestamps. A call observed live also has a local receipt clock,
  /// used at both ends when the server did not timestamp the pair.
  private mutating func timedEntry(
    _ initial: ToolEntry, timestamps: [String: Date], watching: Bool, now: Date
  ) -> ToolEntry {
    guard let call = initial.call else { return initial }
    var entry = initial
    if watching, initial.isRunning, initial.result == nil, starts[call.id] == nil {
      starts[call.id] = now
    }
    if let result = initial.result {
      if call.createdAt != nil, result.createdAt != nil { return entry }
      if let start = timestamps[call.id], let finish = timestamps[result.id] {
        entry.call?.createdAt = start
        entry.result?.createdAt = finish
        return entry
      }
      guard let start = starts[call.id] else { return entry }
      if finishes[call.id] == nil { finishes[call.id] = now }
      entry.call?.createdAt = start
      entry.result?.createdAt = finishes[call.id]
    } else if call.createdAt == nil {
      entry.call?.createdAt = timestamps[call.id] ?? starts[call.id]
    }
    return entry
  }

  /// The web's three-call live tail. An earlier call still running or routing a session stays
  /// on its own line. Only contiguous older calls share a summary.
  static func fragments(
    _ entries: [ToolEntry], showsTail: Bool
  ) -> [ToolRunFragment] {
    let tailStart = showsTail ? max(0, entries.count - 3) : entries.count
    var result: [ToolRunFragment] = []
    var older: [ToolEntry] = []
    for (index, entry) in entries.enumerated() {
      if index >= tailStart || entry.isPersistent || (showsTail && entry.isRunning) {
        if !older.isEmpty {
          result.append(.summary(older))
          older.removeAll(keepingCapacity: true)
        }
        result.append(.execution(entry))
      } else {
        older.append(entry)
      }
    }
    if !older.isEmpty { result.append(.summary(older)) }
    return result
  }
}

extension ToolEntry {
  nonisolated fileprivate var isPersistent: Bool {
    guard let name = call?.activity?.title else { return false }
    if SmartRoutingPlan.toolNames.contains(name) { return true }
    let nameWithoutServer = JournalWrite.ownTool(name)
    if nameWithoutServer == "sys_session_send" { return true }
    guard nameWithoutServer == "sys_session_message" || nameWithoutServer == "sys_session_create",
      let activity = call?.activity
    else { return false }
    let input = CLIToolArguments(activity.detail("arguments") ?? activity.summary)
    guard input.value(["message"]) != nil else { return false }
    if nameWithoutServer == "sys_session_message" { return input.value(["session_id"]) != nil }
    let placements = ["same_host", "host", "managed"]
    guard let placement = input.value(["placement"]), placements.contains(placement),
      let output = result?.activity?.detail("output") ?? result?.text
    else { return false }
    return CLIToolArguments(output).value(["conversation_id"]) != nil
  }
}

struct ToolRunFragmentView: View {
  let fragment: ToolRunFragment

  var body: some View {
    switch fragment {
    case .summary(let entries): ToolGroupView(entries: entries, summarizesSingleCall: true)
    case .execution(let entry): ToolRowView(entry: entry)
    }
  }
}

extension TranscriptView {
  /// The transcript after turn folding.
  static func segments(for state: ConversationViewState) -> [TurnSegment] {
    var toolRuns = ToolRunPresentation()
    return toolRuns.segments(
      for: state.rows, timestamps: state.timestamps, isRunning: state.header.status == .running)
  }
}
