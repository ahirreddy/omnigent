import OmnigentUIComponents
import SwiftUI

/// Retains the window's content builder while only pane placement or selection changes.
final class WorkspaceTabPages<Content: View> {
  private let content: (AppTab) -> Content

  init(@ViewBuilder content: @escaping (AppTab) -> Content) {
    self.content = content
  }

  func page(_ tab: AppTab) -> some View {
    Page(tab: tab, pages: self).equatable()
  }

  private struct Page: View, Equatable {
    let tab: AppTab
    let pages: WorkspaceTabPages

    nonisolated static func == (left: Self, right: Self) -> Bool {
      left.tab == right.tab && left.pages === right.pages
    }

    var body: some View { pages.content(tab).countsRenders("tab") }
  }
}

/// Keep tab content mounted as panes are shown and hidden.
struct WorkspacePane<Content: View>: View {
  let tab: AppTab
  let store: TabStore?
  let session: ServerSession
  let browser: (any BrowserTabHosting)?
  @ViewBuilder let content: Content
  @Environment(\.horizontalSizeClass) private var sizeClass

  var body: some View {
    VStack(spacing: 0) {
      if let store, sizeClass != .compact, let number = store.splitLayout?.paneNumbers[tab.id] {
        WorkspacePaneHeader(
          tab: tab, number: number, store: store, session: session, browser: browser)
      }
      content
    }
  }
}

/// Controls for the tab in this pane.
private struct WorkspacePaneHeader: View {
  let tab: AppTab
  let number: Int
  let store: TabStore
  let session: ServerSession
  let browser: (any BrowserTabHosting)?

  #if os(iOS)
    @ScaledMetric(relativeTo: .caption) private var height: CGFloat = 27
  #endif

  var body: some View {
    let numbers: SideChatNumbers? =
      if case .sideChatSession = tab.content { SideChatNumbers(store.tabs) } else { nil }
    let item = TabAdapter.item(tab, session: session, browser: browser, sideChats: numbers)
    let state = PaneHeaderState(
      id: tab.id, number: number, title: item.displayTitle, symbol: item.kind.systemImage,
      focused: store.selectedID == tab.id, canClose: store.canClose(tab.id))
    PaneHeaderControls(state: state, store: store) { candidate, sideChats in
      TabAdapter.item(candidate, session: session, browser: browser, sideChats: sideChats)
    }
    #if os(iOS)
      .frame(height: height)
    #else
      .frame(height: 27)
    #endif
  }
}
