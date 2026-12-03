import OmnigentPlatform
import SwiftUI

/// Added and removed counts, green and red.
struct DiffCountsView: View {
  let added: Int
  let removed: Int

  var body: some View {
    HStack(spacing: Theme.Spacing.extraSmall) {
      if added > 0 { Text(verbatim: "+\(added)").foregroundStyle(ThemeColor.diffAdded) }
      if removed > 0 {
        Text(verbatim: "\u{2212}\(removed)").foregroundStyle(ThemeColor.diffRemoved)
      }
    }
    .font(.caption.monospacedDigit().weight(.medium))
    .accessibilityElement()
    .accessibilityLabel("\(added) lines added, \(removed) removed")
  }
}

/// A unified diff with tinted added and removed lines, its files named basename first.
struct DiffView {
  let diff: DiffSummary
  var maxLines = 400
  /// Shows the folded lines; `nil` only names how many there are.
  var showAll: (() -> Void)?
  var codeFont = Theme.codeFont
  /// Long lines wrap instead of scrolling sideways (phones).
  var wrapsLines = false

  var fileNames: String {
    diff.files.isEmpty
      ? String(localized: "Diff") : diff.files.map { DecisionPath($0).name }.joined(separator: ", ")
  }

  var patchText: String { diff.lines.map(\.text).joined(separator: "\n") }
}

#if os(macOS)
  extension DiffView: NSViewRepresentable {
    func makeNSView(context: Context) -> MacToolDiffPanel { MacToolDiffPanel() }

    func updateNSView(_ panel: MacToolDiffPanel, context: Context) {
      panel.show(self, environment: context.environment)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MacToolDiffPanel, context: Context)
      -> CGSize?
    {
      let width = proposal.width.flatMap { $0.isFinite ? max(0, $0) : nil } ?? nsView.naturalWidth
      return CGSize(width: width, height: nsView.height(for: width))
    }
  }
#else
  extension DiffView: View {
    var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        HStack {
          Text(verbatim: fileNames)
            .font(Theme.Typography.section)
            .lineLimit(1)
            .truncationMode(.middle)
            .help(diff.files.joined(separator: "\n"))
          Spacer()
          DiffCountsView(added: diff.added, removed: diff.removed)
          CopyButton(
            text: patchText, label: "Copy diff")
        }
        .padding(.leading, Theme.Spacing.medium)
        .padding(.trailing, Theme.Spacing.small)
        .padding(.vertical, Theme.Spacing.extraSmall)
        Divider().opacity(0.6)
        MobileToolDiffLines(lines: diff.lines.prefix(maxLines), font: codeFont, wraps: wrapsLines)
        if diff.lines.count > maxLines {
          if let showAll {
            ShowAllButton(hidden: diff.lines.count - maxLines, action: showAll)
          } else {
            Text("\(diff.lines.count - maxLines) more lines")
              .font(.caption).foregroundStyle(.secondary).padding(Theme.Spacing.small)
          }
        }
      }
      .background(Theme.codeBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.medium))
      .overlay {
        RoundedRectangle(cornerRadius: Theme.Radius.medium).strokeBorder(.separator.opacity(0.6))
      }
    }

  }

#endif

