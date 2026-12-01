#if os(iOS) || os(macOS)
  import SwiftUI

  extension TranscriptTableRow {
    /// Standalone shell calls in the regular chat's stable execution tail.
    nonisolated var shellExecution: ToolEntry? {
      guard case .segment(let segment) = content,
        case .item(.toolFragment(.execution(let entry))) = segment.segment,
        let name = entry.call?.activity?.title, ToolRunSummary.category(of: name) == .shell
      else { return nil }
      return entry
    }
  }

  struct TranscriptShellPresentation {
    let title: ToolTitle
    let symbol: String
    let subtitle: String
    let status: ActivityStatusView.State
    let added: String
    let removed: String
    private(set) var failureCount: String?

    init(summary entries: [ToolEntry], running: Bool) {
      title = ToolTitle(body: ToolGroupView.title(entries, isRunning: running))
      symbol = "wrench.and.screwdriver"
      subtitle = ""
      let failed = entries.count(where: \.isFailure)
      status = running ? .running : (failed > 0 ? .failed : .completed)
      failureCount = !running && failed > 0 ? "\(failed) failed" : nil
      added = ""
      removed = ""
    }

    init(_ entry: ToolEntry, diff: DiffSummary?) {
      let activity = entry.call?.activity
      title = activity?.formattedTitle ?? ToolTitle(body: "Tool")
      symbol = activity?.kind.systemImage ?? "wrench.and.screwdriver"
      subtitle = entry.cardSubtitle
      status =
        ActivityStatusView(
          isRunning: entry.isRunning, isFailure: entry.isFailure,
          status: (entry.result ?? entry.call)?.activity?.status
        ).state
      added = diff.map { $0.added > 0 ? "+\($0.added)" : "" } ?? ""
      removed = diff.map { $0.removed > 0 ? "−\($0.removed)" : "" } ?? ""
    }
  }

  extension ToolEntry {
    func executionTime(at now: Date) -> String? {
      ToolExecutionTime.duration(of: self, now: now).map(ToolExecutionTime.label)
    }

    var inputToCopy: String? { call.map { $0.activity?.summary ?? "" } }
    var outputToCopy: String? { result.map { $0.activity?.detail("output") ?? $0.text } }
  }

  struct TranscriptShellDetails: View {
    let entry: ToolEntry
    let diff: (summary: DiffSummary, isInput: Bool)?
    let width: CGFloat
    let environment: TranscriptTableEnvironment
    let disclosures: TranscriptDisclosures

    var body: some View {
      let choice = disclosures.choice("tool-raw-\(entry.id)")
      ToolRowDetails(
        entry: entry, found: diff,
        showsRaw: Binding(
          get: { choice.isExpanded ?? false },
          set: {
            choice.isExpanded = $0
            disclosures.changed()
          })
      )
      .id(entry.id)
      .frame(width: width, alignment: .leading)
      .fixedSize(horizontal: false, vertical: true)
      .transformEnvironment(\.self) { values in
        if let current = environment.values { values = current }
      }
    }
  }

#endif
