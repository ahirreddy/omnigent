import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents
import WebKit

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The sheet and its ephemeral sign-in belong to this window's current server and viewer.
final class GadgetsPresentation {
  private let connection: ConnectionStore
  private let revision = NativeValue.local(0)
  private var context = NativeViewContext()
  private var webSession: GadgetWebSession?
  private var sheet: NativeSheet?
  private weak var current: GadgetLibrary?
  private var enabledAccount: String?

  init(connection: ConnectionStore) {
    self.connection = connection
  }

  private var account: String? {
    guard connection.pages?.offered?.gadgets == true else { return nil }
    return connection.connectedServer.map { $0.baseUrl + "\n" + $0.userId }
  }

  func update(in context: inout NativeViewContext) {
    let viewer = account
    if enabledAccount != viewer { stop() }
    enabledAccount = viewer
    self.context = context
    context.openGadgets = viewer.map(opener)
    if let offered = connection.pages?.offered {
      current?.configure(
        shared: offered.gadgetSharedList, fromOpened: offered.gadgetSharedFromOpened)
    }
  }

  func stop() {
    enabledAccount = nil
    current = nil
    sheet?.dismiss()
    sheet = nil
    webSession = nil
  }

  private func opener(_ viewer: String) -> OpenGadgetsAction {
    OpenGadgetsAction(
      account: viewer, revision: revision.value,
      open: { [weak self] in self?.present(viewer, sessionID: $0, gadgetID: nil) },
      openPin: { [weak self] in self?.present(viewer, sessionID: nil, gadgetID: $0) },
      refresh: { [weak self] in self?.refresh(viewer) },
      loadPins: { [weak self] in
        guard self?.account == viewer, self?.enabledAccount == viewer,
          let core = self?.connection.core
        else { throw CancellationError() }
        return try await Self.pinnedGadgets(core)
      })
  }

  private func refresh(_ viewer: String) {
    if account == viewer, enabledAccount == viewer { revision.value += 1 }
  }

  private func present(_ viewer: String, sessionID: String?, gadgetID: String?) {
    guard viewer == enabledAccount, viewer == account, sheet == nil,
      let offered = connection.pages?.offered, let server = connection.connectedServer,
      let core = connection.core, let url = URL(string: server.baseUrl)
    else { return }
    let session = webSession ?? GadgetWebSession()
    webSession = session
    let library = GadgetsSheet(
      core: core, server: url, sessionID: sessionID, websiteData: session.data,
      gadgetID: gadgetID, sharedAvailable: offered.gadgetSharedList,
      sharedFromOpened: offered.gadgetSharedFromOpened)
    sheet = context.presentSheet(
      "Gadgets", size: .init(width: 860, height: 620),
      onDismiss: { [weak self] in
        guard let self, self.webSession === session else { return }
        sheet = nil
        current = nil
        refresh(viewer)
      },
      content: { local in
        let view = library.makeView(in: local)
        self.current = view
        return view
      })
  }
}

private final class GadgetWebSession {
  let data = WKWebsiteDataStore.nonPersistent()
}

struct GadgetsSheet {
  let core: ClientCore
  let server: URL
  let sessionID: String?
  let websiteData: WKWebsiteDataStore
  var gadgetID: String?
  var sharedAvailable = false
  var sharedFromOpened = false

  func makeView(in context: NativeViewContext = .init()) -> GadgetLibrary {
    GadgetLibrary(self, in: context)
  }
}

final class GadgetLibrary: NativeSlot {
  private let source: GadgetsSheet
  private let context: NativeViewContext
  private let sections = NativeSlot()
  private let directory = NativeSlot()
  private let table = GadgetDirectoryTable()
  private let footer = NativeSlot()
  private var shared = false
  private var fromOpened = false
  private var choice: GadgetDirectory
  private var page: URL?
  private var loaded = false
  private var cursor: String?
  private var seen: Set<String> = []
  private var error: String?
  private var load: Task<Void, Never>?

