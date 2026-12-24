import Foundation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The session inspector: configuration, usage, plan, viewers, changed files, subagents,
/// environment, other sections the core reports, and the lifecycle history.
public struct SessionInspectorView {
  private let sections: SessionInspectorSections
  private let actions: ConversationActions

  /// Creates the session inspector for `state` and `actions`.
  public init(state: ConversationViewState, actions: ConversationActions = ConversationActions()) {
    sections = SessionInspectorSections(state)
    self.actions = actions
  }

  /// Builds the session information panel from its sections.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    SessionInspectorContent(sections: sections, in: environment(context))
  }

  /// Refreshes the displayed session details and their available actions.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? SessionInspectorContent)?.show(sections, in: environment(context))
  }

  private func environment(_ input: NativeViewContext) -> NativeViewContext {
    var context = input
    context.conversationActions = actions
    return context
  }
}

private final class SessionInspectorContent: NativeLayoutView {
  private let panel: BoundControl<SessionInspectorList>
  private var observer: NativeDefaultsObservation?
  private var wrapsCode: Bool
  private static let wrap = NativeValue(
    get: { UserDefaults.standard.object(forKey: codeBlockWordWrapKey) as? Bool ?? true },
    set: { UserDefaults.standard.set($0, forKey: codeBlockWordWrapKey) })

  init(sections: SessionInspectorSections, in context: NativeViewContext) {
    wrapsCode = Self.wrap.value
    panel = SessionInspectorList(sections: sections, wrap: Self.wrap).makeView(in: context)
    super.init(frame: .zero)
    addSubview(panel)
    identify("session-inspector")
    observer = NativeDefaultsObservation(.standard) { [weak self] in
      guard let self, self.wrapsCode != Self.wrap.value else { return }
      self.show(self.panel.configuration.sections, in: self.panel.context.environment)
    }
  }

  func show(_ sections: SessionInspectorSections, in context: NativeViewContext) {
    wrapsCode = Self.wrap.value
    panel.apply(SessionInspectorList(sections: sections, wrap: Self.wrap), in: context)
  }
}

// MARK: - SessionInspectorFacts

/// The ordered facts in the inspector's Session group, including facts arriving after connection.
struct SessionInspectorFact: Identifiable, Equatable {
  enum Face: Equatable {
    case text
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
    var rows = [
      Self(
        id: "status", title: String(localized: "Status"), value: status.label, face: .status(status)
      )
    ]
    if let settings = header.settings {
      rows += [
        Self(
          id: "harness", title: String(localized: "Harness"),
          value: HarnessAppearance(harness: settings.harness).label,
          face: .harness(settings.harness)),
        Self(id: "model", title: String(localized: "Model"), value: settings.modelLabel),
        Self(
          id: "reasoning", title: String(localized: "Reasoning"),
          value: state.effortTitle ?? reported(settings.reasoningEffort)),
      ]
      if let routing = settings.routingMode {
        rows.append(
          Self(id: "routing", title: String(localized: "Routing"), value: routing.capitalized))
      }
      rows.append(
        Self(
          id: "host", title: String(localized: "Host"), value: connectivity(settings.hostOnline),
          face: .dot(dotColor(settings.hostOnline))))
      rows.append(
        Self(
          id: "runner", title: String(localized: "Runner"),
          value: settings.runnerBound == false ? "Not bound" : connectivity(settings.runnerOnline),
          face: .dot(dotColor(settings.runnerOnline))))
    }
    for id in ["permission", "approval", "collaboration"] {
      if let section = state.section(id) {
        rows.append(
          Self(
            id: id, title: section.title,
            value: id == "collaboration"
              ? section.summary : state.approvalModeTitle ?? section.summary))
      }
    }
    if let failure = header.failureMessage {
      rows.append(
        Self(
          id: "failure", title: String(localized: "Last failure"), value: failure, face: .failure))
    }
    rows.append(
      Self(id: "id", title: String(localized: "Session ID"), value: header.id, face: .sessionID))
    return rows
  }

  private static func reported(_ value: ReportedValue) -> String {
    switch value {
    case .notReported: "Not reported"
    case .harnessDefault: "Harness default"
    case .value(let value): value.capitalized
    }
  }

