import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct ActivityRowView: Equatable {
  let row: Row

  func makeView(in context: NativeViewContext) -> NativeView {
    if row.activity != nil, let step = TranscriptWorkedContent.Step(.activity(row)) {
      return TranscriptInlineStep(step, in: context)
    }
    let activity = row.activity ?? Activity(kind: .unknown, title: "Activity", summary: row.text)
    switch activity.kind {
    case .reasoning: return ReasoningRowView(row: row, activity: activity).makeView(in: context)
    case .terminal: return terminal(activity, in: context)
    case .error: return ErrorRowView(row: row, activity: activity).makeView(in: context)
    case .retry: return retry(activity, in: context)
    case .sidechat: return sideChat(activity, in: context)
    case .answeredDecision:
      return AnsweredDecisionRow(row: row, activity: activity).makeView(in: context)
    case .systemNotice:
      return SystemNoticeRowView(row: row, activity: activity).makeView(in: context)
    case .subagentMarker, .taskMarker:
      return ActivityMarkerRowView(row: row, activity: activity).makeView(in: context)
    case .unknown, .compaction, .routing, .command, .resource, .file, .policy, .clientTask,
      .browser,
      .toolCall, .toolResult, .nativeTool:
      return recorded(activity, in: context)
    }
  }

  private func retry(_ activity: Activity, in context: NativeViewContext) -> NativeView {
    let label = NativeStack(.vertical, spacing: Theme.Spacing.tiny)
    label.append(contentLabel(activity.title, font: context.font(.callout, weight: .medium)))
    if !activity.summary.isEmpty {
      label.append(
        contentLabel(activity.summary, font: context.font(.caption1), color: .secondaryText))
    }
    let icon =
      row.isStreaming
      ? LiveIndicator.makeView(in: context)
      : contentIcon("arrow.clockwise", color: Theme.warning.resolve(in: context))
    return TurnStatusRow.make(glyph: icon, label: label).named("retry-\(row.id)")
  }

  private func terminal(_ activity: Activity, in context: NativeViewContext) -> NativeView {
    let input = activity.detail("input")
    let stdout = activity.detail("stdout")
    let stderr = activity.detail("stderr")
    let hasOutput = stdout?.isEmpty == false || stderr?.isEmpty == false
    let expanded = RowDisclosure(context).binding("terminal-\(row.id)")
    let stack = ObservedContent {
      let card = NativeStack(.vertical)
      card.backdrop = ThemeBackdrop(
        .card(tint: .codeSurface, stroke: .border), in: context, radius: Theme.Radius.medium)
      let title =
        input.flatMap { $0.isEmpty ? nil : "$ \($0)" }
        ?? (hasOutput ? "Terminal output" : "Terminal (no output)")
      let header = ExpandableHeader(
        isExpanded: expanded, systemImage: "apple.terminal", tint: .success,
        title: title, titleLineLimit: 1, monospacedTitle: true, isEnabled: hasOutput,
        identifier: "terminal-toggle-\(row.id)",
        accessory: row.isStreaming ? LiveIndicator.makeView(in: context) : nil)
      card.append(header.makeView(in: context))
      if expanded.value {
        let output = NativeStack(
          .vertical, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.medium))
        for (line, color) in [(stdout, NativeColor.primaryText), (stderr, NativeColor.systemRed)] {
          guard let line, !line.isEmpty else { continue }
          let label = contentLabel(line, font: Theme.codeFont, color: color, selectable: true)
          output.append(NativeScrollPane(content: label, axis: .horizontal))
        }
        output.append(
          contentLabel(
            "Recorded output. Nothing runs on this device.", font: context.font(.caption2),
            color: .secondaryText))
        card.append(output)
      }
      return card
    }
    return ContentMenuHost(stack) { _ in
      var items: [TabMenuEntry] = []
      if let input {
        items.append(
          .action(.init(title: "Copy Command", symbol: "doc.on.doc") { Pasteboard.copy(input) }))
      }
      if let stdout {
        items.append(
          .action(.init(title: "Copy Output", symbol: "doc.on.doc") { Pasteboard.copy(stdout) }))
      }
      return items
    }.named("terminal-\(row.id)")
  }

  private func sideChat(_ activity: Activity, in context: NativeViewContext) -> NativeView {
    let box = NativeStack(
      .vertical, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.medium))
    let line = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    line.append(contentIcon("bubble.left.and.text.bubble.right"))
    line.append(
      contentLabel(
        "Side question", font: context.font(.caption1, weight: .semibold), color: .secondaryText),
      share: 1)
    if let open = context.conversationActions.openSideChat {
      let button = ContentAction(
        "Open in Tab", symbol: "rectangle.portrait.and.arrow.right", iconOnly: true, in: context
      ) { open(row) }
      button.explain("Open this side question in its own tab")
      line.append(button.named("sidechat-open-tab-\(row.id)"))
    }
    box.append(line)
    if let question = activity.detail("question") {
      box.append(
        contentLabel(question, font: context.font(.body, weight: .medium), selectable: true))
    }
    if let answer = activity.detail("answer") {
      box.append(MarkdownView(answer).makeView(in: context))
    } else if !activity.summary.isEmpty {
      box.append(
        contentLabel(activity.summary, font: context.font(.callout), color: .secondaryText))
    }
    let group = NativeStack(.horizontal)
    group.append(contentDivider(vertical: true), fixed: 3)
    group.append(box, share: 1)
    return group.named("sidechat-\(row.id)")
  }

  private func recorded(_ activity: Activity, in context: NativeViewContext) -> NativeView {
    let unknown = activity.kind == .unknown
    let compacted = activity.kind == .compaction
    let prefix = unknown ? "unknown" : (compacted ? "compaction" : "activity")
    let key = "\(prefix)-\(row.id)"
    let disclosure = RowDisclosure(context).binding(key)
    let color: ThemeColor =
      if activity.isFailure { .failure } else if activity.kind == .policy {
        .warning
      } else if activity.kind == .routing { .system(.systemPurple) } else { .secondary }
    return ObservedContent {
      let stack = NativeStack(.vertical)
      let tail = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
      if unknown || compacted {
        stack.backdrop = ThemeBackdrop(
          .card(stroke: .border), in: context, radius: Theme.Radius.medium)
      }
      if unknown {
        tail.append(
          contentLabel("Unsupported", font: context.font(.caption1), color: .secondaryText))
      } else if let status = activity.status, !status.isEmpty, !activity.isFailure {
        tail.append(
          contentLabel(
            status.replacingOccurrences(of: "_", with: " ").capitalized,
            font: context.font(.caption1), color: .secondaryText))
      }
      if activity.isFailure || row.isStreaming {
        tail.append(
          ActivityStatusView(isRunning: row.isStreaming, isFailure: activity.isFailure).makeView(
            in: context))
      }
      stack.append(
        ExpandableHeader(
          isExpanded: disclosure, systemImage: activity.kind.systemImage, tint: color,
          title: unknown && activity.title.isEmpty ? "Unsupported item" : activity.title,
          subtitle: unknown && activity.summary.isEmpty
            ? "This item type is not supported in the app yet." : activity.summary,
          monospacedSubtitle: activity.kind == .command,
          isEnabled: !activity.details.isEmpty || !row.attachments.isEmpty,
          identifier: "\(prefix)-toggle-\(row.id)", accessory: tail
        ).makeView(in: context))
      if disclosure.value {
        stack.append(details(activity, in: context))
      }
      return stack.named(key)
    }
  }

  private func details(_ activity: Activity, in context: NativeViewContext) -> NativeView {
    let details = NativeStack(
      .vertical, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.medium))
    if [.browser, .clientTask].contains(activity.kind) {
      details.append(
        contentLabel(
          "Recorded activity only. Nothing runs on this device.", font: context.font(.caption1),
          color: .secondaryText))
    }
    details.append(
      DetailSectionsView(sections: activity.details, rowID: row.id).makeView(in: context))
    if !row.attachments.isEmpty {
      details.append(AttachmentStrip(attachments: row.attachments).makeView(in: context))
    }
    return details
  }
}

extension FailureRecovery {
  /// The error row's recovery button, in both transcript styles.
  var title: String { self == .continue ? "Retry" : "Resume" }
  var help: String {
    self == .continue ? "Continue the turn from where it stopped" : "Restart the agent and continue"
  }
}
