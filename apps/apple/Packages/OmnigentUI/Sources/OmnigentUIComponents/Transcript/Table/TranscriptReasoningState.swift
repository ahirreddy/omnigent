#if os(macOS) || os(iOS)
  import SwiftUI

  /// A native thought disclosure follows its current stream until the reader chooses.
  struct TranscriptReasoningState {
    let disclosures: TranscriptDisclosures
    private(set) var row: Row?
    private var startedAt: Date?
    private(set) var duration: TimeInterval?

    init(disclosures: TranscriptDisclosures) { self.disclosures = disclosures }

    mutating func show(_ next: Row) {
      let previous = row?.id == next.id ? row : nil
      if previous == nil {
        startedAt = nil
        duration = nil
      }
      if next.isStreaming, previous?.isStreaming != true {
        if previous?.isStreaming == false {
          disclosures.choice("reasoning-\(next.id)").isExpanded = nil
        }
        startedAt = Date()
        duration = nil
      } else if !next.isStreaming, let startedAt, duration == nil {
        duration = Date().timeIntervalSince(startedAt)
      }
      row = next
    }

    var isExpanded: Bool {
      guard let row else { return false }
      return disclosures.madeChoice("reasoning-\(row.id)") ?? row.isStreaming
    }

    func toggle() {
      guard let row else { return }
      disclosures.choice("reasoning-\(row.id)").isExpanded = !isExpanded
    }
  }

  struct TranscriptReasoningDetail: View {
    let source: String
    let streaming: Bool
    let environment: TranscriptTableEnvironment

    var body: some View {
      let values = environment.values
      MarkdownView(source, isStreaming: streaming)
        .font(.callout)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .transformEnvironment(\.self) { own in if let values { own = values } }
    }
  }
#endif
