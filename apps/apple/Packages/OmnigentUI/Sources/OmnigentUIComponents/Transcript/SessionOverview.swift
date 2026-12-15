import Foundation
import Observation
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

  /// Creates a source.
  /// - Parameter read: Reads the tags.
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
      table.mount(SessionOverviewTable(rows: rows), in: context)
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

#if os(macOS)
  typealias SessionOverviewTable = MacSessionOverviewTable
#else
  typealias SessionOverviewTable = MobileSessionOverviewTable
#endif
