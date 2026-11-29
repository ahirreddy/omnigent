import Foundation
import Observation
public import OmnigentCoreFFI

/// Device-local presentation choices for features the connected server advertises.
nonisolated public enum LocalUIFeature: String, CaseIterable, Identifiable, Sendable {
  /// Fuzzy command and session search.
  case quickPick = "quick_pick_palette"
  /// Use the previous stack member as the automatic PR diff base.
  case stackDiff = "pull-request-stacks"
  /// Grouping controls for the session list.
  case sidebarGrouping = "sidebar_grouping_ui"
  /// Named grids of live sessions.
  case grids = "grid_sessions_display_ui"
  /// Multiple shell panes in a terminal.
  case terminalSplit = "splittable_terminal_view_ui"
  /// Canvas navigation.
  case canvas
  /// Session cost and usage in the sidebar.
  case overview = "session_overview"
  /// Project status board.
  case projectBoard = "project_kanban"
  /// Create projects from repositories.
  case projectRepository = "project_repository_creation"
  /// Desktop floating new-agent panel.
  case floatingComposer = "floating_composer"
  /// Automatic review when a host connects.
  case importReview = "import_review"

  /// Stable identity for settings lists.
  public var id: Self { self }

  /// The setting's label.
  public var title: String {
    switch self {
    case .quickPick: "QuickPick command palette"
    case .stackDiff: "Show only the current stacked pull request’s changes"
    case .sidebarGrouping: "Sidebar grouping"
    case .grids: "Session grids"
    case .terminalSplit: "Split terminal view"
    case .canvas: "Canvas"
    case .overview: "Session cost sidebar"
    case .projectBoard: "Project home"
    case .projectRepository: "Projects from a repository"
    case .floatingComposer: "Floating composer"
    case .importReview: "Import review"
    }
  }

  func apply(_ enabled: Bool, to pages: inout ServerPages) {
    switch self {
    case .quickPick, .sidebarGrouping, .stackDiff: break
    case .grids: pages.sessionGrids = enabled
    case .terminalSplit: pages.splittableTerminalView = enabled
    case .canvas: pages.canvas = enabled
    case .overview: pages.sessionOverview = enabled
    case .projectBoard: pages.projectKanban = enabled
    case .projectRepository: pages.projectRepositoryCreation = enabled
    case .floatingComposer: pages.floatingComposer = enabled
    case .importReview: pages.importReview = enabled
    }
  }
}

@Observable
final class DeviceUIFeaturePreferences {
  static let shared = DeviceUIFeaturePreferences(.standard)
  private let defaults: UserDefaults
  private(set) var values: [String: [String: Bool]] = [:]

  init(_ defaults: UserDefaults) { self.defaults = defaults }

  private func key(_ server: String) -> String { "omnigent:ui-feature-overrides:v1:" + server }

  func load(_ server: String) {
    guard values[server] == nil else { return }
    values[server] = defaults.dictionary(forKey: key(server)) as? [String: Bool] ?? [:]
  }

  func save(_ choices: [String: Bool], for server: String) {
    values[server] = choices
    if choices.isEmpty {
      defaults.removeObject(forKey: key(server))
    } else {
      defaults.set(choices, forKey: key(server))
    }
  }
}

/// How a device uses an advertised UI feature.
nonisolated public enum DeviceFeatureChoice: String, CaseIterable, Hashable, Sendable {
  /// Follow the server default.
  case automatic
  /// Turn this feature on.
  case enabled
  /// Turn this feature off.
  case disabled

  func resolved(_ server: Bool) -> Bool {
    self == .automatic ? server : self == .enabled
  }
}

extension PagesStore {
  /// Reads which pages the server offers. A failure keeps the pages last read; with none, they
  /// stay unoffered.
  /// - Returns: The failure, if any; `nil` also when a newer read replaced this one.
  @discardableResult
  public func loadOffered() async -> CoreError? {
    if case .failed(let error) = await readOffered() { return error }
    return nil
  }

  /// Server pages after applying the current device's presentation choices.
  public var offered: ServerPages? {
    guard var pages = advertisedPages else { return nil }
    if quickPickEnabled {
      for flag in pages.uiFeatureDefaults {
        guard let feature = LocalUIFeature(rawValue: flag.name) else { continue }
        feature.apply(override(for: feature).resolved(flag.enabled), to: &pages)
      }
    }
    return pages
  }

  var featureServer: String? { offeredOwner?.components(separatedBy: "\n").first }

  /// The advertised feature and default, if this server supports it.
  public func featureDefault(_ feature: LocalUIFeature) -> UiFeatureDefault? {
    advertisedPages?.uiFeatureDefaults.first { $0.name == feature.rawValue }
  }

  /// The saved device choice for a presentation feature.
  public func override(for feature: LocalUIFeature) -> DeviceFeatureChoice {
    guard let featureServer, let value = deviceFeatures.values[featureServer]?[feature.rawValue]
    else { return .automatic }
    return value ? .enabled : .disabled
  }

  /// Whether the server and this device enable QuickPick.
  public var quickPickEnabled: Bool {
    guard let flag = featureDefault(.quickPick) else { return false }
    return self.override(for: .quickPick).resolved(flag.enabled)
  }

  /// Whether the sidebar exposes grouping controls.
  public var sidebarGroupingEnabled: Bool {
    guard let flag = featureDefault(.sidebarGrouping) else { return true }
    return quickPickEnabled
      ? self.override(for: .sidebarGrouping).resolved(flag.enabled) : flag.enabled
  }

  /// Saves a device choice for an advertised feature.
  public func setOverride(_ choice: DeviceFeatureChoice, for feature: LocalUIFeature) {
    guard let featureServer, featureDefault(feature) != nil,
      feature == .quickPick || quickPickEnabled
    else { return }
    var choices = deviceFeatures.values[featureServer] ?? [:]
    if choice == .automatic {
      choices.removeValue(forKey: feature.rawValue)
    } else {
      choices[feature.rawValue] = choice == .enabled
    }
    deviceFeatures.save(choices, for: featureServer)
  }

  /// Restores this server's default presentation choices on this device.
  public func clearUIFeatureOverrides() {
    guard let featureServer else { return }
    deviceFeatures.save([:], for: featureServer)
  }
}
