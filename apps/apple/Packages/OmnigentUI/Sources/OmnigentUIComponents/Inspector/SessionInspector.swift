import Foundation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Session inspector showing configuration, usage, plan, viewers, files, subagents, and lifecycle.
public struct SessionInspectorView {
  private let sections: SessionInspectorSections
  private let actions: ConversationActions

  /// Creates the session inspector for `state` and `actions`.
  public init(state: ConversationViewState, actions: ConversationActions = ConversationActions()) {
    (sections, self.actions) = (SessionInspectorSections(state), actions)
  }

  /// Builds the session information panel from its sections.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = SessionInspectorListView(frame: .zero)
    update(view, in: context)
    return view
  }

  /// Refreshes the displayed session details and their available actions.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    var environment = context
    environment.conversationActions = actions
    (view as? SessionInspectorListView)?.update(sections, environment: environment)
  }
}

// MARK: - SessionInspectorFacts

struct SessionInspectorFact: Identifiable, Equatable {
  enum Face: Equatable {
    case text
    case active
    case status(StatusPresentation)
    case harness(String?)
    case dot(ThemeColor)
    case failure
    case sessionID
  }

  let id: String
  let title: String
  let value: String
  var face = Face.text

  static func rows(_ state: ConversationViewState) -> [Self] {
    let header = state.header
    let status = StatusPresentation.turn(header, pending: state.pendingDecisions.count)
    var rows: [Self] = []
    func add(_ id: String, _ title: String, _ value: String, _ face: Face = .text) {
      rows.append(Self(id: id, title: title, value: value, face: face))
    }
    add("status", String(localized: "Status"), status.label, .status(status))
    if let settings = header.settings {
      add(
        "harness", String(localized: "Harness"),
        HarnessAppearance(harness: settings.harness).label, .harness(settings.harness))
      add("model", String(localized: "Model"), settings.modelLabel)
      add(
        "reasoning", String(localized: "Reasoning"),
        state.effortTitle ?? reported(settings.reasoningEffort))
      if let routing = settings.routingMode {
        add("routing", String(localized: "Routing"), routing.capitalized)
      }
      add(
        "host", String(localized: "Host"), connectivity(settings.hostOnline),
        .dot(dotColor(settings.hostOnline)))
      add(
        "runner", String(localized: "Runner"),
        settings.runnerBound == false ? "Not bound" : connectivity(settings.runnerOnline),
        .dot(dotColor(settings.runnerOnline)))
    }
    for id in ["permission", "approval", "collaboration"] {
      if let section = state.section(id) {
        let value =
          id == "collaboration" ? section.summary : state.approvalModeTitle ?? section.summary
        add(id, section.title, value)
      }
    }
    if let failure = header.failureMessage {
      add("failure", String(localized: "Last failure"), failure, .failure)
    }
    add("id", String(localized: "Session ID"), header.id, .sessionID)
    return rows
  }

  private static func reported(_ value: ReportedValue) -> String {
    switch value {
    case .notReported: "Not reported"
    case .harnessDefault: "Harness default"
    case .value(let text): text.capitalized
    }
  }

  // swiftlint:disable:next discouraged_optional_boolean
  private static func connectivity(_ online: Bool?) -> String {
    online == true ? "Online" : (online == false ? "Offline" : "Unknown")
  }

  // swiftlint:disable:next discouraged_optional_boolean
  private static func dotColor(_ online: Bool?) -> ThemeColor {
    online == true ? Theme.running : (online == false ? Theme.failure : Theme.secondary)
  }
}

// MARK: - SessionInspectorSections

struct SessionInspectorSections: Equatable {
  let sessionID: String
  let facts: [SessionInspectorFact]
  let lifecycle: [Row]
  private(set) var usage: SectionReading.Usage?
  private(set) var todos: [SectionReading.Todo] = []
  private(set) var viewers: [SectionReading.Viewer] = []
  private(set) var files: [EventSection] = []
  private(set) var children: [EventSection] = []
  private(set) var environment: [EventSection] = []
  private(set) var others: [EventSection] = []

