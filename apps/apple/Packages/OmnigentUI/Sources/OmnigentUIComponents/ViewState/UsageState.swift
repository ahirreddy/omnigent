public import Foundation
public import OmnigentCoreFFI

/// The Usage page's date range.
nonisolated public enum UsageRange: String, Hashable, Sendable, CaseIterable, Identifiable {
  /// The last 7 days.
  case week
  /// The last 30 days.
  case month
  /// The last 90 days.
  case quarter
  /// Everything.
  case all
  /// Chosen days.
  case custom

  /// The range itself.
  public var id: Self { self }

  /// The label.
  public var title: String {
    switch self {
    case .week: "7 days"
    case .month: "30 days"
    case .quarter: "90 days"
    case .all: "All time"
    case .custom: "Custom"
    }
  }

  /// The preset's length in days; `nil` for all time and custom.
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

  /// The day as the start of that calendar day in `calendar`'s time zone, or `nil` if not a valid
  /// `YYYY-MM-DD` Gregorian date.
  func day(in calendar: Calendar = .current) -> Date? {
    let parts = day.split(separator: "-", omittingEmptySubsequences: false)
    guard parts.map(\.utf8.count) == [4, 2, 2],
      parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } })
    else { return nil }
    var gregorian = Calendar(identifier: .gregorian)
    gregorian.timeZone = calendar.timeZone
    let components = DateComponents(
      calendar: gregorian, year: Int(parts[0]), month: Int(parts[1]), day: Int(parts[2]))
    guard components.isValidDate else { return nil }
    return components.date
  }
}

nonisolated extension CostShare {
  /// The harness or model name.
  public var id: String { name }
}

/// One session in the Usage table, backed directly by ``SessionUsage``.
nonisolated public struct UsageSessionRow: Hashable, Sendable, Identifiable {
  /// The core session usage record.
  public var usage: SessionUsage

  /// Session id.
  public var id: String {
    get { usage.id }
    set { usage.id = newValue }
  }

  /// Title.
  public var title: String {
    get { usage.title ?? "Untitled" }
    set { usage.title = newValue }
  }

  /// The costliest model, and how many others.
  public var model: String {
    var label = usage.models.first?.model ?? "\u{2014}"
    if usage.models.count > 1 { label += " +\(usage.models.count - 1)" }
    return label
  }

  /// Harness, or an em dash.
  public var harness: String {
    get { usage.harness ?? "\u{2014}" }
    set { usage.harness = newValue }
  }

  /// Last activity.
  public var updatedAt: Date {
    get { Date(timeIntervalSince1970: TimeInterval(usage.updatedAt)) }
    set { usage.updatedAt = Int64(newValue.timeIntervalSince1970) }
  }

  /// US dollars.
  public var costUSD: Double {
    get { usage.costUsd }
    set { usage.costUsd = newValue }
  }

  /// Formatted cost (`$1.23`).
  public var costText: String { formatCostUsd(costUsd: usage.costUsd) }

  /// Creates a row from a core record.
  public init(_ usage: SessionUsage) {
    self.usage = usage
  }

  /// Creates a row from individual values.
  public init(
    id: String, title: String, model: String, harness: String, updatedAt: Date, costUSD: Double,
    costText: String? = nil
  ) {
    let models = model.isEmpty ? [] : [OmnigentCoreFFI.ModelCost(model: model, costUsd: costUSD)]
    self.usage = SessionUsage(
      id: id, title: title, createdAt: 0, updatedAt: Int64(updatedAt.timeIntervalSince1970),
      costUsd: costUSD, models: models, harness: harness)
  }
}

/// The Usage page.
nonisolated public struct UsageViewState: Hashable, Sendable {
  /// The window's total, `$12.34`.
  public var totalText: String
  /// Spend per day.
  public var daily: [DailyCost]
  /// Cost by harness.
  public var byHarness: [CostShare]
  /// Cost by model.
  public var byModel: [CostShare]
  /// Sessions in the window.
  public var sessions: [UsageSessionRow]
  /// The first read is in flight.
  public var isLoading: Bool
  /// Why the report could not be read.
  public var loadError: String?

  /// Creates the state from a narrowed core window.
  public init(window: UsageWindow) {
    self.totalText = formatCostUsd(costUsd: window.totalCostUsd)
    self.daily = window.dailyCosts
    self.byHarness = window.byHarness
    self.byModel = window.byModel
    self.sessions = window.sessions.map(UsageSessionRow.init)
    self.isLoading = false
    self.loadError = nil
  }

  /// Creates the state by narrowing `report` over the inclusive `YYYY-MM-DD` bounds.
  public init(report: UsageReport, since: String?, until: String?) {
    self.init(window: usageWindow(report: report, since: since, until: until))
  }

  /// Creates the state.
  public init(
    totalText: String = "$0.00", daily: [DailyCost] = [], byHarness: [CostShare] = [],
    byModel: [CostShare] = [], sessions: [UsageSessionRow] = [], isLoading: Bool = false,
    loadError: String? = nil
  ) {
    self.totalText = totalText
    self.daily = daily
    self.byHarness = byHarness
    self.byModel = byModel
    self.sessions = sessions
    self.isLoading = isLoading
    self.loadError = loadError
  }
}

