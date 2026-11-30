import OmnigentUIComponents
import SwiftUI

/// Keep tab content mounted as panes are shown and hidden.
struct WorkspacePane<Content: View>: View {
  let tab: AppTab
  let store: TabStore?
  let session: ServerSession
  let browser: (any BrowserTabHosting)?
  @ViewBuilder let content: () -> Content
  @Environment(\.horizontalSizeClass) private var sizeClass

  var body: some View {
    VStack(spacing: 0) {
      if let store, sizeClass != .compact, store.visibleIDs.count > 1,
        store.visibleIDs.contains(tab.id)
      {
        WorkspacePaneHeader(tab: tab, store: store, session: session, browser: browser)
      }
      content()
    }
  }
}

/// Controls for the tab in this pane.
private struct WorkspacePaneHeader: View {
  let tab: AppTab
  let store: TabStore
  let session: ServerSession
  let browser: (any BrowserTabHosting)?

  var body: some View {
    let item = TabAdapter.item(tab, session: session, browser: browser)
    HStack(spacing: 6) {
      Menu {
        ForEach(store.tabs) { candidate in
          let other = TabAdapter.item(candidate, session: session, browser: browser)
          Button {
            store.showTab(candidate.id, inPane: tab.id)
          } label: {
            Label(
              other.displayTitle,
              systemImage: candidate.id == tab.id ? "checkmark" : other.kind.systemImage)
          }
        }
      } label: {
        Label(item.displayTitle, systemImage: item.kind.systemImage).lineLimit(1)
      }
      .fixedSize(horizontal: false, vertical: true)
      .labelStyle(.titleAndIcon)
      .help("Choose a tab for this pane")
      Spacer(minLength: 0)
      Button("Split Right", systemImage: "rectangle.split.2x1") {
        store.splitPane(tab.id, axis: .columns)
      }
      Button("Split Down", systemImage: "rectangle.split.1x2") {
        store.splitPane(tab.id, axis: .rows)
      }
      Button("Hide Pane", systemImage: "minus.square") { store.hidePane(tab.id) }
    }
    .buttonStyle(.borderless)
    .labelStyle(.iconOnly)
    .controlSize(.small)
    .padding(.horizontal, 8).frame(height: 27)
    .background(.bar)
    .overlay(alignment: .bottom) {
      Rectangle().fill(
        store.selectedID == tab.id ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator)
      )
      .frame(height: 1)
    }
  }
}