  // The core can omit the reported connectivity.
  // swiftlint:disable:next discouraged_optional_boolean
  private static func connectivity(_ online: Bool?) -> String {
    switch online {
    case true?: "Online"
    case false?: "Offline"
    case nil: "Unknown"
    }
  }

  // swiftlint:disable:next discouraged_optional_boolean
  private static func dotColor(_ online: Bool?) -> ThemeColor {
    switch online {
    case true?: Theme.running
    case false?: Theme.failure
    case nil: Theme.secondary
    }
  }
}

// MARK: - SessionInspectorSections

/// The same grouping and ordering for the Mac form and the mobile table.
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
    sessionID = state.header.id
    facts = SessionInspectorFact.rows(state)
    lifecycle = state.lifecycleRows
    for section in state.sections {
      switch section.id {
      case "status", "collaboration", "permission", "approval", "superseded", "startup":
        continue
      case "usage": usage = SectionReading.usage(section)
      case "todos": todos = SectionReading.todos(section)
      case "presence": viewers = SectionReading.viewers(section)
      case "sandbox", "mcp", "terminal-pending": environment.append(section)
      default:
        if section.id.hasPrefix("files-") {
          files.append(section)
        } else if section.id.hasPrefix("child-") {
          children.append(section)
        } else if section.id.hasPrefix("resource-") {
          environment.append(section)
        } else {
          others.append(section)
        }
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

/// Session resources and recorded activities share the same native disclosure and details.
struct SessionInspectorResource: Equatable {
  let section: EventSection
  let activitySymbol: String?

  init(_ section: EventSection) {
    self.section = section
    activitySymbol = nil
  }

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

/// Reads the core's `EventSection`s (`reducer::presentation::sections`) by their stable ids.
/// Only display parsing lives here; the sections are built by the core.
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

    /// A one-letter status, like `git status --short`.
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

  /// Todos from the `todos` section, whose detail titles read `<Status>: <content>`.
  static func todos(_ section: EventSection) -> [Todo] {
    section.details.map { detail in
      let prefix = detail.title.split(separator: ":", maxSplits: 1).first.map(String.init) ?? ""
      let state: TodoState =
        switch prefix.lowercased() {
        case "completed": .completed
        case "in progress": .inProgress
        default: .pending
        }
      return Todo(id: detail.id, state: state, text: detail.text)
    }
  }

  static func usage(_ section: EventSection) -> Usage {
    func detail(_ id: String) -> String? { section.details.first { $0.id == id }?.text }
    return Usage(
      contextTokens: detail("context_tokens").flatMap { Int($0) },
      contextWindow: detail("context_window").flatMap { Int($0) },
      totalCost: detail("total_cost_usd").flatMap { Double($0) },
      byModel: detail("usage_by_model")?.split(separator: "\n").map(String.init) ?? [])
  }

  static func changedFiles(_ section: EventSection) -> [ChangedFile] {
    section.details.map { ChangedFile(path: $0.title, status: $0.text) }
  }

  struct Viewer: Hashable, Identifiable {
    let id: String
    let name: String
    let isIdle: Bool

    /// As the web's: an email's local part, split on `.`, `_`, `-` and `+` ("alice.smith@x" is
    /// "AS", "bob@x" is "B"); a name splits on spaces.
    var initials: String {
      let local = name.split(separator: "@").first.map(String.init) ?? name
      let parts = local.split(whereSeparator: { " ._-+".contains($0) })
      return parts.prefix(2).compactMap(\.first).map(String.init).joined().uppercased()
    }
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
    self.state = state
    self.showsTitle = showsTitle
  }

  /// Builds a header for the session title, status and metadata.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = SessionHeaderContent(frame: .zero)
    update(view, in: context)
    return view
  }

  /// Updates the header as session status or available space changes.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    guard let header = view as? SessionHeaderContent else { return }
    header.show(primary: primary(context), secondary: secondary(context), in: context)
  }

  private func primary(_ context: NativeViewContext) -> NativeStack {
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    if showsTitle {
      let text = NativeStack(spacing: Theme.Spacing.tiny)
      let title = contentLabel(state.header.title, font: context.font(.headline), lines: 1)
      title.configureAccessibility(role: .header)
      text.append(title)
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
    let tokens = usage.contextTokens.map { $0.formatted() } ?? "?"
    let window = usage.contextWindow.map { $0.formatted() } ?? "?"
    let help = "\(tokens) of \(window) context tokens"
    let size = context.font(.caption1).pointSize
    let label = contentLabel(
      fraction.formatted(.percent.precision(.fractionLength(0))),
      font: .monospacedDigitSystemFont(ofSize: size, weight: .regular), color: .secondaryText)
    let gauge = NativeStack(
      .horizontal, spacing: Theme.Spacing.extraSmall,
      views: [
        ProgressRing(fraction: fraction, size: 14, warnsNearFull: true).makeView(in: context),
        label,
      ])
    gauge.explain(help)
    gauge.describeContent("Context used")
    #if os(macOS)
      gauge.setAccessibilityElement(true)
      gauge.setAccessibilityRole(.levelIndicator)
      gauge.setAccessibilityValue(help)
    #else
      gauge.isAccessibilityElement = true
      gauge.accessibilityValue = help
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
      )
      .makeView(in: context)
      #if os(macOS)
        let borderColor = NSColor.windowBackgroundColor
      #else
        let borderColor = UIColor.systemBackground
      #endif
      avatar.setSurface(border: borderColor, borderWidth: 1.5, cornerRadius: 12, continuous: false)
      stack.append(avatar)
    }
    if viewers.count > 4 {
      let count = contentLabel(
        "+\(viewers.count - 4)", font: context.font(.caption2, weight: .semibold),
        color: .secondaryText)
      stack.append(NativeStack(insets: .init(leading: Theme.Spacing.medium), views: [count]))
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
    addSubview(primary)
    addSubview(secondary)
    identify("session-header")
  }

  func show(primary: NativeView, secondary: NativeView?, in context: NativeViewContext) {
    margin = context.layoutWidth == .compact ? 14 : 18
    rtl = context.isRightToLeft
    self.primary.content = primary
    self.secondary.content = secondary
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    measure(width: limit.width, placing: false)
  }

  override func arrange(in rect: CGRect) {
    _ = measure(width: rect.width, placing: true)
  }

  private func measure(width: CGFloat?, placing: Bool) -> CGSize {
    let inset = Theme.Spacing.small
    let first = primary.preferredSize(in: .init())
    let second = secondary.preferredSize(in: .init())
    let ideal = first.width + (second.width > 0 ? second.width + Theme.Spacing.medium : 0)
    let available = max(0, width.map { $0 - 2 * margin } ?? ideal)
    let stacked = second.width > 0 && ideal > available
    let height = stacked ? first.height + inset + second.height : max(first.height, second.height)
    if placing {
      let leading = min(available, first.width)
      let trailing = min(available, second.width)
      primary.place(
        in: CGRect(
          x: margin + (rtl ? available - leading : 0),
          y: inset + (stacked ? 0 : (height - first.height) / 2), width: leading,
          height: first.height))
      secondary.place(
        in: CGRect(
          x: margin + (rtl == stacked ? available - trailing : 0),
          y: inset + (stacked ? first.height + inset : (height - second.height) / 2),
          width: trailing, height: second.height))
    }
    return CGSize(width: available + 2 * margin, height: height + 2 * inset)
  }
}