  init(_ state: ConversationViewState) {
    (sessionID, facts, lifecycle) = (
      state.header.id, SessionInspectorFact.rows(state), state.lifecycleRows
    )
    for section in state.sections {
      switch section.id {
      case "status", "collaboration", "permission", "approval", "superseded", "startup": continue
      case "usage": usage = SectionReading.usage(section)
      case "todos": todos = SectionReading.todos(section)
      case "presence": viewers = SectionReading.viewers(section)
      case "sandbox", "mcp", "terminal-pending": environment.append(section)
      case let id where id.hasPrefix("files-"): files.append(section)
      case let id where id.hasPrefix("child-"): children.append(section)
      case let id where id.hasPrefix("resource-"): environment.append(section)
      default: others.append(section)
      }
    }
  }
}

extension SectionReading.Usage {
  var contextLabel: String {
    "\(contextTokens?.formatted() ?? "?") of \(contextWindow?.formatted() ?? "?") context tokens"
  }
  var costLabel: String? { totalCost?.formatted(.currency(code: "USD")) }
}

struct SessionInspectorResource: Equatable {
  let section: EventSection
  let activitySymbol: String?

  init(_ section: EventSection) { (self.section, activitySymbol) = (section, nil) }

  init(activity row: Row, expanded: Bool) {
    let activity = row.activity ?? Activity(kind: .unknown, title: "", summary: row.text)
    var lines = [activity.summary]
    if activity.isFailure {
      lines.append(String(localized: "Failed"))
    } else if let status = activity.status, !status.isEmpty {
      lines.append(status.replacingOccurrences(of: "_", with: " ").capitalized)
    } else if row.isStreaming {
      lines.append(String(localized: "Running"))
    }
    var summary = lines.filter { !$0.isEmpty }.joined(separator: " · ")
    if expanded, !activity.details.isEmpty, [.browser, .clientTask].contains(activity.kind) {
      if !summary.isEmpty { summary += "\n" }
      summary += String(localized: "Recorded activity only. Nothing runs on this device.")
    }
    section = EventSection(
      id: row.id, title: activity.title.isEmpty ? activity.kind.displayName : activity.title,
      summary: summary, details: activity.details)
    activitySymbol = activity.kind.systemImage
  }
}

// MARK: - SectionReading

nonisolated enum SectionReading {
  enum TodoState: Hashable {
    case pending
    case inProgress
    case completed
  }

  struct Todo: Hashable, Identifiable {
    let id: String
    let state: TodoState
    let text: String
  }

  struct Usage: Hashable {
    var contextTokens: Int?
    var contextWindow: Int?
    var totalCost: Double?
    var byModel: [String]
    var fraction: Double? {
      guard let contextTokens, let contextWindow, contextWindow > 0 else { return nil }
      return min(1, Double(contextTokens) / Double(contextWindow))
    }
  }

  struct ChangedFile: Hashable, Identifiable {
    let path: String
    let status: String
    var id: String { path }
    var letter: String {
      switch status.lowercased() {
      case "added", "new", "created", "untracked": "A"
      case "deleted", "removed": "D"
      case "renamed": "R"
      case "modified", "changed", "updated": "M"
      default: String(status.prefix(1)).uppercased()
      }
    }
  }

  struct Viewer: Hashable, Identifiable {
    let id: String
    let name: String
    let isIdle: Bool
    var initials: String {
      let local = name.split(separator: "@").first.map(String.init) ?? name
      return local.split(whereSeparator: { " ._-+".contains($0) })
        .prefix(2).compactMap(\.first).map(String.init).joined().uppercased()
    }
  }

  static func todos(_ section: EventSection) -> [Todo] {
    section.details.map { detail in
      let prefix = detail.title.split(separator: ":", maxSplits: 1).first?.lowercased() ?? ""
      let state: TodoState =
        prefix == "completed" ? .completed : (prefix == "in progress" ? .inProgress : .pending)
      return Todo(id: detail.id, state: state, text: detail.text)
    }
  }

  static func usage(_ section: EventSection) -> Usage {
    func detail(_ id: String) -> String? { section.details.first { $0.id == id }?.text }
    return Usage(
      contextTokens: detail("context_tokens").flatMap(Int.init),
      contextWindow: detail("context_window").flatMap(Int.init),
      totalCost: detail("total_cost_usd").flatMap(Double.init),
      byModel: detail("usage_by_model")?.split(separator: "\n").map(String.init) ?? [])
  }

  static func changedFiles(_ section: EventSection) -> [ChangedFile] {
    section.details.map { ChangedFile(path: $0.title, status: $0.text) }
  }

  static func viewers(_ section: EventSection) -> [Viewer] {
    section.details.map { Viewer(id: $0.id, name: $0.title, isIdle: $0.text == "Idle") }
  }
}

