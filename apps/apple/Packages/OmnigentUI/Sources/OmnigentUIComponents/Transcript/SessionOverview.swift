import Foundation
import Observation
import OmnigentCoreFFI
public import OmnigentPlatform
import OmnigentWorkspaceUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension NativeViewContext {
  /// The server's `session_overview` feature: the toolbar's cost chip opens the session's
  /// overview, and agents show what they cost.
  public var offersSessionOverview: Bool {
    get { self[OffersSessionOverviewOption.self] }
    set { self[OffersSessionOverviewOption.self] = newValue }
  }

  private enum OffersSessionOverviewOption: NativeContextKey {
    static let defaultValue: Bool = false
  }
}

// `nil` (no such route on the server) differs from empty (nothing priced yet), as the core's.
// swiftlint:disable discouraged_optional_collection
/// Reads the cost tags of a session and its agents, by session id; `nil` when the server has
/// none to read.
public struct AgentCostSource {
  /// Reads the tags.
  public var read: @MainActor () async -> Result<[String: String]?, LogReadFailure>

  /// Creates an agent cost source.
  public init(read: @escaping @MainActor () async -> Result<[String: String]?, LogReadFailure>) {
    self.read = read
  }
}
// swiftlint:enable discouraged_optional_collection

/// The session's overview, as the core's usage section carries it: the session's cost, each
/// model's cost (most expensive first) and the tokens of all of them.
struct SessionOverviewReading: Equatable {
  struct ModelCost: Equatable, Identifiable {
    let model: String
    let cost: String
    var id: String { model }
  }

  var cost: String?
  var models: [ModelCost] = []
  var tokens: Int?

  static func cost(in section: EventSection?) -> String? {
    section?.details.first { $0.id == "overview_cost" }?.text
  }

  init(_ section: EventSection?) {
    func detail(_ id: String) -> String? { section?.details.first { $0.id == id }?.text }
    cost = Self.cost(in: section)
    models =
      detail("overview_models")?.split(separator: "\n").map { line in
        let parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
        return ModelCost(
          model: parts.first.map(String.init) ?? "",
          cost: parts.dropFirst().first.map(String.init) ?? "")
      } ?? []
    tokens = detail("overview_tokens").flatMap { Int($0) }
  }

  /// "12.4K", as the web's compact token count.
  static func tokens(_ count: Int) -> String {
    count.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)))
  }
}

/// Each window reports its breakpoint to the session chrome that can present the overview.
@MainActor @Observable final class SessionOverviewSpace {
  var isWide = false
}

extension NativeViewContext {
  var sessionOverviewSpace: SessionOverviewSpace? {
    get { self[SessionOverviewSpaceOption.self] }
    set { self[SessionOverviewSpaceOption.self] = newValue }
  }

  private enum SessionOverviewSpaceOption: NativeContextKey {
    static let defaultValue: SessionOverviewSpace? = nil
  }
}

/// The overview breakpoint uses the full window, independent of the sidebar and inspector.
struct SessionCostChip {
  let state: ConversationViewState
  let costs: AgentCostSource?
  var changes: ChangesModel?
  var docked: NativeValue<Bool>?

  func makeView(in context: NativeViewContext) -> NativeView {
    let cost = SessionOverviewReading.cost(in: state.section("usage"))
    let button = ContentAction(cost ?? "—", in: context) {}
    let popover = PullRequestPopover()
    button.invoke = { [weak button, popover] in
      guard let button else { return }
      if let docked {
        docked.value.toggle()
        button.explain(docked.value ? "Hide session overview" : "Show session overview")
      } else if popover.isShown {
        popover.close()
      } else {
        let overview = SessionOverviewView(
          state: state, costs: costs, changes: changes,
          close: { [weak popover] in popover?.close() })
        let content = OverviewRegion(overview, in: context)
        content.popover = popover
        popover.present(content, size: content.popoverSize, from: button, in: context)
      }
    }
    button.explain(docked?.value == true ? "Hide session overview" : "Show session overview")
    button.describeContent("\(cost ?? "Unknown cost"), session overview")
    button.isHidden = !context.offersSessionOverview
    return button.named("header-session-cost")
  }
}

