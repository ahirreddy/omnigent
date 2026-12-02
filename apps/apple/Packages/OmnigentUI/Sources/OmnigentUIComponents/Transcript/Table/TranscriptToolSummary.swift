#if os(macOS) || os(iOS)
  import SwiftUI

  /// A regular group omits elapsed time. The older portion of a watched run keeps its
  /// duration even after only one execution is left in the summary.
  nonisolated struct TranscriptToolGroup {
    let entries: [ToolEntry]
    let showsRunTiming: Bool

    var timing: ToolGroupTiming? { showsRunTiming ? ToolGroupTiming(entries) : nil }
  }

  extension TranscriptTableRow {
    /// The tool summary when it is a Worked fold's only item.
    nonisolated static func toolGroup(in items: [TranscriptItem]) -> Self? {
      guard items.count == 1, let item = items.first else { return nil }
      let row = Self(.segment(.init(segment: .item(item), decorations: [:], duration: nil)))
      return row.toolGroup == nil ? nil : row
    }

    nonisolated var toolGroup: TranscriptToolGroup? {
      guard case .segment(let segment) = content else { return nil }
      switch segment.segment {
      case .item(.tools(_, let entries)) where entries.count > 1:
        return TranscriptToolGroup(entries: entries, showsRunTiming: false)
      case .item(.toolFragment(.summary(let entries))) where !entries.isEmpty:
        return TranscriptToolGroup(entries: entries, showsRunTiming: true)
      default: return nil
      }
    }
  }

  struct TranscriptToolSummaryDetails: View {
    let entries: [ToolEntry]
    let width: CGFloat
    let environment: TranscriptTableEnvironment
    let disclosures: TranscriptDisclosures

    var body: some View {
      ToolGroupDetails(entries: entries)
        .id(entries.first?.id)
        .frame(width: width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .transformEnvironment(\.self) { own in
          if let values = environment.values { own = values }
          own.transcriptDisclosures = disclosures
        }
    }
  }
#endif
