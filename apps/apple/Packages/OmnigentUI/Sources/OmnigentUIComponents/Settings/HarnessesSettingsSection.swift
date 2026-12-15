public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// A host the Harnesses section can show.
public struct HarnessesSettingsHost: Identifiable, Equatable, Sendable {
  /// Host id.
  public let id: String
  /// Name.
  public let name: String
  /// Online.
  public let isOnline: Bool

  /// Creates a host.
  public init(id: String, name: String, isOnline: Bool) {
    self.id = id
    self.name = name
    self.isOnline = isOnline
  }
}

/// One harness on the selected host.
public struct HarnessesSettingsRow: Identifiable, Equatable, Sendable {
  /// The harness id.
  public let id: String
  /// Name.
  public let name: String
  /// One line.
  public let description: String
  /// Status line, e.g. Configured or Needs sign-in; `nil` when the host does not report it.
  public let status: String?
  /// Ready.
  public let isReady: Bool
  /// Not ready: offer Set Up.
  public let needsSetup: Bool

  /// Creates a row.
  public init(
    id: String, name: String, description: String, status: String?, isReady: Bool,
    needsSetup: Bool
  ) {
    self.id = id
    self.name = name
    self.description = description
    self.status = status
    self.isReady = isReady
    self.needsSetup = needsSetup
  }
}

/// The Harnesses section of the server settings.
public struct HarnessesSettingsState: Equatable, Sendable {
  /// Hosts, online first.
  public var hosts: [HarnessesSettingsHost]
  /// The host whose harnesses show.
  public var selectedHostID: String?
  /// Its harnesses.
  public var rows: [HarnessesSettingsRow]
  /// Still loading.
  public var isLoading: Bool
  /// Why loading failed.
  public var errorMessage: String?

  /// Creates the state.
  public init(
    hosts: [HarnessesSettingsHost] = [], selectedHostID: String? = nil,
    rows: [HarnessesSettingsRow] = [], isLoading: Bool = false, errorMessage: String? = nil
  ) {
    self.hosts = hosts
    self.selectedHostID = selectedHostID
    self.rows = rows
    self.isLoading = isLoading
    self.errorMessage = errorMessage
  }
}

/// What the Harnesses section can do.
public struct HarnessesSettingsActions {
  /// Shows another host.
  public var selectHost: @MainActor (String) -> Void
  /// Opens the setup sheet for a harness on the selected host.
  public var setUp: @MainActor (HarnessesSettingsRow) -> Void
  /// Reads the hosts' readiness again.
  public var refresh: @MainActor () -> Void
  /// Opens a harness's details; `nil` hides the Details buttons.
  public var open: (@MainActor (HarnessesSettingsRow) -> Void)?

  /// Creates the actions.
  public init(
    selectHost: @escaping @MainActor (String) -> Void,
    setUp: @escaping @MainActor (HarnessesSettingsRow) -> Void,
    refresh: @escaping @MainActor () -> Void,
    open: (@MainActor (HarnessesSettingsRow) -> Void)? = nil
  ) {
    self.selectHost = selectHost
    self.setUp = setUp
    self.refresh = refresh
    self.open = open
  }
}

/// Settings > Harnesses (the web's harness inventory): pick a host, see each coding harness's
/// readiness on it, and set up one that is not ready. Search filters by name and description;
/// Configured shows only ready harnesses.
public struct HarnessesSettingsSection: SettingsContent {
  private let state: HarnessesSettingsState
  private let actions: HarnessesSettingsActions

  /// Creates the section.
  /// - Parameters:
  ///   - state: Hosts and harnesses.
  ///   - actions: Host choice, Set Up and refresh.
  public init(state: HarnessesSettingsState, actions: HarnessesSettingsActions) {
    self.state = state
    self.actions = actions
  }