// MARK: - SessionHeaderView

/// Session title, status and metadata share one row when space allows.
public struct SessionHeaderView {
  private let state: ConversationViewState
  private let showsTitle: Bool

  /// Configures a session header and whether it includes the title.
  public init(state: ConversationViewState, showsTitle: Bool = true) {
    (self.state, self.showsTitle) = (state, showsTitle)
  }

  /// Builds a header for the session title, status and metadata.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = SessionHeaderContent(frame: .zero)
    update(view, in: context)
    return view
  }

  /// Updates the header as session status or available space changes.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? SessionHeaderContent)?.show(
      primary: primary(context), secondary: secondary(context), in: context)
  }

  private func primary(_ context: NativeViewContext) -> NativeStack {
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    if showsTitle {
      let title = contentLabel(state.header.title, font: context.font(.headline), lines: 1)
      title.configureAccessibility(role: .header)
      let text = NativeStack(spacing: Theme.Spacing.tiny, views: [title])
      if let project = state.projectName {
        text.append(
          contentLabel(project, font: Theme.Typography.section, color: .secondaryText, lines: 1))
      }
      row.append(text, share: 1)
    }
    let status = SessionStatusLine(state)
    row.append(
      inspectorBadge(status.text, symbol: status.systemImage, tint: status.tint, in: context)
        .named("session-status-line"), share: showsTitle ? 0 : 1)
    if state.header.readOnly { row.append(inspectorBadge("Read only", symbol: "eye", in: context)) }
    if state.header.archived {
      row.append(inspectorBadge("Archived", symbol: "archivebox", in: context))
    }
    return row
  }

  private func secondary(_ context: NativeViewContext) -> NativeStack? {
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    if let settings = state.header.settings {
      let model = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall)
      model.append(HarnessGlyph(harness: settings.harness, size: 16).makeView(in: context))
      model.append(
        contentLabel(
          settings.modelLabel, font: context.font(.caption1), color: .secondaryText, lines: 1),
        share: 1)
      model.describeContent(
        "\(HarnessAppearance(harness: settings.harness).label), \(settings.modelLabel)")
      row.append(model, share: 1)
    }
    if let usage = state.section("usage").map(SectionReading.usage), let fraction = usage.fraction {
      row.append(gauge(usage, fraction: fraction, in: context))
    }
    if let presence = state.section("presence") {
      let viewers = SectionReading.viewers(presence)
      if !viewers.isEmpty { row.append(avatars(viewers, in: context)) }
    }
    return row.subviews.isEmpty ? nil : row
  }

  private func gauge(_ usage: SectionReading.Usage, fraction: Double, in context: NativeViewContext)
    -> NativeView
  {
    let help = usage.contextLabel
    let gauge = NativeStack(
      .horizontal, spacing: Theme.Spacing.extraSmall,
      views: [
        ProgressRing(fraction: fraction, size: 14, warnsNearFull: true).makeView(in: context),
        contentLabel(
          fraction.formatted(.percent.precision(.fractionLength(0))),
          font: .monospacedDigit(size: context.font(.caption1).pointSize), color: .secondaryText),
      ])
    gauge.explain(help)
    gauge.configureAccessibility(label: "Context used", value: help, isElement: true)
    #if os(macOS)
      gauge.setAccessibilityRole(.levelIndicator)
    #endif
    return gauge
  }

  private func avatars(_ viewers: [SectionReading.Viewer], in context: NativeViewContext)
    -> NativeView
  {
    let stack = NativeStack(.horizontal, spacing: -6)
    for viewer in viewers.prefix(4) {
      let avatar = AuthorAvatar(
        name: viewer.name, initials: viewer.initials, size: 24, isIdle: viewer.isIdle
      ).makeView(in: context)
      avatar.setSurface(
        border: .windowBackground, borderWidth: 1.5, cornerRadius: 12, continuous: false)
      stack.append(avatar)
    }
    if viewers.count > 4 {
      stack.append(
        NativeStack(
          insets: .init(leading: Theme.Spacing.medium),
          views: [
            contentLabel(
              "+\(viewers.count - 4)", font: context.font(.caption2, weight: .semibold),
              color: .secondaryText)
          ]))
    }
    let names = viewers.map(\.name).joined(separator: ", ")
    stack.explain(names)
    stack.describeContent("\(viewers.count) viewers: \(names)")
    return stack
  }
}