struct SessionOverviewView {
  let state: ConversationViewState
  let costs: AgentCostSource?
  var changes: ChangesModel?
  var docked = false
  let close: () -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    OverviewRegion(self, in: context)
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? OverviewRegion)?.apply(self, in: context)
  }
}

private final class OverviewRegion: NativeSlot {
  weak var popover: PullRequestPopover?
  var popoverSize: CGSize {
    let width: CGFloat = 300
    return CGSize(width: width, height: contentSizeThatFits(width: width).height)
  }

  private let table = NativeSlot(frame: .zero)
  private let observation = NativeObservation()
  private var input: SessionOverviewView
  private var context: NativeViewContext
  private var task: Task<Void, Never>?
  private var changesRead: Task<Void, Never>?
  private var tags = [String: String]()
  private var failure: String?

  init(_ input: SessionOverviewView, in context: NativeViewContext) {
    self.input = input
    self.context = context
    super.init(frame: .zero)
    identify("session-overview")
    let column = NativeStack(.vertical)
    let header = NativeStack(.horizontal, insets: .init(Theme.Spacing.medium), alignment: .center)
    header.append(contentLabel("Session overview", font: context.font(.headline)), share: 1)
    let close = ContentAction(
      "Hide session overview", symbol: "xmark", iconOnly: true, in: context
    ) { [weak self] in self?.input.close() }
    header.append(close)
    column.append(header)
    column.append(table, share: 1)
    content = column
    attachmentDidChange = { [weak self] attached in
      guard let self else { return }
      if attached { reload() } else { stop() }
    }
    refresh()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func apply(_ input: SessionOverviewView, in context: NativeViewContext) {
    let changed =
      self.input.state.header.id != input.state.header.id
      || SessionOverviewReading.cost(in: self.input.state.section("usage"))
        != SessionOverviewReading.cost(in: input.state.section("usage"))
      || (self.input.costs == nil) != (input.costs == nil)
      || self.input.changes !== input.changes
    self.input = input
    self.context = context
    if changed && contentIsAttached { reload() } else { refresh() }
  }

  private func refresh() {
    observation.observe { [weak self] in
      guard let self else { return }
      let state = input.state
      let rows = SessionOverviewRow.rows(
        usage: .init(state.section("usage")),
        changes: input.changes?.state.value,
        children: state.sections.filter { $0.id.hasPrefix("child-") },
        tags: tags, failure: failure)
      table.mount(SessionOverviewList(rows: rows), in: context)
      if let popover, popover.isShown { popover.resize(popoverSize) }
    }
  }

  private func stop() {
    observation.cancel()
    task?.cancel()
    changesRead?.cancel()
  }

  private func reload() {
    stop()
    tags = [:]
    failure = nil
    refresh()
    if let changes = input.changes, case .idle = changes.state {
      changesRead = Task { await changes.reload() }
    }
    guard let costs = input.costs else { return }
    task = Task { [weak self] in
      let read = await costs.read()
      guard let self, !Task.isCancelled else { return }
      switch read {
      case .success(let values): tags = values ?? [:]
      case .failure(let error): failure = error.message
      }
      refresh()
    }
  }
}

typealias SessionOverviewTable = SessionOverviewList
typealias MacSessionOverviewTable = SessionOverviewList
typealias MobileSessionOverviewTable = SessionOverviewList

// MARK: - SessionOverviewList

/// Unified session overview list backed by ``NativeListView`` on both macOS and iOS.
struct SessionOverviewList: NativeControlConfiguration {
  let rows: [SessionOverviewRow]

  typealias Coordinator = Void
  typealias Control = SessionOverviewListView

  func makeControl(context: Context) -> SessionOverviewListView {
    SessionOverviewListView(frame: .zero)
  }

