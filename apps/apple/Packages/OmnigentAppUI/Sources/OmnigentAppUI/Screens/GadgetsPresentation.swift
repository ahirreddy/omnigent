import Foundation
import OmnigentCoreFFI
import OmnigentStores
import OmnigentUIComponents
import SwiftUI
import WebKit

/// The sheet and its ephemeral web sign-in belong to this window's current server and viewer.
struct GadgetsPresentation: ViewModifier {
  let connection: ConnectionStore
  @State private var request: GadgetRequest?
  @State private var webSession: GadgetWebSession?
  @State private var shelfRevision = 0

  private var account: String? {
    connection.connectedServer.map { $0.baseUrl + "\n" + $0.userId }
  }

  func body(content: Content) -> some View {
    let enabled = connection.pages?.offered?.gadgets == true
    content
      .environment(\.openGadgets, enabled ? account.map(opener) : nil)
      .sheet(item: $request, onDismiss: refreshShelf) { request in
        if request.webSession.account == account, let offered = connection.pages?.offered,
          offered.gadgets, let server = connection.connectedServer, let core = connection.core,
          let url = URL(string: server.baseUrl)
        {
          GadgetsSheet(
            core: core, server: url, sessionID: request.sessionID,
            websiteData: request.webSession.data,
            gadgetID: request.gadgetID,
            sharedAvailable: offered.gadgetSharedList,
            sharedFromOpened: offered.gadgetSharedFromOpened)
        }
      }
      .onChange(of: account) { clear() }
      .onChange(of: enabled) { if !enabled { clear() } }
  }

  private func opener(_ account: String) -> OpenGadgetsAction {
    OpenGadgetsAction(
      open: { present(account, sessionID: $0, gadgetID: nil) },
      sidebarRows: {
        AnyView(
          GadgetShelfRows(
            core: connection.core, revision: shelfRevision,
            open: {
              present(account, sessionID: nil, gadgetID: $0)
            }
          ).id(account))
      })
  }

  private func present(_ account: String, sessionID: String?, gadgetID: String?) {
    guard account == self.account, connection.pages?.offered?.gadgets == true else { return }
    let session: GadgetWebSession
    if let webSession, webSession.account == account {
      session = webSession
    } else {
      session = GadgetWebSession(account: account)
      webSession = session
    }
    request = GadgetRequest(webSession: session, sessionID: sessionID, gadgetID: gadgetID)
  }

  private func refreshShelf() {
    shelfRevision += 1
  }

  private func clear() {
    request = nil
    webSession = nil
  }
}

private struct GadgetWebSession {
  let account: String
  let data = WKWebsiteDataStore.nonPersistent()
}

private struct GadgetRequest: Identifiable {
  let webSession: GadgetWebSession
  let id = UUID()
  let sessionID: String?
  let gadgetID: String?
}

/// The first-party web host provides the same sandboxed frame, permissions and writes as the web app.
struct GadgetsSheet: View {
  let core: ClientCore
  let server: URL
  let sessionID: String?
  let websiteData: WKWebsiteDataStore
  let sharedAvailable: Bool
  let sharedFromOpened: Bool
  @Environment(\.dismiss) private var dismiss
  @State private var directory: GadgetDirectory
  @State private var page: URL?
  @State private var refreshID = UUID()

  init(
    core: ClientCore, server: URL, sessionID: String?, websiteData: WKWebsiteDataStore,
    gadgetID: String? = nil, sharedAvailable: Bool = false, sharedFromOpened: Bool = false
  ) {
    _page = State(initialValue: gadgetID.map { server.appending(components: "gadget", $0) })
    self.core = core
    self.server = server
    self.sessionID = sessionID
    self.sharedAvailable = sharedAvailable
    self.sharedFromOpened = sharedFromOpened
    self.websiteData = websiteData
    _directory = State(initialValue: sessionID.map { .session(id: $0) } ?? .owned)
  }

  var body: some View {
    NavigationStack {
      Group {
        if let page {
          GadgetWebView(url: page, websiteData: websiteData)
        } else {
          directoryContent
        }
      }
      .navigationTitle("Gadgets")
      .toolbar {
        if page != nil {
          ToolbarItem(placement: .navigation) {
            Button("Back to Gadgets", systemImage: "chevron.backward") { page = nil }
          }
        }
        ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
      }
    }
    #if os(macOS)
      .frame(minWidth: 640, idealWidth: 860, minHeight: 420, idealHeight: 620)
    #endif
  }