  init(_ source: GadgetsSheet, in context: NativeViewContext) {
    self.source = source
    self.context = context
    choice = source.sessionID.map { .session(id: $0) } ?? .owned
    super.init(frame: .zero)
    table.open = { [weak self] in self?.open($0) }
    directory.content = makeDirectory()
    configure(shared: source.sharedAvailable, fromOpened: source.sharedFromOpened)
    if let id = source.gadgetID {
      navigate(to: source.server.appending(components: "gadget", id))
    } else {
      content = directory
    }
    attachmentDidChange = { [weak self] attached in
      guard let self else { return }
      if !attached { stop() } else if page == nil, !loaded { read() }
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func configure(shared: Bool, fromOpened: Bool) {
    let rebuild = sections.content == nil || self.shared != shared
    guard rebuild || self.fromOpened != fromOpened else { return }
    self.shared = shared
    self.fromOpened = fromOpened
    if !shared && choice == .shared { select(.owned) }
    if rebuild {
      var entries: [(String, GadgetDirectory)] = []
      if let id = source.sessionID { entries.append(("This session", .session(id: id))) }
      entries.append(("Mine", .owned))
      if shared { entries.append(("Shared with you", .shared)) }
      let selection = NativeValue.local(entries.firstIndex { $0.1 == choice } ?? 0)
      let selected = NativeValue(
        get: { selection.value },
        set: { [weak self] index in
          guard entries.indices.contains(index) else { return }
          selection.value = index
          self?.select(entries[index].1)
        })
      sections.content = ContentSegments(
        "Show", labels: entries.map(\.0), selection: selected, in: context)
    }
    updateFooter()
  }

  private func makeDirectory() -> NativeView {
    let controls = NativeStack(.horizontal, spacing: 8, alignment: .center)
    controls.append(sections, share: 1)
    let refresh = ContentAction("Refresh", symbol: "arrow.clockwise", iconOnly: true, in: context) {
    }
    refresh.invoke = { [weak self] in self?.reset() }
    controls.append(refresh)
    let server = source.server
    let actions = NativeStack(.horizontal, spacing: 12, alignment: .center)
    actions.append(
      ContentAction("New Gadget…", symbol: "plus", in: context) { [weak self] in
        self?.navigate(to: server.appending(components: "gadget", "new"))
      })
    actions.append(
      ContentAction("Gadget Library", in: context) { [weak self] in
        self?.navigate(to: server.appending(component: "gadget"))
      })
    if let id = source.sessionID {
      actions.append(
        ContentAction("Open Session Workspace", in: context) { [weak self] in
          self?.navigate(to: server.appending(components: "c", id))
        })
    }
    let body = NativeStack(spacing: 10, insets: .init(16))
    body.append(controls)
    body.append(NativeScrollPane(content: actions, axis: .horizontal))
    body.append(table, share: 1)
    body.append(footer)
    return body
  }

  private func select(_ directory: GadgetDirectory) {
    guard choice != directory else { return }
    choice = directory
    reset()
  }

  private func reset() {
    stop()
    loaded = false
    error = nil
    cursor = nil
    seen.removeAll()
    table.clear()
    read()
  }

  private func open(_ id: String) {
    if case .session(let session) = choice {
      navigate(
        to: source.server.appending(components: "c", session)
          .appending(queryItems: [URLQueryItem(name: "gadget", value: id)]))
    } else {
      navigate(to: source.server.appending(components: "gadget", id))
    }
  }

  private func navigate(to url: URL) {
    stop()
    page = url
    let body = NativeStack(spacing: 8)
    body.append(
      ContentAction("Back to Gadgets", symbol: "chevron.backward", in: context) { [weak self] in
        guard let self else { return }
        page = nil
        content = directory
        reset()
      })
    body.append(GadgetWebView(url: url, websiteData: source.websiteData, in: context), share: 1)
    content = body
  }

  private var emptyMessage: String {
    guard choice == .shared else { return "No gadgets in this list." }
    return fromOpened
      ? "Nothing yet. Gadgets shared with you show up here after you open their link."
      : "Nothing yet. Gadgets people share with you or your groups show up here."
  }

  private func updateFooter() {
    if load != nil || !loaded && error == nil {
      footer.content = LoadingCaptionView(title: "Loading gadgets…")
    } else if let error {
      let message = contentLabel(error, font: context.font(.body))
      let retry = ContentAction("Retry", in: context) { [weak self] in self?.read() }
      footer.content = NativeStack(spacing: 6, views: [message, retry])
    } else if cursor != nil {
      footer.content = ContentAction("Load More", in: context) { [weak self] in self?.read() }
    } else if table.isEmpty {
      footer.content = contentLabel(emptyMessage, font: context.font(.body), color: .secondaryText)
    } else {
      footer.content = nil
    }
  }

  private func stop() {
    load?.cancel()
    load = nil
  }

  private func read() {
    guard contentIsAttached, load == nil, page == nil else { return }
    load = Task { [weak self, core = source.core, choice, cursor] in
      defer {
        if !Task.isCancelled {
          self?.load = nil
          self?.updateFooter()
        }
      }
      do {
        let result = try await core.gadgetDirectory(directory: choice, after: cursor)
        guard let self, !Task.isCancelled else { return }
        if let next = result.nextCursor, !seen.insert(next).inserted {
          error = "The server returned a repeated gadget page. Refresh the list to try again."
          return
        }
        table.append(result.entries)
        self.cursor = result.nextCursor
        loaded = true
        error = nil
      } catch {
        if !Task.isCancelled { self?.error = error.localizedDescription }
      }
    }
    updateFooter()
  }
}

/// Keep navigation inside the account's ephemeral web session, including retries.
private final class GadgetWebView: NativeSlot, WKNavigationDelegate {
  private let web: WKWebView
  private let url: URL
  private let error = NativeSlot()
  private let context: NativeViewContext

  init(url: URL, websiteData: WKWebsiteDataStore, in context: NativeViewContext) {
    self.url = url
    self.context = context
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = websiteData
    web = WKWebView(frame: .zero, configuration: configuration)
    super.init(frame: .zero)
    web.navigationDelegate = self
    let body = NativeStack(views: [error])
    body.append(web, share: 1)
    content = body
    attachmentDidChange = { [weak self] attached in
      guard let self else { return }
      if attached { start() } else { web.stopLoading() }
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func start() {
    error.content = nil
    web.load(URLRequest(url: url))
  }

  private func show(_ failure: any Error) {
    guard contentIsAttached, (failure as NSError).code != NSURLErrorCancelled else { return }
    let message = contentLabel(
      failure.localizedDescription, font: context.font(.body), color: .secondaryText)
    let retry = ContentAction("Retry", in: context) { [weak self] in self?.start() }
    error.content = NativeStack(spacing: 6, views: [message, retry])
  }

  func webView(
    _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation?,
    withError error: any Error
  ) { show(error) }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation?, withError error: any Error)
  {
    show(error)
  }
}

// MARK: - Pins

extension GadgetsPresentation {
  private struct RepeatedPage: LocalizedError {
    var errorDescription: String? {
      String(localized: "The server returned a repeated page of pinned gadgets.")
    }
  }

  static func pinnedGadgets(_ core: ClientCore) async throws -> [GadgetPin] {
    var pins: [GadgetPin] = []
    var cursor: String?
    var seen: Set<String> = []
    var ids: Set<String> = []
    repeat {
      let page = try await core.gadgetDirectory(directory: .pinned, after: cursor)
      try Task.checkCancellation()
      for entry in page.entries where ids.insert(entry.id).inserted {
        pins.append(GadgetPin(id: entry.id, name: entry.name))
      }
      cursor = page.nextCursor
      if let cursor, !seen.insert(cursor).inserted { throw RepeatedPage() }
    } while cursor != nil
    return pins
  }
}

// MARK: - Directory Table

/// A directory may span many pages. Keep a single scrolling table across pagination.
final class GadgetDirectoryTable: NativeSlot {
  var open: ((String) -> Void)?
  private var entriesByID: [String: GadgetEntry] = [:]
  private var order: [String] = []
  var isEmpty: Bool { order.isEmpty }

  private let list = NativeListView<Int, String>(style: .plain)

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      list.selectionMode = .single(allowsEmpty: true)
      list.rowHeight = .measured(estimated: 54) { [weak self] id, _ in
        guard let row = self?.entriesByID[id] else { return 54 }
        let title = NSFont.preferredFont(forTextStyle: .body)
        let detail = NSFont.preferredFont(forTextStyle: .caption1)
        let subtitle = row.sharedSubtitle == nil ? 0 : detail.boundingRectForFont.height + 2
        return ceil(title.boundingRectForFont.height + subtitle) + 16
      }
      list.makeRow = { _ in GadgetCell(frame: .zero) }
      list.configureRow = { [weak self] view, id, _ in
        guard let row = self?.entriesByID[id], let cell = view as? GadgetCell else { return }
        cell.show(row)
      }
    #else
      list.rowHeight = .automatic(estimated: 54)
      list.showsSeparators = true
      list.configureUIKitCell = { [weak self] cell, id, _ in
        guard let row = self?.entriesByID[id] else { return }
        var configuration = cell.defaultContentConfiguration()
        configuration.text = row.name
        configuration.secondaryText = row.sharedSubtitle
        cell.contentConfiguration = configuration
        cell.accessoryView =
          row.writeData == false
          ? contentLabel(
            "Read only", font: .preferredFont(forTextStyle: .caption1), color: .secondaryText) : nil
        cell.accessoryView?.sizeToFit()
        cell.accessibilityTraits.insert(.button)
      }
    #endif
    list.activationPolicy = .singleClick
    list.onActivate = { [weak self] id, _ in self?.open?(id) }
    list.tableView.identify("gadget-directory")
    content = list
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func clear() {
    order.removeAll()
    entriesByID.removeAll()
    list.apply(rows: [])
  }

  func append(_ entries: [GadgetEntry]) {
    for entry in entries where entriesByID[entry.id] == nil {
      entriesByID[entry.id] = entry
      order.append(entry.id)
    }
    list.apply(rows: order)
  }
}

#if os(macOS)
  private final class GadgetCell: NativeLayoutView {
    private let name = contentLabel("", font: .preferredFont(forTextStyle: .body), lines: 1)
    private let detail = contentLabel(
      "", font: .preferredFont(forTextStyle: .caption1), color: .secondaryText, lines: 1)
    private let permission = contentLabel(
      "Read only", font: .preferredFont(forTextStyle: .body), color: .secondaryText, lines: 1)
    private let line = NativeStack(
      .horizontal, spacing: 10, insets: .init(horizontal: 8, vertical: 4))

    override init(frame: CGRect) {
      super.init(frame: frame)
      let labels = NativeStack(spacing: 2, views: [name, detail])
      line.append(labels, share: 1)
      line.append(permission)
      addSubview(line)
    }

    func show(_ row: GadgetEntry) {
      name.setContent(row.name)
      detail.isHidden = row.sharedSubtitle == nil
      detail.setContent(row.sharedSubtitle ?? "")
      permission.isHidden = row.writeData != false
      toolTip = row.name
      line.requestLayout()
    }
  }
#endif
