import OmnigentAuthUI
import SwiftUI

extension View {
  /// Pins the signed-in account under the sidebar's list, across its width. With no account the
  /// footer takes no space.
  func sidebarAccountFooter(_ account: SignedInAccount?, signOut: (@MainActor () -> Void)?)
    -> some View
  {
    safeAreaBar(edge: .bottom, spacing: 0) {
      if let account {
        VStack(spacing: 0) {
          Divider()
          AccountChip(account: account, style: .sidebarFooter, signOut: signOut)
            .padding(.horizontal, Theme.Spacing.small)
            .padding(.vertical, Theme.Spacing.extraSmall)
        }
      }
    }
  }
}

/// The sidebar header: the Omnigent wordmark (which starts a new session, as the web's brand
/// link), the server switcher, and the web's Search and Settings buttons.
struct SidebarHeader: View {
  let state: SidebarViewState
  let actions: SidebarActions
  var phoneStyle = false
  @Environment(\.openCommandPalette) private var openPalette
  @Environment(\.appBranding) private var branding
  #if os(macOS)
    @Environment(\.openSettingsPage) private var openSettingsPage
    @Environment(\.usesAppKitSidebarRows) private var nativeRows
  #endif

  var body: some View {
    header
      .padding(.leading, phoneStyle ? 28 : Theme.Spacing.large)
      .padding(.trailing, phoneStyle ? Theme.Spacing.small : Theme.Spacing.large)
      .padding(.vertical, Theme.Spacing.small)
      #if os(macOS)
        .background { SidebarBarBackdrop().ignoresSafeArea(edges: .top) }
      #endif
  }

  @ViewBuilder private var header: some View {
    #if os(macOS)
      if nativeRows {
        MacSidebarHeader(
          state: state, actions: actions, brand: branding?.name ?? AppBranding.defaultAppName,
          openSearch: openPalette.map { action in { action() } },
          openSettings: openSettingsPage.map { action in { action() } })
      } else {
        standardHeader
      }
    #else
      standardHeader
    #endif
  }

  private var standardHeader: some View {
    SidebarHeaderLayout(spacing: Theme.Spacing.small) {
      wordmark
      if !state.servers.isEmpty || actions.addServer != nil {
        #if os(iOS)
          MobileSidebarServerMenu(state: state, actions: actions)
        #else
          ServerSwitcherMenu(state: state, actions: actions)
        #endif
      }
      HStack(spacing: Theme.Spacing.tiny) {
        if let openPalette {
          Button("Search", systemImage: "magnifyingglass") { openPalette() }
            .help("Search (\u{2318}K)")
            .accessibilityIdentifier("sidebar-search")
        }
        #if os(macOS)
          if let openSettingsPage {
            Button("Settings", systemImage: "gearshape") { openSettingsPage() }
              .help("Settings (\u{2318},)")
              .accessibilityIdentifier("sidebar-settings")
          }
        #endif
      }
      .labelStyle(.iconOnly)
      .buttonStyle(.borderless)
      .foregroundStyle(.secondary)
    }
  }

  @ViewBuilder private var wordmark: some View {
    // The server's name for the app replaces the wordmark, as on the web.
    let name = branding?.name ?? AppBranding.defaultAppName
    let text = Text(name).font(.headline.weight(.semibold)).lineLimit(1)
    if let newSession = actions.sessions.newSession {
      Button(action: newSession) { text }
        .buttonStyle(.plain)
        .help("New session")
        .accessibilityLabel("\(name), new session")
        .accessibilityIdentifier("sidebar-brand")
    } else {
      text.accessibilityAddTraits(.isHeader)
    }
  }
}

#if !os(iOS)
  /// The server switcher, as the web's server picker: the organization's servers, Recents,
  /// Connect to new server and Sign out, then the native server and app settings.
  private struct ServerSwitcherMenu: View {
    let state: SidebarViewState
    let actions: SidebarActions
    private var serverName: String { state.currentServer?.name ?? "none" }

    var body: some View {
      Menu {
        SidebarServerMenuItems(state: state, actions: actions)
      } label: {
        HStack(spacing: Theme.Spacing.extraSmall) {
          Circle()
            .fill(state.currentServer?.isConnected == false ? ThemeColor.secondary : Theme.success)
            .frame(width: 6, height: 6)
          Text(state.currentServer?.name ?? "Server")
            .font(.caption)
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: Theme.Control.serverNameWidth)
        }
        .accessibilityElement(children: .combine)
      }
      .menuStyle(.button)
      .buttonStyle(.borderless)
      .tint(.secondary)
      .help("Server: \(serverName). Switch server or open its settings")
      .accessibilityLabel("Server: \(serverName)")
      .accessibilityValue(state.currentServer?.isConnected == false ? "Disconnected" : "Connected")
      .accessibilityHint("Switches the server, connects another, or opens server settings")
      .accessibilityIdentifier("server-switcher")
    }

  }

#endif

struct QuickFilterRow: View {
  let filter: SessionFilter
  let isActive: Bool
  let count: Int?
  var live: SidebarLive?
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      QuickFilterLabel(filter: filter, isActive: isActive, fallback: count, live: live)
    }
    .buttonStyle(.plain)
    .sidebarSelection(isActive)
    .accessibilityAddTraits(isActive ? [.isSelected] : [])
    .help(filter.sidebarHelp(active: isActive))
    .accessibilityHint(filter.sidebarHint(active: isActive))
    .accessibilityIdentifier("quick-filter-\(filter.rawValue)")
  }
}