private final class SessionHeaderContent: NativeLayoutView {
  private let primary = NativeSlot(frame: .zero)
  private let secondary = NativeSlot(frame: .zero)
  private var margin: CGFloat = 18
  private var rtl = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubviews([primary, secondary])
    identify("session-header")
  }

  func show(primary: NativeView, secondary: NativeView?, in context: NativeViewContext) {
    (margin, rtl) = (context.layoutWidth == .compact ? 14 : 18, context.isRightToLeft)
    (self.primary.content, self.secondary.content) = (primary, secondary)
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    measure(width: limit.width, placing: false)
  }
  override func arrange(in rect: CGRect) { _ = measure(width: rect.width, placing: true) }

  private func measure(width: CGFloat?, placing: Bool) -> CGSize {
    let inset = Theme.Spacing.small
    let (first, second) = (primary.preferredSize(in: .init()), secondary.preferredSize(in: .init()))
    let ideal = first.width + (second.width > 0 ? second.width + Theme.Spacing.medium : 0)
    let available = max(0, width.map { $0 - 2 * margin } ?? ideal)
    let stacked = second.width > 0 && ideal > available
    let height = stacked ? first.height + inset + second.height : max(first.height, second.height)
    if placing {
      let (leading, trailing) = (min(available, first.width), min(available, second.width))
      primary.place(
        x: margin + (rtl ? available - leading : 0),
        y: inset + (stacked ? 0 : (height - first.height) / 2), width: leading,
        height: first.height)
      secondary.place(
        x: margin + (rtl == stacked ? available - trailing : 0),
        y: inset + (stacked ? first.height + inset : (height - second.height) / 2),
        width: trailing, height: second.height)
    }
    return CGSize(width: available + 2 * margin, height: height + 2 * inset)
  }
}

// MARK: - SessionStatusLine

