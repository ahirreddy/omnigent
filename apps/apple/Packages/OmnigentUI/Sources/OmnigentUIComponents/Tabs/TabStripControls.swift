public import SwiftUI

/// New Tab, the tab overview menu and the tabs' issue: after the tabs in a strip of their own, or
/// beside the titlebar's trailing items when the strip sits in the titlebar.
public struct TabStripControls: View {
  private let state: TabsState
  private let actions: TabActions
  private var showsTabSwitcher = false

  @State private var showsOverview = false
  @AppStorage(PreferredTerminal.key) private var preferredTerminal: String?
  @Environment(\.locale) private var locale
  #if os(macOS)
    @State private var showsArrangement = false
  #endif

  /// Creates the controls.
  /// - Parameters:
  ///   - state: The window's tabs.
  ///   - actions: What the tabs do.
  public init(state: TabsState, actions: TabActions) {
    self.state = state
    self.actions = actions
  }

  /// The controls.
  public var body: some View {
    #if os(macOS)
      let source = arranger
      MacTabStripControls(
        overview: MacTabOverviewMenu(state: state, actions: actions) { showsOverview = true },
        entries: launcherEntries, arrange: source.map { _ in { showsArrangement = true } }
      )
      .background {
        if showsArrangement, let source {
          MacPaneEditorSheet(source: source, dismissed: { showsArrangement = false })
            .frame(width: 0, height: 0)
        }
      }
      .tabOverview(isPresented: $showsOverview, state: state, actions: actions)
    #else
      HStack(spacing: Theme.Spacing.extraSmall) {
        if showsTabSwitcher {
          TabSwitcherButton(state: state, actions: actions)
            .contextMenu { quickTabActions }
        } else {
          NewTabButton(actions: actions)
        }
        if let arranger {
          arranger
        } else if let toggle = actions.toggleSplit {
          let title = state.split == nil ? "Show Split View" : "Hide Split View"
          Button(action: toggle) {
            Image(systemName: "rectangle.split.2x1")
              .frame(width: 26, height: 26)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .foregroundStyle(.secondary)
          .hoverHighlight()
          .help(title)
          .accessibilityLabel(title)
          .accessibilityIdentifier("tab-toggle-split")
        }
        if !showsTabSwitcher {
          TabOverviewMenu(state: state, actions: actions) { showsOverview = true }
        }
        if let issue = state.issue {
          Image(systemName: "exclamationmark.triangle")
            .foregroundStyle(Theme.warning)
            .help(issue)
            .accessibilityLabel(issue)
            .accessibilityIdentifier("tab-issue")
        }
      }
      .tabOverview(isPresented: $showsOverview, state: state, actions: actions)
    #endif
  }

  private var launcherEntries: (() -> [TabMenuEntry])? {
    actions.newTabEntries(preferred: preferredTerminal, locale: locale) { preferredTerminal = $0 }
  }

  #if os(iOS)
    init(switcherFor tabs: TabStripContent) {
      self.init(state: tabs.state, actions: tabs.actions)
      showsTabSwitcher = true
    }

    @ViewBuilder private var quickTabActions: some View {
      Button("New Tab", systemImage: "plus", action: actions.newTab)
      if let entries = launcherEntries {
        Section { TabContextMenuItems(entries: entries()) }
      }
      if let reopen = actions.reopenTab, !state.recentlyClosed.isEmpty {
        Menu("Recently Closed", systemImage: "clock.arrow.circlepath") {
          ForEach(state.recentlyClosed.prefix(8)) { tab in
            Button(tab.displayTitle, systemImage: tab.kind.systemImage) { reopen(tab.id) }
              .accessibilityIdentifier("reopen-tab-\(tab.id)")
          }
        }
      }
    }
  #endif

  private var arranger: PaneArrangerButton? {
    if let apply = actions.arrangePanes, let layout = state.paneLayout, let id = state.selectedID {
      return PaneArrangerButton(
        layout: layout, focused: id,
        title: { id in state.tabs.first { $0.id == id }?.displayTitle ?? id },
        select: actions.select, apply: apply, split: actions.splitPane,
        available: state.tabs.filter { !layout.keys.contains($0.id) },
        insert: actions.movePane, hide: actions.hidePane,
        closeTab: closeFocusedTab)
    }
    return nil
  }

  private var closeFocusedTab: ((String) -> Void)? {
    guard state.tabs.first(where: { $0.id == state.selectedID })?.isClosable == true else {
      return nil
    }
    return { id in actions.close(id) }
  }
}