  private var directoryContent: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Picker("Show", selection: $directory) {
          if let sessionID { Text("This session").tag(GadgetDirectory.session(id: sessionID)) }
          Text("Mine").tag(GadgetDirectory.owned)
          if sharedAvailable { Text("Shared with you").tag(GadgetDirectory.shared) }
        }.pickerStyle(.segmented)
        Button("Refresh", systemImage: "arrow.clockwise") { refreshID = UUID() }.labelStyle(
          .iconOnly)
      }
      HStack {
        Button("New Gadget…", systemImage: "plus") {
          page = server.appending(components: "gadget", "new")
        }
        Button("Gadget Library") { page = server.appending(component: "gadget") }
        if let sessionID {
          Button("Open Session Workspace") { page = server.appending(components: "c", sessionID) }
        }
      }
      GadgetDirectoryList(core: core, directory: directory, sharedFromOpened: sharedFromOpened) {
        if case .session(let session) = directory {
          page = server.appending(components: "c", session).appending(queryItems: [
            URLQueryItem(name: "gadget", value: $0)
          ])
        } else {
          page = server.appending(components: "gadget", $0)
        }
      }
      .id(directory).id(refreshID)
    }.padding()
      .onChange(of: sharedAvailable) {
        if !sharedAvailable, directory == .shared { directory = .owned }
      }
  }
}

private struct GadgetDirectoryList: View {
  let core: ClientCore
  let directory: GadgetDirectory
  let sharedFromOpened: Bool
  let open: (String) -> Void
  @State private var rows: [GadgetEntry] = []
  @State private var loaded = false
  @State private var cursor: String?
  @State private var seen: Set<String> = []
  @State private var busy = false
  @State private var error: String?

  var body: some View {
    List {
      ForEach(rows, id: \.id) { row in
        Button {
          open(row.id)
        } label: {
          HStack {
            VStack(alignment: .leading) {
              Text(row.name)
              if let subtitle = row.sharedSubtitle {
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
              }
            }
            Spacer()
            if row.writeData == false { Text("Read only").foregroundStyle(.secondary) }
          }.contentShape(Rectangle())
        }.buttonStyle(.plain)
      }
      if let error {
        Text(error)
        Button("Retry") { Task { await load() } }
      } else if busy || !loaded {
        ProgressView().controlSize(.small)
      } else if cursor != nil {
        Button("Load More") { Task { await load() } }
      } else if rows.isEmpty {
        Text(emptyMessage).foregroundStyle(.secondary)
      }
    }
    .task { await load() }
  }

  private var emptyMessage: String {
    guard directory == .shared else { return "No gadgets in this list." }
    return sharedFromOpened
      ? "Nothing yet. Gadgets shared with you show up here after you open their link."
      : "Nothing yet. Gadgets people share with you or your groups show up here."
  }

  private func load() async {
    guard !busy else { return }
    busy = true
    defer { busy = false }
    do {
      let page = try await core.gadgetDirectory(directory: directory, after: cursor)
      guard !Task.isCancelled else { return }
      if let next = page.nextCursor, seen.contains(next) {
        error = "The server returned a repeated gadget page. Refresh the list to try again."
        return
      }
      if let next = page.nextCursor { seen.insert(next) }
      var ids = Set(rows.map(\.id))
      rows += page.entries.filter { ids.insert($0.id).inserted }
      cursor = page.nextCursor
      loaded = true
      error = nil
    } catch {
      if !Task.isCancelled { self.error = error.localizedDescription }
    }
  }
}

private struct GadgetWebView: View {
  let url: URL
  @State private var page: WebPage
  @State private var error: String?
  @State private var attempt = UUID()

  init(url: URL, websiteData: WKWebsiteDataStore) {
    self.url = url
    var configuration = WebPage.Configuration()
    configuration.websiteDataStore = websiteData
    _page = State(initialValue: WebPage(configuration: configuration))
  }

  var body: some View {
    VStack {
      if let error {
        Text(error).foregroundStyle(.secondary)
        Button("Retry") { attempt = UUID() }
      }
      WebView(page)
    }
    .task(id: attempt) {
      error = nil
      do {
        for try await _ in page.load(url) {}
      } catch {
        if !Task.isCancelled, (error as NSError).code != NSURLErrorCancelled {
          self.error = error.localizedDescription
        }
      }
    }
    .onDisappear { page.stopLoading() }
  }
}