/// What the Usage page can do.
public struct UsageActions {
  /// Change the window: a preset, or the custom start and end days.
  public var setRange: (@MainActor (UsageRange, Date, Date) -> Void)?
  /// Open a session.
  public var openSession: (@MainActor (String) -> Void)?
  /// Read the report again.
  public var retry: (@MainActor () -> Void)?
  /// Format a cost, `$1.23`.
  public var formatCost: @MainActor (Double) -> String

  /// Creates actions.
  public init(formatCost: @escaping @MainActor (Double) -> String = { formatCostUsd(costUsd: $0) }) {
    self.formatCost = formatCost
  }
}

// MARK: - McpServersPanelState

/// The `/mcp` panel over a started session's composer (the web's `McpServerMenu`): the
/// session's MCP servers with their account and live state, and what each row offers.
nonisolated public struct McpServersPanelState: Hashable, Sendable {
  /// A row's leading symbol.
  public enum Symbol: Hashable, Sendable {
    /// Failed in the session.
    case failed
    /// Connecting in the session.
    case connecting
    /// Needs signing in.
    case needsSignIn
    /// The account no longer sees the service.
    case unavailable
    /// Connected.
    case connected
    /// Nothing reported.
    case idle
  }

  /// How a status line reads.
  public enum Tone: Hashable, Sendable {
    /// Plain.
    case secondary
    /// Needs attention.
    case warning
    /// Failed.
    case failure
  }

  /// A row's button.
  public enum Action: Hashable, Sendable {
    /// "Sign in" on a web page: the host's sign-in page or the server's MCP settings.
    case signIn(URL)
    /// "Sign in from Settings", where a token or workspace URL is typed.
    case signInFromSettings
    /// "Reconnect" the session's live server, by the harness's name.
    case reconnect(name: String, isReconnecting: Bool, isEnabled: Bool)
  }

  /// One server.
  public struct Row: Hashable, Sendable, Identifiable {
    /// Unique among the rows.
    public var id: String
    /// The server's name.
    public var name: String
    /// Its plugin and URL host, or what it does.
    public var detail: String?
    /// The leading symbol.
    public var symbol: Symbol
    /// Its account state, as "Connected" or "Account: Sign-in required".
    public var account: String?
    /// How ``account`` reads.
    public var accountTone: Tone = .secondary
    /// Its connection in the session, as "In this session: Failed: …".
    public var live: String?
    /// How ``live`` reads.
    public var liveTone: Tone = .secondary
    /// Its button.
    public var action: Action?
    /// A sign-in or reconnect that failed for it.
    public var error: String?

    /// Creates a row.
    /// - Parameters:
    ///   - id: Unique id.
    ///   - name: Name.
    ///   - detail: Plugin and URL host, or description.
    ///   - symbol: Leading symbol.
    public init(id: String, name: String, detail: String? = nil, symbol: Symbol = .idle) {
      self.id = id
      self.name = name
      self.detail = detail
      self.symbol = symbol
    }
  }

  /// The session binding to read; absent while offline.
  public var scopeID: UUID?
  /// The servers.
  public var rows: [Row]
  /// Why rows may be missing, or where live status comes from.
  public var status: String?
  /// A reconnect that failed for a server no row names.
  public var failure: String?
  /// The panel has not been read yet.
  public var isLoading: Bool

  /// Creates the panel.
  /// - Parameters:
  ///   - rows: Servers.
  ///   - status: Status line.
  ///   - failure: Unmatched reconnect failure.
  ///   - isLoading: Not read yet.
  ///   - scopeID: The session binding to read.
  public init(
    rows: [Row] = [], status: String? = nil, failure: String? = nil, isLoading: Bool = false,
    scopeID: UUID? = nil
  ) {
    self.scopeID = scopeID
    self.rows = rows
    self.status = status
    self.failure = failure
    self.isLoading = isLoading
  }

  /// Whether the panel stands for `draft`: exactly `/mcp`, as on the web.
  public static func isRequested(by draft: String) -> Bool {
    draft.trimmingCharacters(in: .whitespacesAndNewlines) == "/mcp"
  }
}

/// What the `/mcp` panel does. `nil` hides a control.
public struct McpServersPanelActions {
  /// Reads the panel while it shows, until the task is cancelled.
  public var watch: (@MainActor () async -> Void)?
  /// A row's button.
  public var perform: (@MainActor (McpServersPanelState.Action) -> Void)?
  /// "Go to Settings": the harness settings, for configuring MCP servers.
  public var openSettings: (@MainActor () -> Void)?

  /// Creates actions.
  /// - Parameters:
  ///   - watch: Reads the panel while it shows.
  ///   - perform: A row's button.
  ///   - openSettings: Go to Settings.
  public init(
    watch: (@MainActor () async -> Void)? = nil,
    perform: (@MainActor (McpServersPanelState.Action) -> Void)? = nil,
    openSettings: (@MainActor () -> Void)? = nil
  ) {
    self.watch = watch
    self.perform = perform
    self.openSettings = openSettings
  }
}