/// One-line conversation status summary in precedence order.
nonisolated public struct SessionStatusLine: Hashable, Sendable {
  /// Precedence-ordered session status categories.
  public enum Kind: Hashable, Sendable {
    /// Pending decisions or reported needs-response state.
    case waiting
    /// The last turn failed.
    case failed
    /// A turn is in progress.
    case running
    /// The last turn finished.
    case finished
    /// Nothing has run yet.
    case ready
  }

  /// Current status category.
  public var kind: Kind
  /// Formatted one-line status text.
  public var text: String

  var systemImage: String {
    switch kind {
    case .waiting: "hand.raised.fill"
    case .failed: "exclamationmark.triangle.fill"
    case .running: "circle.dotted.circle"
    case .finished: "checkmark.circle"
    case .ready: "circle"
    }
  }

  @MainActor var tint: ThemeColor {
    switch kind {
    case .waiting: Theme.attention
    case .failed: Theme.failure
    case .running: Theme.running
    case .finished, .ready: Theme.secondary
    }
  }

  /// Summarizes the current conversation status into one line.
  public init(_ state: ConversationViewState) {
    let header = state.header
    let transcript = state.transcriptStatus ?? TranscriptStatus(rows: state.rows)
    let pending = state.decisions.count {
      if case .answered = state.phase(of: $0) { return false }
      return true
    }
    let waitingLabel = header.readOnly ? "Waiting for a response" : "Waiting for you"
    if pending > 0 {
      (kind, text) = (.waiting, "\(waitingLabel) \u{00B7} \(Self.count(pending, "request"))")
    } else if header.status == .needsResponse {
      (kind, text) = (.waiting, waitingLabel)
    } else if let failure = header.failureMessage {
      (kind, text) = (.failed, "Failed \u{00B7} \(failure)")
    } else if header.status == .running {
      (kind, text) = (
        .running, Self.activity(state, transcript).map { "Running \u{00B7} \($0)" } ?? "Running"
      )
    } else if transcript.isEmpty {
      (kind, text) = (.ready, "Ready")
    } else if transcript.lastInterrupted {
      (kind, text) = (.finished, "Stopped")
    } else {
      let changed = Self.changedFiles(state).map {
        "Finished \u{00B7} \(Self.count($0, "file")) changed"
      }
      (kind, text) = (.finished, changed ?? "Finished")
    }
  }

  private static func activity(
    _ state: ConversationViewState, _ transcript: TranscriptStatus
  ) -> String? {
    if let todos = state.section("todos"),
      let task = SectionReading.todos(todos).first(where: { $0.state == .inProgress }),
      !task.text.isEmpty
    {
      return task.text
    }
    return transcript.activityTitle
  }

  private static func changedFiles(_ state: ConversationViewState) -> Int? {
    let counts = state.sections.filter { $0.id.hasPrefix("files-") }.compactMap { section -> Int? in
      guard
        let count = section.summary.split(separator: " ", maxSplits: 2).first.flatMap({ Int($0) }),
        ["files in ", "file in "].contains(where: { section.summary.hasPrefix("\(count) \($0)") })
      else { return nil }
      return count
    }
    return counts.isEmpty ? nil : counts.reduce(0, +)
  }

  private static func count(_ value: Int, _ noun: String) -> String {
    value == 1 ? "1 \(noun)" : "\(value) \(noun)s"
  }
}

// MARK: - SessionChangedFilesView

final class SessionChangedFilesView: NativeLayoutView {
  let list: NativeListView<Int, Int>
  private var files: [SectionReading.ChangedFile] = []

  init(scrolls: Bool) {
    let height = max(28, ceil(NativeFont.preferredFont(forTextStyle: .body).pointSize) + 16)
    list = NativeListView(style: .plain, scrolls: scrolls, rowHeight: .fixed(height))
    super.init(frame: .zero)
    addSubview(list)
    list.configureNonSelectable(separators: true)
    list.tableView.configureAccessibility(label: "Changed Files")
    #if os(macOS)
      list.tableView.gridColor = .separatorColor
    #endif
    list.reuseID = { _ in "session-file" }
    list.makeRow = { _ in SessionFileRowView() }
    list.configureRow = { [weak self] view, index, state in
      guard let self, self.files.indices.contains(index), let cell = view as? SessionFileRowView
      else { return }
      cell.show(self.files[index], width: state.width)
    }
    list.contextMenu = { [weak self] index in
      guard let self, self.files.indices.contains(index) else { return [] }
      return copyPathListAction(self.files[index].path)
    }
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    list.scrolls ? super.preferredSize(in: limit) : list.preferredSize(in: limit)
  }

  func show(_ next: [SectionReading.ChangedFile]) {
    guard files != next else { return }
    files = next
    list.apply(rows: Array(next.indices))
    invalidateMeasurement()
  }
}
