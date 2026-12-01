#if os(macOS) || os(iOS)
  import SwiftUI

  extension TranscriptTableRow {
    nonisolated var olderToolEntries: [ToolEntry] {
      guard case .segment(let segment) = content,
        case .item(.toolFragment(.summary(let entries))) = segment.segment
      else { return [] }
      return entries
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