  func refresh(_ view: SessionOverviewListView, context: Context) {
    view.show(rows, environment: context.environment)
  }

  func measure(
    _ proposal: ControlSizeLimit, control view: SessionOverviewListView, context: Context
  ) -> CGSize? {
    let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 300
    let height =
      proposal.height.flatMap { $0.isFinite ? $0 : nil } ?? view.preferredHeight(for: width)
    return CGSize(width: width, height: height)
  }
}

final class SessionOverviewListView: NativeLayoutView {
  let list: NativeListView<Int, SessionOverviewRow.ID>
  private var rows: [SessionOverviewRow] = []
  private var rowsByID: [SessionOverviewRow.ID: SessionOverviewRow] = [:]
  private var added: NativeColor = .systemGreen
  private var removed: NativeColor = .systemRed

  override init(frame: CGRect) {
    list = Self.makeList()
    super.init(frame: frame)
    list.preserveScrollAnchor = true
    list.selectionMode = .none
    list.highlightStyle = .none
    list.floatsGroupRows = false
    configureList()
    addSubview(list)
  }

  func show(_ next: [SessionOverviewRow], environment: NativeViewContext) {
    let nextAdded = ThemeColor.diffAdded.resolve(in: environment)
    let nextRemoved = ThemeColor.diffRemoved.resolve(in: environment)
    let styleChanged =
      added != nextAdded || removed != nextRemoved || platformStyleChanged(for: environment)
    guard styleChanged || next != rows else { return }
    let previous = rows
    added = nextAdded
    removed = nextRemoved
    rows = next
    rowsByID = Dictionary(next.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
    let headerIndex = next.firstIndex { $0.id == .agents }
    let baseSection = NativeListSection<Int, SessionOverviewRow.ID>(
      id: 0, rows: next.prefix { $0.id != .agents }.map(\.id))
    applyPlatformRows(
      next, previous: previous, baseSection: baseSection, headerIndex: headerIndex,
      environment: environment)
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width.flatMap { $0.isFinite ? $0 : nil } ?? 300
    let height =
      limit.height.flatMap { $0.isFinite ? $0 : nil } ?? preferredHeight(for: width)
    return CGSize(width: width, height: height)
  }

  #if os(macOS)
    private var rtl = false
    private var agentsRow: SessionOverviewRow?

    private static func makeList() -> NativeListView<Int, SessionOverviewRow.ID> {
      NativeListView(style: .inset, scrolls: true, rowHeight: .fixed(37))
    }

    private func configureList() {
      list.tableView.identify("session-overview-table")
      list.maximumHeight = 520
      list.contentInsets = ContentInsets(bottom: 4)
      list.rowHeight = .measured(estimated: 37) { [weak self] id, width in
        self?.macRowHeight(for: id, width: width) ?? 37
      }
      list.makeHeader = { _ in OverviewValueCell(frame: .zero) }
      list.configureHeader = { [weak self] view, _ in
        guard let self, let cell = view as? OverviewValueCell, let row = agentsRow else { return }
        cell.show(row, added: added, removed: removed, rtl: rtl)
      }
      list.makeRow = { _ in OverviewValueCell(frame: .zero) }
      list.configureRow = { [weak self] view, id, _ in
        guard let self, let cell = view as? OverviewValueCell, let row = rowsByID[id] else {
          return
        }
        cell.show(row, added: added, removed: removed, rtl: rtl)
      }
    }

    private func platformStyleChanged(for environment: NativeViewContext) -> Bool {
      (environment.layoutDirection == .rightToLeft) != rtl
    }

    private func applyPlatformRows(
      _ next: [SessionOverviewRow], previous: [SessionOverviewRow],
      baseSection: NativeListSection<Int, SessionOverviewRow.ID>, headerIndex: Int?,
      environment: NativeViewContext
    ) {
      rtl = environment.layoutDirection == .rightToLeft
      agentsRow = headerIndex.map { next[$0] }
      var sections = [baseSection]
      if let headerIndex {
        sections.append(
          NativeListSection(
            id: 1, header: .custom(reuseID: "agents-heading", height: 37),
            rows: next.dropFirst(headerIndex + 1).map(\.id)))
      }
      list.apply(sections: sections)
      if let last = next.last, last.id == .failure, previous.last != last {
        list.invalidateRowHeights([.failure])
      }
    }

    func preferredHeight(for width: CGFloat) -> CGFloat {
      guard !rows.isEmpty else { return 0 }
      let count = list.tableView.numberOfRows
      if count > 0 {
        let lastMaxY = list.tableView.rect(ofRow: count - 1).maxY
        if lastMaxY > 0 { return min(520, lastMaxY + 4) }
      }
      return min(520, list.preferredSize(in: ControlSizeLimit(width: width)).height)
    }

    private func macRowHeight(for id: SessionOverviewRow.ID, width: CGFloat) -> CGFloat {
      guard id == .failure, let item = rowsByID[id] else { return 37 }
      return max(37, OverviewValueCell.footerHeight(item.title, width: max(1, width - 14)) + 8)
    }
  #else
    private var sizeCategory: InterfaceTextSize?

    private static func makeList() -> NativeListView<Int, SessionOverviewRow.ID> {
      NativeListView(style: .insetGrouped, scrolls: true, rowHeight: .automatic(estimated: 52))
    }

    private func configureList() {
      list.tableView.contentInsetAdjustmentBehavior = .never
      list.showsSeparators = true
      list.makeUIKitCell = { _, key in UITableViewCell(style: .default, reuseIdentifier: key) }
      list.configureUIKitCell = { [weak self] cell, id, _ in
        guard let self, let row = rowsByID[id] else { return }
        configureTouchCell(cell, with: row)
      }
    }

    private func platformStyleChanged(for environment: NativeViewContext) -> Bool {
      sizeCategory != environment.dynamicTypeSize
    }

    private func applyPlatformRows(
      _ next: [SessionOverviewRow], previous: [SessionOverviewRow],
      baseSection: NativeListSection<Int, SessionOverviewRow.ID>, headerIndex: Int?,
      environment: NativeViewContext
    ) {
      if sizeCategory != environment.dynamicTypeSize {
        sizeCategory = environment.dynamicTypeSize
        list.rowHeight =
          environment.dynamicTypeSize <= .large ? .fixed(52) : .automatic(estimated: 52)
      }
      let heading = headerIndex.map { next[$0].title }
      let footer = next.last.flatMap { $0.id == .failure ? $0.title : nil }
      var sections = [baseSection]
      if let headerIndex {
        sections.append(
          NativeListSection(
            id: 1, header: heading.map(NativeListHeader.title), footer: footer,
            rows: next.dropFirst(headerIndex + 1).prefix { $0.id != .failure }.map(\.id)))
      }
      list.apply(sections: sections)
    }

    func preferredHeight(for width: CGFloat) -> CGFloat { naturalHeight }

    private var cellHeight: CGFloat {
      max(
        52,
        (UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection).lineHeight
          + 22).rounded())
    }

