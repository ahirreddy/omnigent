import Foundation
import SwiftUI

/// The clock alongside an execution. A completed call keeps the span between its two records.
struct ToolExecutionTime: View {
  let entry: ToolEntry

  var body: some View {
    ElapsedTimeline(start: entry.isRunning ? entry.call?.createdAt : nil) { now in
      if let duration = Self.duration(of: entry, now: now) {
        Text(verbatim: Self.label(duration))
          .font(.caption.monospacedDigit())
          .foregroundStyle(.secondary)
          .fixedSize()
      }
    }
  }

  nonisolated static func duration(of entry: ToolEntry, now: Date) -> TimeInterval? {
    guard let start = entry.call?.createdAt, start.timeIntervalSince1970 > 0,
      let end = entry.result?.createdAt ?? (entry.isRunning ? now : nil), end >= start
    else { return nil }
    return end.timeIntervalSince(start)
  }

  nonisolated static func label(_ seconds: TimeInterval) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "0ms" }
    if seconds < 1 { return "\(max(1, Int((seconds * 1_000).rounded())))ms" }
    if seconds < 10 {
      let tenths = Int((seconds * 10).rounded())
      return "\(tenths / 10).\(tenths % 10)s"
    }
    let total = Int(min(seconds.rounded(), 0x1p53))
    if seconds < 60 { return "\(total)s" }
    if total < 3_600 { return "\(total / 60)m \(total % 60)s" }
    return "\(total / 3_600)h \(total / 60 % 60)m"
  }
}
