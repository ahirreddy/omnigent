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
  private enum OffersOverviewTag {}
  /// Whether the server's session-overview cost chip and per-agent costs are shown.
  public var offersSessionOverview: Bool {
    get { self[FalseContextKey<OffersOverviewTag>.self] }
    set { self[FalseContextKey<OffersOverviewTag>.self] = newValue }
  }
  var sessionOverviewSpace: SessionOverviewSpace? {
    get { self[TypeKey<SessionOverviewSpace>.self] }
    set { self[TypeKey<SessionOverviewSpace>.self] = newValue }
  }
}
// swiftlint:disable discouraged_optional_collection
/// Reads the cost tags of a session and its agents by session id.
public struct AgentCostSource {
  /// Reads the tags.
  public var read: @MainActor () async -> Result<[String: String]?, LogReadFailure>
  /// Creates an agent cost source.
  public init(read: @escaping @MainActor () async -> Result<[String: String]?, LogReadFailure>) {
    self.read = read
  }
}
// swiftlint:enable discouraged_optional_collection
struct SessionOverviewReading: Equatable {
  struct ModelCost: Equatable, Identifiable {
    let model, cost: String
    var id: String { model }
  }
  var cost: String?
  var models: [ModelCost] = []
  var tokens: Int?
  static func detail(_ id: String, in sec: EventSection?) -> String? {
    sec?.details.first { $0.id == id }?.text
  }
  static func cost(in sec: EventSection?) -> String? { detail("overview_cost", in: sec) }
  init(_ sec: EventSection?) {
    cost = Self.cost(in: sec)
    models =
      Self.detail("overview_models", in: sec)?.split(separator: "\n").map { line in
        let parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
        return ModelCost(model: String(parts[0]), cost: parts.count > 1 ? String(parts[1]) : "")
      } ?? []
    tokens = Self.detail("overview_tokens", in: sec).flatMap(Int.init)
  }
  static func tokens(_ count: Int) -> String {
    count.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)))
  }
}
@MainActor @Observable final class SessionOverviewSpace { var isWide = false }
struct SessionCostChip {
  let state: ConvState
  let costs: AgentCostSource?
  var changes: ChangesModel?
  var docked: NativeValue<Bool>?
  func makeView(in ctx: TabCtx) -> NativeView {
    let cost = SessionOverviewReading.cost(in: state.section("usage"))
    let pop = PullRequestPopover()
    let btn = ContentAction(cost ?? "—", in: ctx) {}
    btn.invoke = { [weak btn, pop] in
      guard let btn else { return }
      if let docked {
        docked.value.toggle()
        btn.explain(docked.value ? "Hide session overview" : "Show session overview")
      } else if pop.isShown {
        pop.close()
      } else {
        let ovw = SessionOverviewView(state: state, costs: costs, changes: changes) { [weak pop] in
          pop?.close()
        }
        let body = OverviewBox(ovw, in: ctx)
        body.popover = pop
        pop.present(body, size: body.popoverSize, from: btn, in: ctx)
      }
    }
    btn.explain(docked?.value == true ? "Hide session overview" : "Show session overview")
    btn.describeContent("\(cost ?? "Unknown cost"), session overview")
    btn.isHidden = !ctx.offersSessionOverview
    return btn.named("header-session-cost")
  }
}
struct SessionOverviewView: SlotContent {
  let state: ConvState
  let costs: AgentCostSource?
  var changes: ChangesModel?
  var docked = false
  let close: () -> Void
  func makeView(in ctx: TabCtx) -> NativeView { OverviewBox(self, in: ctx) }
  func update(_ view: NativeView, in ctx: TabCtx) { (view as? OverviewBox)?.apply(self, in: ctx) }
}
private final class OverviewBox: NativeSlot {
  weak var popover: PullRequestPopover?
  var popoverSize: CGSize { cgSize(300, contentSizeThatFits(width: 300).height) }
  private let (table, observation) = (NativeSlot(), NativeObservation())
  private var (input, ctx): (SessionOverviewView, TabCtx)
  private var (task, changesRead) = (nil as Task<Void, Never>?, nil as Task<Void, Never>?)
  private var (tags, failure) = ([:] as [String: String], nil as String?)
  init(_ input: SessionOverviewView, in ctx: TabCtx) {
    (self.input, self.ctx) = (input, ctx)
    super.init(frame: .zero)
    identify("session-overview")
    let close = ctx.button("Hide session overview", symbol: "xmark", iconOnly: true) {
      [weak self] in
      self?.input.close()
    }
    let head = NativeStack.spread(
      ctx.text("Session overview", style: .headline), [close], spacing: 0, insets: .medium)
    content = NativeStack.columnFilling([head], fill: table)
    attachmentDidChange = { [weak self] in if $0 { self?.reload() } else { self?.stop() } }
    refresh()
  }
  required init?(coder: NSCoder) { nil }
  func apply(_ input: SessionOverviewView, in ctx: TabCtx) {
    let changed =
      self.input.state.header.id != input.state.header.id
      || SessionOverviewReading.cost(in: self.input.state.section("usage"))
        != SessionOverviewReading.cost(in: input.state.section("usage"))
      || (self.input.costs == nil) != (input.costs == nil) || self.input.changes !== input.changes
    (self.input, self.ctx) = (input, ctx)
    if changed && contentIsAttached { reload() } else { refresh() }
  }
  private func refresh() {
    observation.observe { [weak self] in
      guard let self else { return }
      let state = input.state
      let rows = SessionOverviewRow.rows(
        usage: .init(state.section("usage")), changes: input.changes?.state.value,
        children: state.sections.filter { $0.id.hasPrefix("child-") }, tags: tags, failure: failure)
      table.mount(MobileSessionOverviewTable(rows: rows), in: ctx)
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
    (tags, failure) = ([:], nil)
    refresh()
    if let changes = input.changes, case .idle = changes.state {
      changesRead = Task { await changes.reload() }
    }
    guard let costs = input.costs else { return }
    task = Task { [weak self] in
      let read = await costs.read()
      guard let self, !Task.isCancelled else { return }
      if case .success(let vals) = read { tags = vals ?? [:] }
      if case .failure(let err) = read { failure = err.message }
      refresh()
    }
  }
}
struct MobileSessionOverviewTable: NativeControlConfiguration {
  let rows: [SessionOverviewRow]
  typealias Coordinator = Void
  typealias Control = SessionOverviewListView
  func makeControl(context: Context) -> SessionOverviewListView { .init(frame: .zero) }
  func refresh(_ view: SessionOverviewListView, context: Context) {
    view.show(rows, environment: context.environment)
  }
  func measure(_ prop: ControlSizeLimit, control: SessionOverviewListView, context: Context)
    -> CGSize?
  { control.preferredSize(in: prop) }
}
final class SessionOverviewListView: NativeLayoutView {
  private typealias Section = NativeListSection<Int, SessionOverviewRow.ID>
  let list: NativeListView<Int, SessionOverviewRow.ID>
  private var rows: [SessionOverviewRow] = []
  private var rowsByID: [SessionOverviewRow.ID: SessionOverviewRow] = [:]
  private var (added, removed) = (NativeColor.systemGreen, NativeColor.systemRed)
  override init(frame: CGRect) {
    list = NativeListView(
      style: platformValue(mac: .inset, ios: .insetGrouped), scrolls: true,
      rowHeight: platformValue(mac: .fixed(37), ios: .automatic(estimated: 52)))
    super.init(frame: frame)
    (list.preserveScrollAnchor, list.selectionMode) = (true, .none)
    (list.highlightStyle, list.floatsGroupRows) = (.none, false)
    configureList()
    addSubview(list)
  }
  func show(_ next: [SessionOverviewRow], environment env: TabCtx) {
    let (nextAdd, nextRem) = (env.tint(.diffAdded), env.tint(.diffRemoved))
    let styled = added != nextAdd || removed != nextRem || platformStyleChanged(env)
    guard styled || next != rows else { return }
    let prev = rows
    (added, removed, rows, rowsByID) = (nextAdd, nextRem, next, next.keyed(by: \.id))
    let headerIdx = next.firstIndex { $0.id == .agents }
    let base = Section(id: 0, rows: next.prefix { $0.id != .agents }.map(\.id))
    let extra: [Section]
    #if os(macOS)
      (rtl, agentsRow) = (env.isRightToLeft, headerIdx.map { next[$0] })
      extra =
        headerIdx.map {
          [
            Section(
              id: 1, header: .custom(reuseID: "agents-heading", height: 37),
              rows: next.dropFirst($0 + 1).map(\.id))
          ]
        } ?? []
    #else
      if sizeCategory != env.dynamicTypeSize {
        sizeCategory = env.dynamicTypeSize
        list.rowHeight = env.dynamicTypeSize <= .large ? .fixed(52) : .automatic(estimated: 52)
      }
      let footer = next.last.flatMap { $0.id == .failure ? $0.title : nil }
      extra =
        headerIdx.map {
          let ids = next.dropFirst($0 + 1).prefix { $0.id != .failure }.map(\.id)
          return [Section(id: 1, header: .title(next[$0].title), footer: footer, rows: ids)]
        } ?? []
    #endif
    list.apply(sections: [base] + extra)
    #if os(macOS)
      if let last = next.last, last.id == .failure, prev.last != last {
        list.invalidateRowHeights([.failure])
      }
    #endif
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width.flatMap { $0.isFinite ? $0 : nil } ?? 300
    let height = limit.height.flatMap { $0.isFinite ? $0 : nil } ?? preferredHeight(for: width)
    return cgSize(width, height)
  }
  #if os(macOS)
    private var (rtl, agentsRow) = (false, nil as SessionOverviewRow?)
    private func platformStyleChanged(_ env: TabCtx) -> Bool { env.isRightToLeft != rtl }
    private func showCell(_ view: NSView, _ row: SessionOverviewRow?) {
      if let cell = view as? OverviewValueCell, let row {
        cell.show(row, added: added, removed: removed, rtl: rtl)
      }
    }
    private func configureList() {
      list.tableView.identify("session-overview-table")
      (list.maximumHeight, list.contentInsets) = (520, ContentInsets(bottom: 4))
      list.rowHeight = .measured(estimated: 37) { [weak self] id, width in
        guard let self, id == .failure, let item = rowsByID[id] else { return 37 }
        return max(37, OverviewValueCell.footerHeight(item.title, width: max(1, width - 14)) + 8)
      }
      list.makeHeader = { _ in OverviewValueCell(frame: .zero) }
      list.makeRow = { _ in OverviewValueCell(frame: .zero) }
      list.configureHeader = { [weak self] view, _ in self?.showCell(view, self?.agentsRow) }
      list.configureRow = { [weak self] view, id, _ in self?.showCell(view, self?.rowsByID[id]) }
    }
    func preferredHeight(for width: CGFloat) -> CGFloat {
      guard !rows.isEmpty else { return 0 }
      let count = list.tableView.numberOfRows
      if count > 0, list.tableView.rect(ofRow: count - 1).maxY > 0 {
        return min(520, list.tableView.rect(ofRow: count - 1).maxY + 4)
      }
      return min(520, list.preferredSize(in: ControlSizeLimit(width: width)).height)
    }
  #else
    private var sizeCategory: InterfaceTextSize?
    private func platformStyleChanged(_ env: TabCtx) -> Bool { sizeCategory != env.dynamicTypeSize }
    private func configureList() {
      (list.tableView.contentInsetAdjustmentBehavior, list.showsSeparators) = (.never, true)
      list.makeUIKitCell = { _, key in UITableViewCell(style: .default, reuseIdentifier: key) }
      list.configureUIKitCell = { [weak self] cell, id, _ in
        guard let self, let row = rowsByID[id] else { return }
        var cfg = UIListContentConfiguration.valueCell()
        let large =
          traitCollection.preferredContentSizeCategory.isAccessibilityCategory
          || sizeCategory?.isAccessibilitySize == true
        let traits = UITraitCollection(
          preferredContentSizeCategory: (sizeCategory ?? .large).category)
        (cfg.prefersSideBySideTextAndSecondaryText, cfg.text, cfg.textProperties.font) = (
          !large, row.title, .preferredFont(forTextStyle: .body, compatibleWith: traits)
        )
        let lines = large ? 0 : 1
        cfg.textProperties.numberOfLines = lines
        cfg.secondaryTextProperties.numberOfLines = lines
        if case .model = row.id { cfg.textProperties.lineBreakMode = .byTruncatingMiddle }
        let style: UIFont.TextStyle = if case .agent = row.id { .caption2 } else { .body }
        cfg.secondaryTextProperties.font = .monospacedDigit(
          size: UIFont.preferredFont(forTextStyle: style, compatibleWith: traits).pointSize)
        if row.removed != nil {
          cfg.secondaryAttributedText = row.attributedLines(
            added: added, removed: removed, font: nil)
        } else {
          cfg.secondaryText = row.value
        }
        cell.contentConfiguration = cfg
        cell.setToolTip(row.help)
        cell.configureAccessibility(
          id: row.accessibilityID, label: row.title,
          value: row.spokenValue.isEmpty ? nil : row.spokenValue,
          help: row.help == row.title ? nil : row.help, role: .staticText, isElement: true)
      }
    }
    func preferredHeight(for width: CGFloat) -> CGFloat { naturalHeight }
    var naturalHeight: CGFloat {
      let line = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection)
        .lineHeight
      let count = list.sections.reduce(0) { $0 + $1.rows.count }
      let hgt =
        CGFloat(count) * max(52, (line + 22).rounded()) + CGFloat(list.sections.count) * 36
        + (list.sections.contains { $0.footer != nil } ? 56 : 12)
      return min(hgt, max(160, (window?.windowScene?.screen.bounds.height ?? 800) * 0.75))
    }
  #endif
}
#if os(macOS)
  private final class OverviewValueCell: NSTableCellView {
    private let (title, value) = (NativeLabel(lines: 1), NativeLabel(secondary: true, lines: 1))
    private var (rtl, footer) = (false, false)
    static func footerHeight(_ title: String, width: CGFloat) -> CGFloat {
      ceil(
        AttrStr.styled(title, font: .preferredFont(forTextStyle: .caption1)).boundingRect(
          with: cgSize(width, .greatestFiniteMagnitude),
          options: [.usesLineFragmentOrigin, .usesFontLeading]
        ).height)
    }
    override init(frame: NSRect) {
      super.init(frame: frame)
      addSubviews([title, value])
      configureAccessibility(role: .staticText, isElement: true)
      setAccessibleElements([])
    }
    required init?(coder: NSCoder) { nil }
    func show(_ row: SessionOverviewRow, added: NSColor, removed: NSColor, rtl: Bool) {
      let body = NSFont.preferredFont(forTextStyle: .body)
      (self.rtl, footer) = (rtl, row.id == .failure)
      (title.maximumNumberOfLines, title.font) = (footer ? 0 : 1, body)
      (title.lineBreakMode, title.textColor) = (.byTruncatingTail, .primaryLabel)
      title.value = row.title
      let mono = NSFont.monospacedDigit(size: body.pointSize)
      (value.font, value.textColor, value.value) = (mono, .secondaryLabel, row.value)
      switch row.id {
      case .agents: title.font = .boldSystemFont(ofSize: body.pointSize)
      case .failure:
        (title.lineBreakMode, title.textColor, title.font) = (
          .byWordWrapping, .secondaryLabel, .preferredFont(forTextStyle: .caption1)
        )
      case .model: title.lineBreakMode = .byTruncatingMiddle
      case .agent:
        value.font = .monospacedDigit(size: NSFont.preferredFont(forTextStyle: .caption2).pointSize)
      case .lines:
        value.attributedText = row.attributedLines(
          added: added, removed: removed, font: value.font ?? body)
      default: break
      }
      title.alignRTL(rtl)
      value.alignRTL(!rtl)
      let tip = row.help ?? (footer ? row.title : nil)
      (value.isHidden, toolTip, needsLayout) = (row.value.isEmpty, tip, true)
      a11y(
        id: row.accessibilityID, label: row.title, value: row.spokenValue,
        role: row.id == .agents ? .header : .staticText)
    }
    override func layout() {
      super.layout()
      let (pad, inner, hgt) = (CGFloat(7), max(0, bounds.width - 14), bounds.height)
      let valW =
        value.isHidden ? 0 : min(ceil(value.intrinsicContentSize.width), floor(inner * 0.55))
      let lblW = max(0, inner - valW - (valW == 0 ? 0 : pad))
      let lblH = footer ? max(0, hgt - 8) : min(hgt, ceil(title.intrinsicContentSize.height))
      let valH = min(hgt, ceil(value.intrinsicContentSize.height))
      title.place(
        x: rtl ? bounds.maxX - pad - lblW : pad, y: floor((hgt - lblH) / 2), width: lblW,
        height: lblH)
      value.place(
        x: rtl ? pad : bounds.maxX - pad - valW, y: floor((hgt - valH) / 2), width: valW,
        height: valH)
    }
  }