    var naturalHeight: CGFloat {
      let count = list.sections.reduce(0) { $0 + $1.rows.count }
      let hasFooter = list.sections.contains { $0.footer != nil }
      let height =
        CGFloat(count) * cellHeight + CGFloat(list.sections.count) * 36
        + (hasFooter ? 56 : 12)
      let available = window?.windowScene?.screen.bounds.height ?? 800
      return min(height, max(160, available * 0.75))
    }

    private func configureTouchCell(_ cell: UITableViewCell, with row: SessionOverviewRow) {
      var content = UIListContentConfiguration.valueCell()
      let large =
        traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        || sizeCategory?.isAccessibilitySize == true
      content.prefersSideBySideTextAndSecondaryText = !large
      let traits = UITraitCollection(
        preferredContentSizeCategory: (sizeCategory ?? .large).category)
      content.textProperties.font = .preferredFont(forTextStyle: .body, compatibleWith: traits)
      content.text = row.title
      content.textProperties.numberOfLines = large ? 0 : 1
      content.secondaryTextProperties.numberOfLines = large ? 0 : 1
      if case .model = row.id { content.textProperties.lineBreakMode = .byTruncatingMiddle }
      let style: UIFont.TextStyle
      if case .agent = row.id { style = .caption2 } else { style = .body }
      let size = UIFont.preferredFont(forTextStyle: style, compatibleWith: traits).pointSize
      content.secondaryTextProperties.font = .monospacedDigit(size: size)
      if let minus = row.removed {
        let value = NSMutableAttributedString(
          string: row.value, attributes: [.foregroundColor: added])
        value.append(
          NSAttributedString(string: "  " + minus, attributes: [.foregroundColor: removed]))
        content.secondaryAttributedText = value
      } else {
        content.secondaryText = row.value
      }
      cell.contentConfiguration = content
      cell.setToolTip(row.help)
      cell.isAccessibilityElement = true
      cell.accessibilityTraits = .staticText
      cell.accessibilityIdentifier = row.accessibilityID
      cell.accessibilityLabel = row.title
      cell.accessibilityValue = row.spokenValue.isEmpty ? nil : row.spokenValue
      cell.accessibilityHint = row.help == row.title ? nil : row.help
    }
  #endif
}

#if os(macOS)
  private final class OverviewValueCell: NSTableCellView {
    private let title = NativeLabel(lines: 1)
    private let value = NativeLabel(secondary: true, lines: 1)
    private var rtl = false
    private var footer = false

