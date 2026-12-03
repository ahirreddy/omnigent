import OmnigentCoreFFI
import OmnigentStores
import OmnigentUIComponents
import SwiftUI

/// Inbox, grids and other session-less pages have no tab strip. Let the user choose the
/// session whose host should run the browser.
struct SessionlessNewTab: ViewModifier {
  let tabs: WindowTabs
  @Binding var isPresented: Bool

  func body(content: Content) -> some View {
    content
      .toolbar {
        if tabs.groups.currentSessionID == nil || tabs.groups.currentGrid != nil {
          ToolbarItem(placement: .primaryAction) {
            Button("New Tab", systemImage: "plus") { isPresented = true }
              .help("New tab (Command-T)")
              .accessibilityIdentifier("tab-new-without-session")
          }
        }
      }
      #if os(macOS)
        .background {
          if isPresented {
            SessionlessNewTabPanel(tabs: tabs, close: { isPresented = false })
            .frame(width: 0, height: 0)
          }
        }
      #else
        .sheet(isPresented: $isPresented) {
          SessionlessNewTabPage(tabs: tabs, close: { isPresented = false })
        }
      #endif
  }
}

struct SessionlessTabOption: Equatable, Identifiable {
  let id: String
  let title: String
  let workspace: String

  func matches(_ search: String) -> Bool {
    search.isEmpty || title.localizedCaseInsensitiveContains(search)
      || workspace.localizedCaseInsensitiveContains(search)
      || id.localizedCaseInsensitiveContains(search)
  }
}

extension SessionlessTabOption {
  init(_ session: OmnigentCoreFFI.SessionSummary) {
    self.init(id: session.id, title: session.title, workspace: session.workspace)
  }
}

extension WindowTabs {
  func sessionlessTabOptions(matching search: String = "") -> [SessionlessTabOption] {
    session.connection.sessionList.sessionsByID.values.filter {
      !$0.isArchived && !$0.id.hasPrefix("temp:") && $0.configuration?.parentId == nil
        && (search.isEmpty || SessionlessTabOption($0).matches(search))
    }.sorted { $0.updatedAt == $1.updatedAt ? $0.id < $1.id : $0.updatedAt > $1.updatedAt }
      .map(SessionlessTabOption.init)
  }
}

#if !os(macOS)
  struct SessionlessNewTabPage: View {
    let tabs: WindowTabs
    let close: () -> Void
    @State private var search = ""

    var body: some View {
      let sessions = tabs.sessionlessTabOptions(matching: search)
      VStack(alignment: .leading, spacing: 12) {
        HStack {
          Text("New Tab").font(.title2).accessibilityAddTraits(.isHeader)
          Spacer()
          Button("Done", action: close).keyboardShortcut(.cancelAction)
        }
        Button("New Session", systemImage: "square.and.pencil") {
          close()
          tabs.groups.show(.newSession)
        }
        Divider()
        Label("Remote Browser", systemImage: TabKind.remoteBrowser.systemImage)
          .font(.headline)
        Text(
          tabs.session.remoteBrowserLaunchIssue?.detail
            ?? "Choose the session whose host will stream the browser."
        )
        .font(.callout).foregroundStyle(.secondary)
        TextField("Find a session", text: $search)
          .textFieldStyle(.roundedBorder)
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 2) {
            ForEach(sessions, id: \.id) { row in
              Button {
                close()
                tabs.openRemoteBrowserFromPicker(in: row.id)
              } label: {
                VStack(alignment: .leading, spacing: 2) {
                  Text(row.title.isEmpty ? "Untitled session" : row.title)
                  Text(row.workspace.isEmpty ? row.id : row.workspace)
                    .font(.caption).foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
                .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              .disabled(tabs.session.remoteBrowserLaunchIssue == .missingConnector)
              .accessibilityIdentifier("newtab-remote-session/" + row.id)
            }
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
          if sessions.isEmpty {
            Text(
              search.isEmpty
                ? "Open or create a session to use its remote browser." : "No matching sessions."
            )
            .foregroundStyle(.secondary)
          }
        }
      }
      .padding()
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("newtab-session-picker")
    }
  }
#endif
