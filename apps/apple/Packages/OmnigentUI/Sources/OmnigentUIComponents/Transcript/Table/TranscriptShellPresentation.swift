#if os(iOS) || os(macOS)
  import SwiftUI

  extension TranscriptTableRow {
    /// Ordinary single tool cards have the same native header whether they were watched live or reopened.
    nonisolated var toolMember: TranscriptToolMember? {
      guard case .segment(let segment) = content else { return nil }
      let entry: ToolEntry
      switch segment.segment {
      case .item(.toolFragment(.execution(let call))): entry = call
      case .item(.tools(_, let entries)) where entries.count == 1: entry = entries[0]
      default: return nil
      }
      return TranscriptToolMember(entry)
    }
  }

  extension TranscriptTableRow {
    nonisolated var toolExecution: ToolEntry? {
      guard case .execution(let entry) = toolMember else { return nil }
      return entry
    }

    nonisolated var nativeToolKind: TranscriptTableCellKind? {
      if toolGroup != nil { return .toolSummary }
      switch toolMember {
      case .execution: return .native(.tools)
      case .outbound: return .sentMessage
      case .routing: return .smartRouting
      case nil: return nil
      }
    }
  }

  nonisolated enum TranscriptToolMember {
    case execution(ToolEntry)
    case outbound(ToolEntry, OutboundSessionMessage)

    case routing(ToolEntry, Activity)

    init(_ entry: ToolEntry) {
      switch entry.specializedCard {
      case nil: self = .execution(entry)
      case .outbound(let message): self = .outbound(entry, message)
      case .routing(let call): self = .routing(entry, call)
      }
    }

    var id: String {
      switch self {
      case .execution(let entry): entry.id
      case .outbound(let entry, _), .routing(let entry, _): entry.id
      }
    }

    var disclosureKey: String {
      switch self {
      case .execution: "tool-\(id)"
      case .outbound: "outbound-\(id)"
      case .routing: "routing-raw-\(id)"
      }
    }
  }

  extension TranscriptNativeTextStyle {
    func toolCardMetrics(width: CGFloat, grouped: Bool) -> TranscriptTableTextMetrics {
      var result = metrics(width: width)
      if grouped {
        result.columnX = 0
        result.columnWidth = width
      }
      return result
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
      let activity = entry.primary?.activity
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