    static func footerHeight(_ title: String, width: CGFloat) -> CGFloat {
      let text = NSAttributedString(
        string: title, attributes: [.font: NSFont.preferredFont(forTextStyle: .caption1)])
      return ceil(
        text.boundingRect(
          with: CGSize(width: width, height: .greatestFiniteMagnitude),
          options: [.usesLineFragmentOrigin, .usesFontLeading]
        ).height)
    }

    override init(frame: NSRect) {
      super.init(frame: frame)
      addSubview(title)
      addSubview(value)
      configureAccessibility(role: .staticText, isElement: true)
      setAccessibilityChildren([])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ row: SessionOverviewRow, added: NSColor, removed: NSColor, rtl: Bool) {
      self.rtl = rtl
      let body = NSFont.preferredFont(forTextStyle: .body)
      footer = row.id == .failure
      title.maximumNumberOfLines = footer ? 0 : 1
      title.font = body
      title.lineBreakMode = .byTruncatingTail
      title.textColor = .primaryLabel
      title.value = row.title
      value.font = .monospacedDigit(size: body.pointSize)
      value.textColor = .secondaryLabel
      value.value = row.value
      switch row.id {
      case .agents:
        title.font = .boldSystemFont(ofSize: body.pointSize)
      case .failure:
        title.lineBreakMode = .byWordWrapping
        title.textColor = .secondaryLabel
        title.font = .preferredFont(forTextStyle: .caption1)
      case .model:
        title.lineBreakMode = .byTruncatingMiddle
      case .agent:
        value.font = .monospacedDigit(size: NSFont.preferredFont(forTextStyle: .caption2).pointSize)
      case .lines:
        let text = NSMutableAttributedString(
          string: row.value, attributes: [.foregroundColor: added, .font: value.font ?? body])
        if let count = row.removed {
          text.append(
            NSAttributedString(
              string: "  " + count,
              attributes: [.foregroundColor: removed, .font: value.font ?? body]))
        }
        value.attributedText = text
      default: break
      }
      title.align(rtl ? .right : .left)
      value.align(rtl ? .left : .right)
      value.isHidden = row.value.isEmpty
      toolTip = row.help ?? (row.id == .failure ? row.title : nil)
      identify(row.accessibilityID)
      configureAccessibility(
        label: row.title, value: row.spokenValue,
        role: row.id == .agents ? .header : .staticText)
      needsLayout = true
    }