/// A run of tool calls. One call renders alone; several share a container whose header names
/// them and folds them once the run settles.
struct ToolGroupView: View, Equatable {
  let entries: [ToolEntry]
  var summarizesSingleCall = false
  // No choice follows the run: expanded while a tool runs, folded once the run settles.
  @RowDisclosure private var disclosure

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.entries == rhs.entries && lhs.summarizesSingleCall == rhs.summarizesSingleCall
  }

  private var isRunning: Bool { entries.contains(where: \.isRunning) }
  private var failures: Int { entries.count { $0.isFailure } }

  var body: some View {
    if !summarizesSingleCall, entries.count == 1, let entry = entries.first {
      ToolRowView(entry: entry)
    } else {
      let key = Self.disclosureKey(entries)
      let expanded = Binding(
        get: { disclosure.choice(key) ?? isRunning },
        set: { disclosure.choose($0, for: key) })
      VStack(alignment: .leading, spacing: 0) {
        ExpandableHeader(
          isExpanded: expanded, systemImage: "wrench.and.screwdriver",
          title: Self.title(entries, isRunning: isRunning),
          identifier: entries.first.map { "tool-group-toggle-\($0.id)" }
        ) {
          if summarizesSingleCall, let timing = ToolGroupTiming(entries) {
            ElapsedTimeline(start: timing.runs ? timing.start : nil) { now in
              if let label = timing.label(at: now) {
                Text(verbatim: label).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
              }
            }
          }
          // One status per row: running, else the failures, else done.
          if !isRunning, failures > 0 {
            Pill(text: "\(failures) failed", tint: Theme.failure)
          } else {
            ActivityStatusView(isRunning: isRunning, isFailure: false)
          }
        }
        if expanded.wrappedValue {
          ToolGroupDetails(entries: entries)
        }
      }
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier(entries.first.map { "tool-group-\($0.id)" } ?? "tool-group")
    }
  }

  static func disclosureKey(_ entries: [ToolEntry]) -> String {
    "tools-\(entries.first?.id ?? "")"
  }

  static func title(_ entries: [ToolEntry], isRunning: Bool) -> String {
    isRunning ? "Working with \(entries.count) tools" : ToolRunSummary.text(for: entries)
  }
}

struct ToolGroupDetails: View {
  let entries: [ToolEntry]

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Divider().padding(.leading, Theme.Spacing.section)
      VStack(alignment: .leading, spacing: 0) {
        ForEach(entries) { entry in ToolRowView(entry: entry) }
      }
      .padding(.leading, Theme.Spacing.large)
    }
  }
}

/// One tool call with its result.
struct ToolRowView: View {
  let entry: ToolEntry
  @Environment(\.workspaceFileLinks) private var fileLinks
  @RowDisclosure private var disclosure
  private var disclosureKey: String { entry.disclosureKey }
  private var isExpanded: Bool {
    get { disclosure.choice(disclosureKey) ?? false }
    nonmutating set { disclosure.choose(newValue, for: disclosureKey) }
  }

  private var activity: Activity? { entry.primary?.activity }

  var body: some View {
    switch entry.specializedCard {
    case .outbound(let message):
      OutboundSessionMessageRow(entry: entry, message: message)
    case .routing(let call):
      let output = entry.outputToCopy
      SmartRoutingCardView(
        plan: .read(arguments: call.detail("arguments"), output: output),
        isJudging: entry.isRunning, output: output)
    case nil: toolCard
    }
  }

  @ViewBuilder private var toolCard: some View {
    let title = activity?.formattedTitle ?? ToolTitle(body: "Tool")
    let found = entry.cardDiff
    let diff = found?.summary
    VStack(alignment: .leading, spacing: 0) {
      ExpandableHeader(
        isExpanded: disclosure.binding(disclosureKey),
        systemImage: activity?.kind.systemImage ?? "wrench.and.screwdriver",
        tint: entry.isFailure ? Theme.failure : .secondary,
        title: title.body, fileAction: title.fileAction(using: fileLinks),
        titleSuffix: title.lineCountLabel,
        titleLineLimit: 1,
        monospacedTitle: title.body.hasPrefix("$ "),
        subtitle: entry.cardSubtitle,
        monospacedSubtitle: true, identifier: "tool-toggle-\(entry.id)"
      ) {
        HStack(spacing: Theme.Spacing.small) {
          ToolExecutionTime(entry: entry)
          if let diff { DiffCountsView(added: diff.added, removed: diff.removed) }
          ActivityStatusView(
            isRunning: entry.isRunning, isFailure: entry.isFailure,
            status: (entry.result ?? entry.call)?.activity?.status)
        }
      }
      if isExpanded {
        ToolRowDetails(
          entry: entry, found: found, showsRaw: disclosure.binding("tool-raw-\(entry.id)"))
      }
    }
    .help(activity?.title ?? "")
    .contextMenu {
      Button("Copy Input", systemImage: "doc.on.doc") {
        Pasteboard.copy(entry.call?.activity?.summary ?? "")
      }
      .disabled(entry.call == nil)
      Button("Copy Output", systemImage: "doc.on.doc") {
        Pasteboard.copy(entry.result?.activity?.detail("output") ?? entry.result?.text ?? "")
      }
      .disabled(entry.result == nil)
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("tool-\(entry.id)")
  }

}

extension ToolTitle {
  func fileAction(using fileLinks: WorkspaceFileLinks?) -> ToolFileAction? {
    guard let file, let fileLinks, let target = fileLinks.toolFileTarget(file.path)
    else { return nil }
    return ToolFileAction(verb: file.verb, path: target.path) {
      guard let current = fileLinks.toolFileTarget(file.path) else { return }
      fileLinks.open(current)
    }
  }

}

extension ToolEntry {
  nonisolated enum SpecializedCard {
    case outbound(OutboundSessionMessage)
    case routing(Activity)
  }