  /// Creates the searchable list of harnesses.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    ContentFormHost(self) { input in
      let query = NativeValue.local("")
      let configured = NativeValue.local(false)
      let form = SettingsColumn(in: context)
      let hosts = ObservedContent(
        reading: { input.value.state.hosts },
        render: { hosts in
          let picker = SettingsColumn(in: context)
          let selection = NativeValue(
            get: { input.value.state.selectedHostID ?? "" },
            set: { input.value.actions.selectHost($0) })
          picker.stack.append(
            picker.choice(
              "Host", identifier: "harness-settings-host", selection: selection,
              choices: hosts.isEmpty ? [""] : hosts.map(\.id)
            ) { id in
              guard let host = hosts.first(where: { $0.id == id }) else { return "No hosts" }
              return host.isOnline ? host.name : "\(host.name) (offline)"
            })
          picker.apply(context)
          return picker
        })
      let filter = form.choice(
        "Show", identifier: "harness-settings-filter", selection: configured,
        segmented: true, choices: [false, true]
      ) { $0 ? "Configured" : "All" }
      let search = context.settingsField(
        "Search", placeholder: "Search harnesses", text: query,
        identifier: "harness-settings-search")
      form.stack.append(settingsGroup(in: context, rows: [hosts, filter, search]))
      form.stack.append(
        ObservedContent {
          let source = input.value.state
          guard source.hosts.isEmpty, !source.isLoading else { return nil }
          return context.formDetail("Connect a host to see and set up its harnesses.")
        })
      let refresh = ContentAction("Refresh", symbol: "arrow.clockwise", iconOnly: true, in: context)
      {
        input.value.actions.refresh()
      }
      refresh.explain("Check the host's harnesses again")
      form.stack.append(
        context.settingsActions([refresh], leading: context.formHeading("Harnesses")))
      form.stack.append(
        ObservedContent {
          input.value.rows(query.value, configuredOnly: configured.value, in: context)
        })
      form.apply(context)
      return NativeScrollPane(content: NativeStack(insets: ContentInsets(16), views: [form]))
    }
  }

  /// Refreshes available harnesses without replacing the search field.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? ContentFormHost<Self>)?.input.value = self
  }

  private func rows(_ query: String, configuredOnly: Bool, in context: NativeViewContext)
    -> NativeView
  {
    var rows: [NativeView] = []
    if state.isLoading && state.rows.isEmpty { rows.append(LoadingCaptionView(title: "Loading…")) }
    if let error = state.errorMessage { rows.append(context.settingsError(error)) }
    let visible = visibleRows(query: query, configuredOnly: configuredOnly)
    for row in visible { rows.append(harness(row, in: context)) }
    if visible.isEmpty && !state.rows.isEmpty {
      rows.append(context.formDetail(Self.emptyMessage(query: query)))
    }
    return settingsGroup(in: context, rows: rows)
  }

  private func harness(_ row: HarnessesSettingsRow, in context: NativeViewContext) -> NativeView {
    let line = NativeStack(.horizontal, spacing: Theme.Spacing.medium)
    line.append(HarnessGlyph(harness: row.id, size: 22).makeView(in: context))
    let title = NativeStack(
      spacing: 2,
      views: [
        context.settingsCaption(row.name),
        contentLabel(
          row.description, font: context.font(.caption1), color: .secondaryText, lines: 2),
      ])
    if let status = row.status {
      title.append(
        contentCaption(
          status, symbol: row.isReady ? "checkmark.circle" : "exclamationmark.triangle",
          in: context, color: row.isReady ? .systemGreen : .systemOrange))
    }
    line.append(title, share: 1)
    if row.needsSetup {
      let setup = ContentAction("Set Up…", in: context) { actions.setUp(row) }
      setup.identify("harness-settings-setup-\(row.id)")
      line.append(setup)
    }
    if let open = actions.open, row.status != nil {
      let details = ContentAction("Details", symbol: "chevron.forward", iconOnly: true, in: context)
      { open(row) }
      details.identify("harness-settings-open-\(row.id)")
      details.explain("Show \(row.name)’s account and startup settings")
      line.append(details)
    }
    line.identify("harness-settings-row-\(row.id)")
    return line
  }

  /// Why no row shows: spaces alone aren't a search, so they read as the Configured filter.
  static func emptyMessage(query: String) -> String {
    let typed = query.trimmingCharacters(in: .whitespaces)
    return typed.isEmpty
      ? "No configured harnesses." : "No harnesses match \u{201C}\(typed)\u{201D}."
  }

  private func visibleRows(query: String, configuredOnly: Bool) -> [HarnessesSettingsRow] {
    let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
    return state.rows.filter { row in
      (!configuredOnly || row.isReady)
        && (needle.isEmpty || row.name.lowercased().contains(needle)
          || row.description.lowercased().contains(needle))
    }
  }
}