extension SessionStatusLine {
  /// A glyph that never suggests progress while the session waits.
  var systemImage: String {
    switch kind {
    case .waiting: "hand.raised.fill"
    case .failed: "exclamationmark.triangle.fill"
    case .running: "circle.dotted.circle"
    case .finished: "checkmark.circle"
    case .ready: "circle"
    }
  }

  /// Pink only for "needs you".
  var tint: ThemeColor {
    switch kind {
    case .waiting: Theme.attention
    case .failed: Theme.failure
    case .running: Theme.running
    case .finished, .ready: Theme.secondary
    }
  }
}

// MARK: - SessionStatusLine

/// The session header's one status line: `Waiting for you · 2 requests`,
/// `Failed · <reason>`, `Running · <current activity>`, `Finished · 3 files changed` or `Stopped`.
///
/// It reads only what the conversation reports: the pending decision cards (the same ones the
/// decision dock counts), the header's status and failure, the plan's in-progress task or an
/// in-progress tool row, and the changed-files sections. A session with pending decisions is
/// never shown as running.
nonisolated public struct SessionStatusLine: Hashable, Sendable {
  /// Which state the line describes, in precedence order.
  public enum Kind: Hashable, Sendable {
    /// Pending decisions (or a reported pending state whose cards have not loaded).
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

  /// The state.
  public var kind: Kind
  /// The line, for example `Waiting for you · 7 requests`.
  public var text: String

  /// Summarizes the current conversation status into one line.
  public init(_ state: ConversationViewState) {
    let header = state.header
    let transcript = state.transcriptStatus ?? TranscriptStatus(rows: state.rows)
    let pending = state.decisions.count { card in
      switch state.phase(of: card) {
      case .pending, .resolving, .failed: true
      case .answered: false
      }
    }
    if pending > 0 {
      kind = .waiting
      let who = header.readOnly ? "Waiting for a response" : "Waiting for you"
      text = "\(who) \u{00B7} \(Self.count(pending, "request"))"
    } else if header.status == .needsResponse {
      kind = .waiting
      text = header.readOnly ? "Waiting for a response" : "Waiting for you"
    } else if let failure = header.failureMessage {
      kind = .failed
      text = "Failed \u{00B7} \(failure)"
    } else if header.status == .running {
      kind = .running
      text = Self.activity(state, transcript).map { "Running \u{00B7} \($0)" } ?? "Running"
    } else if transcript.isEmpty {
      kind = .ready
      text = "Ready"
    } else if transcript.lastInterrupted {
      kind = .finished
      text = "Stopped"
    } else {
      kind = .finished
      text =
        Self.changedFiles(state).map { "Finished \u{00B7} \(Self.count($0, "file")) changed" }
        ?? "Finished"
    }
  }

  /// The plan's in-progress task, else the latest in-progress tool's title.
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

  /// Files across the loaded changed-files sections (`<N> file(s) in <environment>`), or `nil`
  /// when none reported a count.
  private static func changedFiles(_ state: ConversationViewState) -> Int? {
    let counts = state.sections.filter { $0.id.hasPrefix("files-") }.compactMap { section in
      section.summary.split(separator: " ", maxSplits: 2).first.flatMap { Int($0) }
        .flatMap { count in
          let isCount = ["files in ", "file in "].contains {
            section.summary.hasPrefix("\(count) \($0)")
          }
          return isCount ? count : nil
        }
    }
    return counts.isEmpty ? nil : counts.reduce(0, +)
  }

  private static func count(_ value: Int, _ noun: String) -> String {
    value == 1 ? "1 \(noun)" : "\(value) \(noun)s"
  }
}

// MARK: - SessionChangedFilesList

/// Cross-platform changed-files list backed by ``NativeListView``.
struct SessionChangedFilesList: NativeControlConfiguration {
  let files: [SectionReading.ChangedFile]
  var scrolls = false

  typealias Coordinator = Void
  typealias Control = SessionChangedFilesView

  func makeControl(context: Context) -> SessionChangedFilesView {
    SessionChangedFilesView(scrolls: scrolls)
  }

  func refresh(_ view: SessionChangedFilesView, context: Context) {
    view.show(files)
  }
}

final class SessionChangedFilesView: NativeLayoutView {
  let list: NativeListView<Int, Int>
  private var files: [SectionReading.ChangedFile] = []

  init(scrolls: Bool) {
    let height = max(28, ceil(NativeFont.preferredFont(forTextStyle: .body).pointSize) + 16)
    list = NativeListView(style: .plain, scrolls: scrolls, rowHeight: .fixed(height))
    super.init(frame: .zero)
    addSubview(list)
    list.selectionMode = .none
    list.highlightStyle = .none
    list.showsSeparators = true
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
      let path = self.files[index].path
      return [
        NativeListAction(title: String(localized: "Copy Path"), symbol: "doc.on.doc") {
          Pasteboard.copy(path)
        }
      ]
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
