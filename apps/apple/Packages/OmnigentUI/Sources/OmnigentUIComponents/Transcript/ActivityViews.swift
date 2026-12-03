import SwiftUI

extension ActivityKind {
  var systemImage: String {
    switch self {
    case .toolCall, .toolResult: "wrench.and.screwdriver"
    case .nativeTool: "sparkles"
    case .reasoning: "brain"
    case .compaction: "arrow.down.right.and.arrow.up.left"
    case .command: "command"
    case .terminal: "apple.terminal"
    case .routing: "arrow.triangle.branch"
    case .resource: "shippingbox"
    case .error: "exclamationmark.octagon"
    case .unknown: "questionmark.square.dashed"
    case .retry: "arrow.clockwise"
    case .file: "doc.badge.plus"
    case .policy: "hand.raised"
    case .clientTask: "laptopcomputer"
    case .browser: "globe"
    case .sidechat: "bubble.left.and.text.bubble.right"
    case .systemNotice: "info.circle"
    case .subagentMarker: "cpu"
    case .taskMarker: "checklist"
    case .answeredDecision: "checkmark.circle"
    }
  }

  var displayName: String {
    switch self {
    case .toolCall: "Tool call"
    case .toolResult: "Tool result"
    case .nativeTool: "Native tool"
    case .reasoning: "Reasoning"
    case .compaction: "Compaction"
    case .command: "Command"
    case .terminal: "Terminal"
    case .routing: "Routing"
    case .resource: "Resource"
    case .error: "Error"
    case .unknown: "Unsupported item"
    case .retry: "Retry"
    case .file: "File"
    case .policy: "Policy"
    case .clientTask: "Client task"
    case .browser: "Browser"
    case .sidechat: "Side question"
    case .systemNotice: "System"
    case .subagentMarker: "Sub-agent"
    case .taskMarker: "Task"
    case .answeredDecision: "Answered request"
    }
  }
}

/// A tool's file and the session viewer that opens it.
struct ToolFileAction {
  let verb: String
  let path: String
  let open: () -> Void
}

/// A header that toggles a detail area, with an icon, a title, trailing accessories and a
/// rotating chevron.
struct ExpandableHeader<Accessory: View>: View {
  @Binding var isExpanded: Bool
  let systemImage: String
  var tint: ThemeColor = .secondary
  let title: String
  var fileAction: ToolFileAction?
  /// A script’s remaining line count, kept legible when its first line truncates.
  var titleSuffix: String?
  /// A bold lead before the title ("Thinking:").
  var titleLead: String?
  var titleLineLimit = 2
  var monospacedTitle = false
  var subtitle: String?
  var monospacedSubtitle = false
  var isEnabled = true
  /// The toggle's accessibility identifier.
  var identifier: String?
  @ViewBuilder var accessory: Accessory
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    if isEnabled, let fileAction {
      HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.small) {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.small) {
          icon
          Text(fileAction.verb).font(Theme.Typography.label).fixedSize()
        }
        .foregroundStyle(.secondary)
        .contentShape(Rectangle())
        .onTapGesture(perform: toggle)
        .accessibilityHidden(true)
        Button(action: fileAction.open) {
          Text(verbatim: fileAction.path).font(Theme.Typography.label)
            .foregroundStyle(.tint).underline(pattern: .dot).lineLimit(1).truncationMode(.head)
        }
        .buttonStyle(.plain)
        .layoutPriority(1)
        .help(fileAction.path)
        .accessibilityLabel("Open file \(fileAction.path)")
        .accessibilityAddTraits(.isLink)
        .accessibilityRemoveTraits(.isButton)
        disclosureButton {
          HStack(spacing: Theme.Spacing.small) {
            Spacer(minLength: Theme.Spacing.small)
            HStack(spacing: Theme.Spacing.small) { trailing }.fixedSize()
          }
          .contentShape(Rectangle())
        }
      }
      .padding(Theme.Spacing.small)
      if isExpanded { subtitleLine.padding(.horizontal, Theme.Spacing.medium) }
    } else if isEnabled {
      disclosureButton { row }
    } else {
      row.accessibilityElement(children: .combine)
    }
  }

  private func disclosureButton<Label: View>(@ViewBuilder label: () -> Label) -> some View {
    Button(action: toggle, label: label)
      .buttonStyle(.plain)
      .hoverHighlight()
      .accessibilityLabel(spokenTitle)
      .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
      .accessibilityHint("Shows details")
      .accessibilityIdentifier(identifier ?? "", isEnabled: identifier != nil)
  }

  private func toggle() {
    withAnimation(reduceMotion ? nil : Theme.Motion.disclosure) { isExpanded.toggle() }
  }

  private var spokenTitle: String {
    if let fileAction { return "\(fileAction.verb) \(fileAction.path)" }
    return [titleLead, title, titleSuffix].compactMap(\.self).joined(separator: " ")
  }

  private var titleText: Text {
    guard let titleLead else { return Text(title) }
    return Text("\(Text(titleLead).fontWeight(.semibold)) \(title)")
  }

  @ViewBuilder private var titleLine: some View {
    let body =
      titleText
      .font(monospacedTitle ? Theme.codeFont : Theme.Typography.label)
      .foregroundStyle(.secondary)
      .lineLimit(titleLineLimit)
      .truncationMode(.tail)
    if let titleSuffix {
      HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.small) {
        body
        Text(verbatim: titleSuffix).font(.caption).foregroundStyle(.secondary).fixedSize()
      }
    } else {
      body
    }
  }

  private var row: some View {
    HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.small) {
      icon
      VStack(alignment: .leading, spacing: Theme.Spacing.tiny) {
        titleLine
        // A header with nothing to open would otherwise never show it.
        if isExpanded || !isEnabled { subtitleLine }
      }
      Spacer(minLength: 8)
      trailing
    }
    .padding(.vertical, Theme.Spacing.small)
    .padding(.horizontal, Theme.Spacing.small)
    .contentShape(Rectangle())
  }

  private var icon: some View {
    Image(systemName: systemImage)
      .foregroundStyle(tint)
      .frame(width: Theme.Control.icon)
      .accessibilityHidden(true)
  }

  @ViewBuilder private var subtitleLine: some View {
    if let subtitle, !subtitle.isEmpty {
      Text(subtitle)
        .font(monospacedSubtitle ? Theme.codeFont : .caption)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .truncationMode(.tail)
    }
  }

  @ViewBuilder private var trailing: some View {
    accessory
    if isEnabled {
      Image(systemName: "chevron.right")
        .font(.caption.weight(.semibold))
        .foregroundStyle(.tertiary)
        .rotationEffect(.degrees(isExpanded ? 90 : 0))
        .accessibilityHidden(true)
    }
  }

}

