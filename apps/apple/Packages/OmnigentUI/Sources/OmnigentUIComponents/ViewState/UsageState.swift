public import Foundation
public import OmnigentCoreFFI

/// The Usage page's date range.
nonisolated public enum UsageRange: String, Hashable, Sendable, CaseIterable, Identifiable {
  case week
  case month
  case quarter
  case all
  case custom
  /// The range itself.
  public var id: Self { self }
  /// Display title.
  public var title: String {
    switch self {
    case .week: "7 days"
    case .month: "30 days"
    case .quarter: "90 days"
    case .all: "All time"
    case .custom: "Custom"
    }
  }
  /// Preset length in days; `nil` for all time and custom.
  public var days: Int? {
    switch self {
    case .week: 7
    case .month: 30
    case .quarter: 90
    case .all, .custom: nil
    }
  }
}
nonisolated extension DailyCost {
  /// The day (`YYYY-MM-DD`).
  public var id: String { day }
  func day(in calendar: Calendar = .current) -> Date? {
    let parts = day.split(separator: "-", omittingEmptySubsequences: false)
    guard parts.map(\.utf8.count) == [4, 2, 2],
      parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } })
    else { return nil }
    var gregorian = Calendar(identifier: .gregorian)
    gregorian.timeZone = calendar.timeZone
    let components = DateComponents(
      calendar: gregorian, year: Int(parts[0]), month: Int(parts[1]), day: Int(parts[2]))
    return components.isValidDate ? components.date : nil
  }
}
nonisolated extension CostShare {
  /// The harness or model name.
  public var id: String { name }
}
/// One session row in the Usage table, backed by ``SessionUsage``.
nonisolated public struct UsageSessionRow: Hashable, Sendable, Identifiable {
  /// The core session usage record.
  public var usage: SessionUsage
  /// Session id.
  public var id: String {
    get { usage.id }
    set { usage.id = newValue }
  }
  /// Display title.
  public var title: String {
    get { usage.title ?? "Untitled" }
    set { usage.title = newValue }
  }
  /// Costliest model and overflow count.
  public var model: String {
    let base = usage.models.first?.model ?? "\u{2014}"
    return usage.models.count > 1 ? "\(base) +\(usage.models.count - 1)" : base
  }
  /// Harness name or em dash.
  public var harness: String { usage.harness ?? "\u{2014}" }
  /// Last activity timestamp.
  public var updatedAt: Date { usage.updatedAt.unixDate }
  var costUSD: Double { usage.costUsd }
  var costText: String { formatCostUsd(costUsd: usage.costUsd) }
  /// Creates a row from a core record.
  public init(_ usage: SessionUsage) { self.usage = usage }
}
/// The Usage page state.
nonisolated public struct UsageViewState: Hashable, Sendable {
  /// Formatted total spend.
  public var totalText: String
  /// Spend per day.
  public var daily: [DailyCost]
  /// Cost by harness.
  public var byHarness: [CostShare]
  /// Cost by model.
  public var byModel: [CostShare]
  /// Sessions in the window.
  public var sessions: [UsageSessionRow]
  /// Whether the first read is in flight.
  public var isLoading: Bool
  /// Why the report could not be read.
  public var loadError: String?
  /// Creates state from a narrowed core window.
  public init(window: UsageWindow) {
    self.init(
      totalText: formatCostUsd(costUsd: window.totalCostUsd), daily: window.dailyCosts,
      byHarness: window.byHarness, byModel: window.byModel,
      sessions: window.sessions.map(UsageSessionRow.init))
  }
  /// Creates state by narrowing `report` over inclusive `YYYY-MM-DD` bounds.
  public init(report: UsageReport, since: String?, until: String?) {
    self.init(window: usageWindow(report: report, since: since, until: until))
  }
  /// Creates Usage view state.
  public init(
    totalText: String = "$0.00", daily: [DailyCost] = [], byHarness: [CostShare] = [],
    byModel: [CostShare] = [], sessions: [UsageSessionRow] = [], isLoading: Bool = false,
    loadError: String? = nil
  ) {
    (self.totalText, self.daily, self.byHarness) = (totalText, daily, byHarness)
    (self.byModel, self.sessions, self.isLoading) = (byModel, sessions, isLoading)
    self.loadError = loadError
  }
}
/// Actions for the Usage page.
public struct UsageActions {
  /// Change the date range window.
  public var setRange: (@MainActor (UsageRange, Date, Date) -> Void)?
  /// Open a session by id.
  public var openSession: (@MainActor (String) -> Void)?
  /// Retry loading the report.
  public var retry: (@MainActor () -> Void)?
  /// Format a USD cost value.
  public var formatCost: @MainActor (Double) -> String
  /// Creates Usage actions.
  public init(
    formatCost: @escaping @MainActor (Double) -> String = { formatCostUsd(costUsd: $0) }
  ) { self.formatCost = formatCost }
}

