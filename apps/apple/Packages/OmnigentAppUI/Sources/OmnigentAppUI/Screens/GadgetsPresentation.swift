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

  func body(content: Content) -> some View {
    let server = connection.connectedServer
    let enabled = connection.pages?.offered?.gadgets == true
    let account = server.map { $0.baseUrl + "\n" + $0.userId }
    content
      .environment(\.openGadgets, enabled ? account.map(opener) : nil)
      .sheet(item: $request, onDismiss: refreshShelf) { request in
        if enabled, let server, let core = connection.core, let url = URL(string: server.baseUrl),
          let webSession, webSession.account == account, request.account == account
        {
          GadgetsSheet(
            core: core, server: url, sessionID: request.sessionID, websiteData: webSession.data,
            gadgetID: request.gadgetID)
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
    if webSession?.account != account { webSession = GadgetWebSession(account: account) }
    request = GadgetRequest(account: account, sessionID: sessionID, gadgetID: gadgetID)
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
  let account: String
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
  @Environment(\.dismiss) private var dismiss
  @State private var directory: GadgetDirectory
  @State private var page: URL?
  @State private var refreshID = UUID()

  init(
    core: ClientCore, server: URL, sessionID: String?, websiteData: WKWebsiteDataStore,
    gadgetID: String? = nil
  ) {
    _page = State(initialValue: gadgetID.map { server.appending(components: "gadget", $0) })
    self.core = core
    self.server = server
    self.sessionID = sessionID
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
          Text("Shared").tag(GadgetDirectory.shared)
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
      GadgetDirectoryList(core: core, directory: directory) { id in
        if case .session(let session) = directory {
          page = server.appending(components: "c", session).appending(queryItems: [
            URLQueryItem(name: "gadget", value: id)
          ])
        } else {
          page = server.appending(components: "gadget", id)
        }
      }
      .id(directory).id(refreshID)
    }.padding()
  }
}

private struct GadgetDirectoryList: View {
  let core: ClientCore
  let directory: GadgetDirectory
  let open: (String) -> Void
  @State private var rows: [GadgetEntry] = []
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
            Text(row.name)
            Spacer()
            if row.writeData == false { Text("Read only").foregroundStyle(.secondary) }
          }.contentShape(Rectangle())
        }.buttonStyle(.plain)
      }
      if let error {
        Text(error)
        Button("Retry") { Task { await load() } }
      } else if busy {
        ProgressView().controlSize(.small)
      } else if cursor != nil {
        Button("Load More") { Task { await load() } }
      } else if rows.isEmpty {
        Text("No gadgets in this list.").foregroundStyle(.secondary)
      }
    }
    .task { await load() }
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