/// Status glyph for tool and activity rows. A running row is still: the live turn has one
/// working indicator, at its end.
struct ActivityStatusView: View {
  let isRunning: Bool
  let isFailure: Bool
  var status: String?

  var state: State {
    if isRunning { return .running }
    if isFailure { return .failed }
    if let status, ["cancelled", "canceled"].contains(status.lowercased()) { return .cancelled }
    return .completed
  }

  enum State {
    case running, failed, cancelled, completed

    var symbol: String {
      switch self {
      case .running: "circle.dotted"
      case .failed: "xmark.circle.fill"
      case .cancelled: "minus.circle"
      case .completed: "checkmark.circle"
      }
    }

    var label: LocalizedStringResource {
      switch self {
      case .running: "Running"
      case .failed: "Failed"
      case .cancelled: "Cancelled"
      case .completed: "Completed"
      }
    }
  }

  var body: some View {
    let image = Image(systemName: state.symbol).accessibilityLabel(Text(state.label))
    switch state {
    case .running, .cancelled: image.foregroundStyle(.secondary)
    case .failed: image.foregroundStyle(Theme.failure)
    case .completed: image.foregroundStyle(.tertiary)
    }
  }
}

/// Detail sections: code in a code block (or a diff when the text is one), prose as text.
struct DetailSectionsView: View {
  let sections: [DetailSection]
  let rowID: String
  static let defaultLimit = 24
  var maxSections = Self.defaultLimit

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.medium) {
      ForEach(sections.prefix(maxSections)) { section in
        VStack(alignment: .leading, spacing: Theme.Spacing.extraSmall) {
          HStack {
            Text(section.title)
              .font(.caption.weight(.semibold))
              .foregroundStyle(.secondary)
              .textCase(.uppercase)
            Spacer()
            if !section.isCode { CopyButton(text: section.text, label: "Copy \(section.title)") }
          }
          if section.isCode {
            if let diff = DiffSummary.parse(section.text) {
              DiffView(diff: diff)
            } else {
              CodeBlockView(code: section.text, language: nil, maxLines: 30)
            }
          } else {
            Text(verbatim: section.text)
              .font(.callout)
              .textSelection(.enabled)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("activity-detail-\(rowID)-\(section.id)")
      }
      if sections.count > maxSections {
        Text("\(sections.count - maxSections) more sections are available in the web app.")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
  }
}