  nonisolated var specializedCard: SpecializedCard? {
    if let message = OutboundSessionMessage(entry: self) { return .outbound(message) }
    if let activity = call?.activity, SmartRoutingPlan.toolNames.contains(activity.title) {
      return .routing(activity)
    }
    return nil
  }

  var disclosureKey: String { "tool-\(id)" }

  var cardSubtitle: String {
    let text = call?.activity?.summary ?? primary?.activity?.summary ?? ""
    return text.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
  }

  var inputFields: [ToolField] {
    call?.activity?.detail("arguments").map(ToolFieldValue.fields(json:)) ?? []
  }

  var rawInputSections: [DetailSection] {
    guard let activity = call?.activity else { return [] }
    let sections = activity.details.filter { !OutboundSessionMessage.isMetadata($0.id) }
    if sections.isEmpty, !activity.summary.isEmpty {
      return [DetailSection(id: "summary", title: "Input", text: activity.summary, isCode: true)]
    }
    return sections
  }

  var rawResultSections: [DetailSection] {
    result?.activity?.details.filter { !OutboundSessionMessage.isMetadata($0.id) } ?? []
  }

  /// The edit the call's arguments describe, else a diff in its output.
  var cardDiff: (summary: DiffSummary, isInput: Bool)? {
    let output = result?.activity?.detail("output")
    if let call = call?.activity, let arguments = call.detail("arguments"),
      let diff = ToolEditDiff.diff(tool: call.title, arguments: arguments, output: output)
    {
      return (diff, true)
    }
    return output.flatMap(DiffSummary.find(in:)).map { ($0, false) }
  }
}

/// The expanded body is shared by tool cards in both transcript renderers.
struct ToolRowDetails: View {
  let entry: ToolEntry
  let found: (summary: DiffSummary, isInput: Bool)?
  @Binding var showsRaw: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.medium) {
      if let diff = found?.summary { DiffView(diff: diff) }
      // An edit's diff stands in for its raw arguments.
      let fields = found?.isInput == true ? [] : entry.inputFields
      if !fields.isEmpty { bodyViewPicker }
      if !fields.isEmpty, !showsRaw {
        ToolFieldsBody(
          input: fields,
          output: entry.result?.activity?.detail("output") ?? entry.result?.text)
      } else {
        ToolRawSections(entry: entry, showsInput: found?.isInput != true)
      }
      AttachmentStrip(
        attachments: (entry.call?.attachments ?? []) + (entry.result?.attachments ?? []))
    }
    .padding(.horizontal, Theme.Spacing.medium)
    .padding(.bottom, Theme.Spacing.medium)
    .padding(.top, Theme.Spacing.tiny)
  }

  /// Fields or the exact payloads, as the web's tool card switches them.
  private var bodyViewPicker: some View {
    Picker(
      "Tool call view",
      selection: $showsRaw
    ) {
      Text("Fields").tag(false)
      Text("Raw").tag(true)
    }
    .pickerStyle(.segmented)
    .labelsHidden()
    .controlSize(.small)
    .fixedSize()
    .frame(maxWidth: .infinity, alignment: .trailing)
  }

}

/// Input and result sections with their original copy and diff controls.
struct ToolRawSections: View {
  let entry: ToolEntry
  let showsInput: Bool

  var body: some View {
    if showsInput, let call = entry.call, call.activity != nil {
      DetailSectionsView(sections: entry.rawInputSections, rowID: call.id)
    }
    if let result = entry.result, result.activity != nil {
      DetailSectionsView(sections: entry.rawResultSections, rowID: result.id)
    } else if entry.call != nil, !entry.isRunning {
      Text("No output recorded.").font(.caption).foregroundStyle(.secondary)
    }
  }

}