private struct QuickFilterLabel: View {
  let filter: SessionFilter
  let isActive: Bool
  let fallback: Int?
  let live: SidebarLive?

  var body: some View {
    let count = if let live { live.filterCount(filter) } else { fallback }
    HStack {
      Label(filter.title, systemImage: filter.systemImage)
        .neutralSidebarIcon()
        .fontWeight(isActive ? .semibold : .regular)
      Spacer()
      if let count, count > 0 {
        Text("\(count)")
          .font(.caption.monospacedDigit().weight(.semibold))
          .foregroundStyle(filter == .needsResponse ? Theme.attention : Theme.secondary)
          .padding(.horizontal, Theme.Spacing.small)
          .padding(.vertical, Theme.Spacing.tiny)
          .background(ThemeColor.hover, in: Capsule())
      }
    }
    // Height comes from the list's `defaultMinListRowHeight`, as the navigation rows.
    .contentShape(Rectangle())
    .countsRenders("sidebar-count-\(filter.rawValue)")
  }
}

/// The web's filter menu: Grouping, Display (which sessions), Ordering, then Show (the row's
/// fields). Shared sessions is offered only on a server with sharing.
struct DisplayMenu: View {
  let options: SessionDisplayOptions
  var showsShared = true
  var savedViews: SidebarSavedViewMenu?
  let set: @MainActor (SessionDisplayOptions) -> Void

  var displayItems: DisplayMenuItems {
    DisplayMenuItems(options: options, showsShared: showsShared, set: set)
  }

  @ViewBuilder var items: some View {
    displayItems
    savedViews
  }

  var body: some View {
    Menu {
      items
    } label: {
      Label("Group, sort, and filter sessions", systemImage: "line.3.horizontal.decrease")
        .labelStyle(.iconOnly)
    }
    .menuStyle(.button)
    .buttonStyle(.borderless)
    .menuIndicator(.hidden)
    .tint(.secondary)
    .fixedSize()
    .help("Group, sort, and filter sessions")
    .accessibilityLabel("Group, sort, and filter sessions")
    .accessibilityHint("Chooses which sessions show, how they are grouped and sorted")
    .accessibilityIdentifier("sidebar-display-menu")
  }
}

/// The display menu's items, for the sidebar's menu and the menu bar's.
struct DisplayMenuItems: View {
  let options: SessionDisplayOptions
  let showsShared: Bool
  let set: @MainActor (SessionDisplayOptions) -> Void

  var scopes: [SessionShowScope] {
    SessionShowScope.allCases.filter { showsShared || $0 != .shared }
  }

  var body: some View {
    Picker("Grouping", selection: binding(\.groupBy)) {
      ForEach(SessionGrouping.allCases, id: \.self) { Text($0.title).tag($0) }
    }
    Picker("Display", selection: binding(\.show)) {
      ForEach(scopes, id: \.self) {
        Text($0.title).tag($0)
      }
    }
    Picker("Ordering", selection: binding(\.sortBy)) {
      ForEach(SessionSort.allCases, id: \.self) { Text($0.title).tag($0) }
    }
    Divider()
    Menu("Show") {
      ForEach(SessionRowDetail.allCases, id: \.self) { detail in
        Toggle(
          detail.title,
          isOn: detailBinding(detail))
      }
    }
  }

  func detailBinding(_ detail: SessionRowDetail) -> Binding<Bool> {
    Binding(
      get: { options.details.contains(detail) },
      set: { isOn in
        var copy = options
        if isOn { copy.details.insert(detail) } else { copy.details.remove(detail) }
        set(copy)
      })
  }

  func binding<Value>(_ keyPath: WritableKeyPath<SessionDisplayOptions, Value>) -> Binding<
    Value
  > {
    Binding(
      get: { options[keyPath: keyPath] },
      set: { value in
        var copy = options
        copy[keyPath: keyPath] = value
        set(copy)
      })
  }
}

struct UndoBar: View {
  let banner: UndoBanner
  let actions: SidebarActions

  var body: some View {
    HStack(spacing: Theme.Spacing.small) {
      VStack(alignment: .leading, spacing: 2) {
        Text(banner.message).font(.callout)
        if let note = banner.note {
          Text(note).font(.caption).foregroundStyle(Theme.warning)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("undo-note")
        }
      }
      Spacer(minLength: 4)
      if case .archived = banner.kind, let viewArchived = actions.viewArchived {
        Button("View archived", action: viewArchived).buttonStyle(.borderless)
          .accessibilityIdentifier("undo-view-archived")
      }
      if let undo = actions.undo {
        Button("Undo") { undo(banner) }
          .buttonStyle(.borderless)
          .fontWeight(.semibold)
          .keyboardShortcut("z", modifiers: .command)
          .accessibilityIdentifier("undo-action")
      }
      if let dismiss = actions.dismissUndo {
        Button("Dismiss", systemImage: "xmark", action: dismiss)
          .labelStyle(.iconOnly)
          .buttonStyle(.borderless)
          .foregroundStyle(.secondary)
          .help("Dismiss")
          .accessibilityIdentifier("undo-dismiss")
      }
    }
    .padding(.horizontal, Theme.Spacing.medium)
    .padding(.vertical, Theme.Spacing.small)
    .glassSurface(in: RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous))
    .padding(Theme.Spacing.small)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("undo-banner")
  }
}