// MARK: - McpServersPanelState
/// The `/mcp` panel state over a started session's composer.
nonisolated public struct McpServersPanelState: Hashable, Sendable {
  /// Leading symbol for a server row.
  public enum Symbol: Hashable, Sendable {
    case failed
    case connecting
    case needsSignIn
    case unavailable
    case connected
    case idle
  }
  /// Visual tone for a status line.
  public enum Tone: Hashable, Sendable {
    case secondary
    case warning
    case failure
  }
  /// Button action offered on a server row.
  public enum Action: Hashable, Sendable {
    case signIn(URL)
    case signInFromSettings
    case reconnect(name: String, isReconnecting: Bool, isEnabled: Bool)
  }
  /// One MCP server row.
  public struct Row: Hashable, Sendable, Identifiable {
    /// Unique row identifier.
    public var id: String
    /// Server name.
    public var name: String
    /// Secondary detail line.
    public var detail: String?
    /// Leading status symbol.
    public var symbol: Symbol
    /// Account status text.
    public var account: String?
    /// Account status tone.
    public var accountTone: Tone = .secondary
    /// Live session connection text.
    public var live: String?
    /// Live session connection tone.
    public var liveTone: Tone = .secondary
    /// Row button action.
    public var action: Action?
    /// Sign-in or reconnect failure message.
    public var error: String?
    /// Creates a server row.
    public init(id: String, name: String, detail: String? = nil, symbol: Symbol = .idle) {
      (self.id, self.name, self.detail, self.symbol) = (id, name, detail, symbol)
    }
  }
  /// Session binding identifier; absent while offline.
  public var scopeID: UUID?
  /// Listed MCP servers.
  public var rows: [Row]
  /// Panel status note.
  public var status: String?
  /// Unattributed reconnect failure message.
  public var failure: String?
  /// Whether the panel is loading.
  public var isLoading: Bool
  /// Creates MCP panel state.
  public init(
    rows: [Row] = [], status: String? = nil, failure: String? = nil, isLoading: Bool = false,
    scopeID: UUID? = nil
  ) {
    (self.scopeID, self.rows, self.status, self.failure) = (scopeID, rows, status, failure)
    self.isLoading = isLoading
  }
  /// Whether `draft` requests the `/mcp` panel.
  public static func isRequested(by draft: String) -> Bool {
    draft.trimmingCharacters(in: .whitespacesAndNewlines) == "/mcp"
  }
}
/// Actions for the `/mcp` panel.
public struct McpServersPanelActions {
  /// Watch panel updates while shown.
  public var watch: (@MainActor () async -> Void)?
  /// Perform a row button action.
  public var perform: (@MainActor (McpServersPanelState.Action) -> Void)?
  /// Open harness MCP settings.
  public var openSettings: (@MainActor () -> Void)?
  /// Creates MCP panel actions.
  public init(
    watch: (@MainActor () async -> Void)? = nil,
    perform: (@MainActor (McpServersPanelState.Action) -> Void)? = nil,
    openSettings: (@MainActor () -> Void)? = nil
  ) { (self.watch, self.perform, self.openSettings) = (watch, perform, openSettings) }
}
