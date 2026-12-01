import OmnigentUIComponents
import SwiftUI

#if os(iOS)
  import UIKit
#endif

// What a connected window does with its tabs besides showing them. Each reads the tabs in its
// own body, so a tab's title or status that changes renders that modifier and not the window.

/// Publishes the tab menu commands for the window.
struct TabCommandsPublishing: ViewModifier {
  let tabs: WindowTabs
  let relay: FocusedActionsRelay<TabCommandActions>

  func body(content: Content) -> some View {
    let commands = relay.publish(tabs.commands)
    content.focusedSceneValue(\.tabCommands, commands)
      .onChange(of: commands?.menuSignature, initial: true) {
        tabs.context.reportCommands?(commands)
      }
      .onDisappear { tabs.context.reportCommands?(nil) }
  }
}

extension WindowTabs {
  /// The tabs whose work can settle while another tab is shown.
  var busyIDs: Set<String> {
    guard let store else { return [] }
    return Set(
      store.tabs.lazy.filter {
        TabAdapter.item($0, session: session, browser: browser).status.isBusy
      }
      .map(\.id))
  }
}

/// A background tab whose work settles gets the unread dot until it is shown.
struct BusyTabsReport: ViewModifier {
  let tabs: WindowTabs

  func body(content: Content) -> some View {
    let busy = tabs.busyIDs
    return content.onChange(of: busy, initial: true) { _, busy in
      tabs.store?.noteBusy(busy)
    }
  }
}

/// Presents the window's tab overview.
struct WindowTabOverview: ViewModifier {
  let tabs: WindowTabs
  @Binding var isPresented: Bool
  /// Asks for a new title for a chat tab's session, as the strip's tab menu does.
  let renameSession: @MainActor (String) -> Void

  func body(content: Content) -> some View {
    let strip = isPresented ? tabs.strip : nil
    return content.tabOverview(
      isPresented: $isPresented, state: strip?.state ?? TabsState(),
      actions: strip.map { renaming($0.actions) } ?? TabActions()
    )
    #if os(iOS)
      .environment(\.tabPreviewCapture, tabs.groups.previews)
      .onReceive(
        NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)
      ) { _ in
        tabs.groups.previews.removePictures()
      }
      .onDisappear { if !isPresented { tabs.groups.previews.clear() } }
    #endif
  }

  /// Rename Session closes the overview first: the title prompt is the window's, under it.
  private func renaming(_ actions: TabActions) -> TabActions {
    var actions = actions
    actions.renameSession = { tabID in
      isPresented = false
      renameSession(tabID)
    }
    return actions
  }
}

/// Reports the session whose chat is on screen, and whether its window has focus, when either
/// changes: a tab switch then renders this and not the window.
struct ViewedSessionReport: ViewModifier {
  let tabs: SessionTabGroups
  let isWindowFocused: Bool
  let report: (String?, Bool) -> Void

  func body(content: Content) -> some View {
    content
      .onChange(of: tabs.viewedSessionID) { _, viewed in report(viewed, isWindowFocused) }
      .onChange(of: isWindowFocused) { _, focused in report(tabs.viewedSessionID, focused) }
  }
}

/// Shows the page the host selects (the sidebar's list, a deep link). The selection is read
/// here, so choosing a session renders this and not the window.
struct SelectedPageShown: ViewModifier {
  @Binding var selection: SidebarDestination?
  let tabs: SessionTabGroups

  func body(content: Content) -> some View {
    content.onChange(of: selection) { _, selected in tabs.show(selected) }
  }
}

/// Hands the host a page the model changed (a removed session, a tab opened in another session):
/// showing another session then renders this and not the window.
struct ShownPageReport: ViewModifier {
  let tabs: SessionTabGroups
  let changed: (SidebarDestination?) -> Void

  func body(content: Content) -> some View {
    content.onChange(of: tabs.page) { _, page in changed(page) }
  }
}

extension SessionTabGroups {
  /// The session whose chat is on screen, for notification suppression.
  var viewedSessionID: String? {
    if currentGrid != nil { return currentSessionID }
    guard let tabs = current else { return quickViewSessionID }
    let visible = tabs.visibleIDs.compactMap(tabs.tab)
    return visible.lazy.compactMap { tab -> String? in
      if case .chat(let id) = tab.content { return id }
      return nil
    }.first
  }
}