    override func layout() {
      super.layout()
      let pad: CGFloat = 7
      let inner = max(0, bounds.width - 2 * pad)
      let valueWidth =
        value.isHidden ? 0 : min(ceil(value.intrinsicContentSize.width), floor(inner * 0.55))
      let labelWidth = max(0, inner - valueWidth - (valueWidth == 0 ? 0 : pad))
      let labelHeight =
        footer
        ? max(0, bounds.height - 8) : min(bounds.height, ceil(title.intrinsicContentSize.height))
      let valueHeight = min(bounds.height, ceil(value.intrinsicContentSize.height))
      title.place(
        x: rtl ? bounds.maxX - pad - labelWidth : pad, y: floor((bounds.height - labelHeight) / 2),
        width: labelWidth, height: labelHeight)
      value.place(
        x: rtl ? pad : bounds.maxX - pad - valueWidth, y: floor((bounds.height - valueHeight) / 2),
        width: valueWidth, height: valueHeight)
    }
  }
#endif

// MARK: - SessionOverviewRow

/// Values displayed in the docked overview and the cost popover.
struct SessionOverviewRow: Equatable, Identifiable {
  enum ID: Hashable {
    case cost
    case model(String)
    case tokens, files, lines, agents
    case agent(String)
    case failure
  }

  let id: ID
  let title: String
  var value = ""
  var removed: String?

  var accessibilityID: String? {
    switch id {
    case .cost: "session-overview-cost"
    case .files: "session-overview-files"
    case .lines: "session-overview-lines"
    case .agent where !value.isEmpty: "subagent-cost"
    default: nil
    }
  }

  var help: String? {
    switch id {
    case .model: return title
    case .agent where !value.isEmpty:
      return value.hasPrefix("~") ? String(localized: "Estimated cost") : String(localized: "Cost")
    default: return nil
    }
  }

  var spokenValue: String {
    switch id {
    case .agent where !value.isEmpty:
      return value.hasPrefix("~")
        ? String(localized: "Estimated cost \(value)") : String(localized: "Cost \(value)")
    case .lines: return [value, removed].compactMap { $0 }.joined(separator: ", ")
    default: return value
    }
  }

  static func rows(
    usage: SessionOverviewReading, changes: ChangesList?, children: [EventSection],
    tags: [String: String], failure: String?
  ) -> [Self] {
    var rows = [
      Self(
        id: .cost, title: String(localized: "Session cost"),
        value: usage.cost ?? String(localized: "Unavailable"))
    ]
    for model in usage.models {
      rows.append(Self(id: .model(model.model), title: model.model, value: model.cost))
    }
    if let tokens = usage.tokens {
      rows.append(
        Self(
          id: .tokens, title: String(localized: "Tokens"),
          value: SessionOverviewReading.tokens(tokens)))
    }
    if let changes, !changes.files.isEmpty {
      rows.append(
        Self(
          id: .files, title: String(localized: "Files changed"),
          value: changes.files.count.formatted()))
      if changes.files.contains(where: { $0.linesAdded != nil || $0.linesRemoved != nil }) {
        rows.append(
          Self(
            id: .lines, title: String(localized: "Lines"),
            value: "+\(changes.totals.linesAdded.formatted())",
            removed: "\u{2212}\(changes.totals.linesRemoved.formatted())"))
      }
    }
    if !children.isEmpty {
      rows.append(Self(id: .agents, title: String(localized: "Sub-agents")))
      for child in children {
        rows.append(
          Self(
            id: .agent(child.id), title: child.title,
            value: child.sessionId.flatMap { tags[$0] } ?? ""))
      }
      if let failure {
        rows.append(Self(id: .failure, title: String(localized: "Costs unavailable: \(failure)")))
      }
    }
    return rows
  }
}
