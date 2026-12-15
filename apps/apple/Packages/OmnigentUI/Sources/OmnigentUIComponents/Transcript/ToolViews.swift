import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct DiffCountsView {
  let added: Int
  let removed: Int
  func makeView(in context: NativeViewContext) -> NativeView {
    let line = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall, alignment: .center)
    let font = context.font(.caption1, weight: .medium)
    if added > 0 {
      line.append(
        contentLabel(
          "+\(added)", font: font, color: ThemeColor.diffAdded.resolve(in: context), lines: 1))
    }
    if removed > 0 {
      line.append(
        contentLabel(
          "−\(removed)", font: font, color: ThemeColor.diffRemoved.resolve(in: context), lines: 1))
    }
    line.describeContent("\(added) lines added, \(removed) removed")
    return line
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
  extension DiffView: NativeControlConfiguration {
    typealias Control = MacToolDiffPanel
    typealias Coordinator = Void
    func makeControl(context: Context) -> MacToolDiffPanel { MacToolDiffPanel() }

    func refresh(_ panel: MacToolDiffPanel, context: Context) {
      panel.show(self, environment: context.environment)
    }

    func measure(_ proposal: ControlSizeLimit, control nsView: MacToolDiffPanel, context: Context)
      -> CGSize?
    {
      let width = proposal.width.flatMap { $0.isFinite ? max(0, $0) : nil } ?? nsView.naturalWidth
      return CGSize(width: width, height: nsView.height(for: width))
    }
  }
#else
  extension DiffView: NativeControlConfiguration {
    typealias Control = MobileToolDiffPanel
    typealias Coordinator = Void
    func makeControl(context: Context) -> MobileToolDiffPanel { MobileToolDiffPanel() }

    func refresh(_ panel: MobileToolDiffPanel, context: Context) {
      panel.show(self, in: context.environment)
    }

    func measure(
      _ proposal: ControlSizeLimit, control panel: MobileToolDiffPanel, context: Context
    ) -> CGSize? {
      panel.size(fitting: proposal.width.flatMap { $0.isFinite ? max(0, $0) : nil })
    }
  }

#endif

struct ToolGroupView: Equatable {
  let entries: [ToolEntry]
  var summarizesSingleCall = false
  func makeView(in context: NativeViewContext) -> NativeView {
    guard let first = entries.first else { return NativeSlot(frame: .zero) }
    if entries.count == 1 && !summarizesSingleCall {
      return ToolRowView(entry: first).makeView(in: context)
    }
    let item: TranscriptItem =
      summarizesSingleCall
      ? .toolFragment(.summary(entries))
      : .tools(id: Self.disclosureKey(entries), entries: entries)
    let row = TranscriptTableRow(
      .segment(.init(segment: .item(item), decorations: [:], duration: nil)))
    return TranscriptInlineStep(.summary(row), in: context)
  }

  static func disclosureKey(_ entries: [ToolEntry]) -> String {
    "tools-\(entries.first?.id ?? "")"
  }

  static func title(_ entries: [ToolEntry], isRunning: Bool) -> String {
    isRunning ? "Working with \(entries.count) tools" : ToolRunSummary.text(for: entries)
  }
}

struct ToolRowView {
  let entry: ToolEntry

  func makeView(in context: NativeViewContext) -> NativeView {
    TranscriptInlineStep(.tool(TranscriptToolMember(entry)), in: context)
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
struct ToolRowDetails {
  let entry: ToolEntry
  let found: (summary: DiffSummary, isInput: Bool)?

  func makeView(in context: NativeViewContext) -> NativeView {
    NativeToolBody(self, context: context)
  }
}

/// Uses the same live segmented control, patch, fields and attachment views as the list cells.
private final class NativeToolBody: NativeLayoutView {
  #if os(macOS)
    private typealias Panel = MacToolDetails
  #else
    private typealias Panel = MobileToolDetails
  #endif
  private let model: ToolRowDetails
  private let panel: Panel
  private let style: TranscriptNativeTextStyle

  init(_ model: ToolRowDetails, context: NativeViewContext) {
    self.model = model
    let disclosures = context.transcriptDisclosures ?? TranscriptDisclosures()
    style = TranscriptTableEnvironment.styled(context, disclosures: disclosures)
    panel = Panel(style: style, disclosures: disclosures)
    super.init(frame: .zero)
    addSubview(panel)
    panel.sizeChanged = { [weak self] in self?.invalidateMeasurement() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? Theme.transcriptWidth
    #if os(macOS)
      panel.show(model.entry, diff: model.found, width: width, styleSerial: style.serial)
    #else
      panel.show(model.entry, diff: model.found, width: width)
    #endif
    return CGSize(width: width, height: panel.idealHeight)
  }
}