#endif
struct SessionOverviewRow: Equatable, Identifiable {
  enum ID: Hashable {
    case cost, tokens, files, lines, agents, failure
    case model(String)
    case agent(String)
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
    case .model: title
    case .agent where !value.isEmpty: sloc(value.hasPrefix("~") ? "Estimated cost" : "Cost")
    default: nil
    }
  }
  var spokenValue: String {
    switch id {
    case .agent where !value.isEmpty:
      value.hasPrefix("~") ? sloc("Estimated cost \(value)") : sloc("Cost \(value)")
    case .lines: [value, removed].compactMap(\.self).joined(separator: ", ")
    default: value
    }
  }
  func attributedLines(added: NativeColor, removed: NativeColor, font: NativeFont?) -> AttrStr {
    let text = MutAttrStr(attributedString: .styled(value, font: font, color: added))
    if let rem = self.removed { text.add("  " + rem, font: font, color: removed) }
    return text
  }
  static func rows(
    usage: SessionOverviewReading, changes: ChangesList?, children: [EventSection],
    tags: [String: String], failure: String?
  ) -> [Self] {
    var rows =
      [Self(id: .cost, title: sloc("Session cost"), value: usage.cost ?? sloc("Unavailable"))]
      + usage.models.map { Self(id: .model($0.model), title: $0.model, value: $0.cost) }
    if let tok = usage.tokens {
      rows.append(
        Self(id: .tokens, title: sloc("Tokens"), value: SessionOverviewReading.tokens(tok)))
    }
    if let changes, !changes.files.isEmpty {
      rows.append(
        Self(id: .files, title: sloc("Files changed"), value: changes.files.count.formatted()))
      if changes.files.contains(where: { $0.linesAdded != nil || $0.linesRemoved != nil }) {
        rows.append(
          Self(
            id: .lines, title: sloc("Lines"), value: "+\(changes.totals.linesAdded.formatted())",
            removed: "\u{2212}\(changes.totals.linesRemoved.formatted())"))
      }
    }
    if !children.isEmpty {
      rows.append(Self(id: .agents, title: sloc("Sub-agents")))
      rows += children.map {
        Self(id: .agent($0.id), title: $0.title, value: $0.sessionId.flatMap { tags[$0] } ?? "")
      }
      if let failure {
        rows.append(Self(id: .failure, title: sloc("Costs unavailable: \(failure)")))
      }
    }
    return rows
  }
}
