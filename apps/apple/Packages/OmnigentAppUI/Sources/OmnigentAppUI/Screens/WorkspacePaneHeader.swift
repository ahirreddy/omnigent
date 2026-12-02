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
        #if os(iOS)
          MobilePaneHeader(
            tab: tab, number: number, store: store, session: session, browser: browser)
        #else
          WorkspacePaneHeader(
            tab: tab, number: number, store: store, session: session, browser: browser)
        #endif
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

  var body: some View {
    let sideChats = SideChatNumbers(store.tabs)
    let item = TabAdapter.item(tab, session: session, browser: browser, sideChats: sideChats)
    let closesTab = store.canClose(tab.id)
    let closeLabel = closesTab ? "Close \(item.displayTitle)" : "Close pane \(number)"
    GeometryReader { geometry in
      HStack(spacing: 6) {
        PaneNumberBadge(number)
        tabPicker(item, sideChats: sideChats)
        Spacer(minLength: 0)
        if geometry.size.width < 280 {
          Menu("Pane Actions", systemImage: "ellipsis.circle") {
            paneActions(closesTab: closesTab)
          }
          .menuIndicator(.hidden)
          .help("Actions for pane \(number)")
          .accessibilityIdentifier("workspace-pane-actions-\(tab.id)")
        } else {
          paneActions(closesTab: closesTab)
        }
        Button(closeLabel, systemImage: "xmark") { store.requestClosePane(tab.id) }
          .help(closesTab ? closeLabel : "Close this pane and keep the session tab open")
          .accessibilityIdentifier("workspace-pane-close-\(tab.id)")
      }
      .buttonStyle(.borderless)
      .labelStyle(.iconOnly)
      .controlSize(.small)
      .padding(.horizontal, 8)
      .frame(height: geometry.size.height)
    }
    .frame(height: 27)
    .background(.bar)
    .overlay(alignment: .bottom) {
      Rectangle().fill(
        store.selectedID == tab.id ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator)
      )
      .frame(height: 1)
    }
  }

  private func tabPicker(_ item: TabItemState, sideChats: SideChatNumbers) -> some View {
    Menu {
      let numbers = store.splitLayout?.paneNumbers ?? [:]
      ForEach(store.tabs) { candidate in
        let other = TabAdapter.item(
          candidate, session: session, browser: browser, sideChats: sideChats)
        let label =
          numbers[candidate.id].map { "Pane \($0) · \(other.displayTitle)" }
          ?? other.displayTitle
        Button {
          store.showTab(candidate.id, inPane: tab.id)
        } label: {
          Label(label, systemImage: candidate.id == tab.id ? "checkmark" : other.kind.systemImage)
        }
      }
    } label: {
      Label(item.displayTitle, systemImage: item.kind.systemImage).lineLimit(1)
    }
    .fixedSize(horizontal: false, vertical: true)
    .labelStyle(.titleAndIcon)
    .accessibilityLabel("Pane \(number), \(item.displayTitle)")
    .accessibilityIdentifier("workspace-pane-tab-\(tab.id)")
    .help("Choose a tab for pane \(number)")
  }

  @ViewBuilder private func paneActions(closesTab: Bool) -> some View {
    Button("Split Right", systemImage: "rectangle.split.2x1") {
      store.splitPane(tab.id, axis: .columns)
    }
    Button("Split Down", systemImage: "rectangle.split.1x2") {
      store.splitPane(tab.id, axis: .rows)
    }
    if closesTab {
      Button("Hide Pane", systemImage: "minus.square") { store.hidePane(tab.id) }
        .help("Hide pane \(number) and keep its tab open")
        .accessibilityIdentifier("workspace-pane-hide-\(tab.id)")
    }
  }
}
