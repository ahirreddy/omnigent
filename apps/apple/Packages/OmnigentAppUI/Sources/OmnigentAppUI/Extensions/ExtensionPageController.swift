import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

@MainActor
protocol ExtensionHostServices: AnyObject {
  func perform(_ method: String, params: String?) async throws -> String
}

@MainActor
protocol ExtensionFramePort: AnyObject {
  func start(_ message: String) async -> Bool
  func send(_ message: String)
  func close()
}

extension ExtensionFrameChannel: ExtensionFramePort {}

struct ExtensionBundleSource {
  var read: @MainActor (_ extensionID: String, _ url: String) async throws -> ExtensionAsset
  var refresh: @MainActor () async -> [Extension]
}

@MainActor
@Observable
final class ExtensionPageController {
  private(set) var state: ExtensionPageState
  let channel: ExtensionFrameChannel
  @ObservationIgnored private let port: any ExtensionFramePort

  @ObservationIgnored private var extensionItem: Extension
  @ObservationIgnored private let page: ExtensionPage
  @ObservationIgnored private let bundle: ExtensionBundleSource
  @ObservationIgnored private let services: any ExtensionHostServices
  @ObservationIgnored private let timeout: Duration
  @ObservationIgnored private let makeNonce: () -> String
  @ObservationIgnored private var identity: ExtensionIdentity?
  @ObservationIgnored private var granted: Set<String> = []
  @ObservationIgnored private var pending:
    [String: (work: Task<Void, Never>, timer: Task<Void, Never>)] = [:]
  @ObservationIgnored private var loading: Task<Void, Never>?
  @ObservationIgnored private var activation: Task<Void, Never>?
  @ObservationIgnored private var handshakeDone = false
  @ObservationIgnored private var staleRetryDone = false
  @ObservationIgnored private(set) var isDark = false

  init(
    extensionItem: Extension, page: ExtensionPage, bundle: ExtensionBundleSource,
    services: any ExtensionHostServices, timeout: Duration = .seconds(10),
    makeNonce: @escaping () -> String = ExtensionPageController.randomNonce,
    port: (any ExtensionFramePort)? = nil
  ) {
    let channel = ExtensionFrameChannel()
    self.channel = channel
    self.port = port ?? channel
    self.extensionItem = extensionItem
    self.page = page
    self.bundle = bundle
    self.services = services
    self.timeout = timeout
    self.makeNonce = makeNonce
    state = ExtensionPageState(title: page.title, phase: .loading)
    channel.loaded = { [weak self] in self?.frameLoaded() }
    channel.reloaded = { [weak self] in self?.fail("Extension frame reloaded during activation") }
    channel.stopped = { [weak self] in self?.fail("Extension frame stopped") }
    channel.received = { [weak self] in self?.receive($0) }
  }

  nonisolated static func randomNonce() -> String {
    var generator = SystemRandomNumberGenerator()
    return (0..<24).map { _ in
      let byte = UInt8.random(in: .min ... .max, using: &generator)
      let hex = String(byte, radix: 16)
      return byte < 16 ? "0\(hex)" : hex
    }.joined()
  }

  func matches(_ item: Extension, _ page: ExtensionPage) -> Bool {
    item.id == extensionItem.id && page == self.page
  }

  func start() {
    closeRuntime()
    handshakeDone = false
    state = ExtensionPageState(title: page.title, phase: .loading)
    loading?.cancel()
    loading = Task { [weak self] in await self?.mount() }
  }

  func retry() {
    staleRetryDone = false
    start()
  }

  func stop() {
    loading?.cancel()
    loading = nil
    closeRuntime()
  }

  func themeChanged(dark: Bool) {
    guard dark != isDark else { return }
    isDark = dark
    if state.phase == .ready { sendTheme() }
  }

  private func mount() async {
    let source: (script: String, styles: String)
    do { source = try await readBundle(extensionItem) } catch let failure as BundleFailure {
      if !Task.isCancelled { fail(failure.message) }
      return
    } catch {
      if !Task.isCancelled { fail("Extension bundle failed to load") }
      return
    }
    guard !Task.isCancelled else { return }
    let identity = ExtensionIdentity(
      extensionId: extensionItem.id, pageId: page.id, view: page.view, nonce: makeNonce(),
      apiVersion: 1)
    self.identity = identity
    granted = Set(extensionGrantedMethods(permissions: extensionItem.permissions))
    let document = extensionDocument(
      script: source.script, styles: source.styles, identity: identity)
    state = ExtensionPageState(
      title: page.title, phase: .activating,
      hostPage: extensionHostPage(document: document, title: page.title, nonce: identity.nonce),
      mountID: identity.nonce)
    activation = Task { [weak self, timeout] in
      guard (try? await Task.sleep(for: timeout)) != nil else { return }
      self?.fail("Extension activation timed out")
    }
  }

  private func frameLoaded() {
    guard let identity, state.phase == .activating else { return }
    guard !handshakeDone else {
      fail("Extension frame reloaded during activation")
      return
    }
    handshakeDone = true
    let message = extensionInitMessage(identity: identity, capabilities: granted.sorted())
    Task { [port] in _ = await port.start(message) }
  }

  func receive(_ text: String) {
    guard let identity, let message = extensionInbound(text: text, identity: identity) else {
      return
    }
    switch message {
    case .ready:
      guard state.phase == .activating else { return }
      activation?.cancel()
      activation = nil
      state.phase = .ready
      sendTheme()
    case .incompatible(let sdkApiVersion):
      let sdk =
        sdkApiVersion.rounded() == sdkApiVersion ? "\(Int(sdkApiVersion))" : "\(sdkApiVersion)"
      fail("Extension SDK API \(sdk) is incompatible with host API \(identity.apiVersion)")
    case .failed(let message):
      fail(message)
    case .cancel(let requestID):
      if let entry = pending.removeValue(forKey: requestID) {
        entry.timer.cancel()
        entry.work.cancel()
      }
    case .request(let requestID, let method, let params):
      handle(requestID, method: method, params: params, identity: identity)
    }
  }

  private func sendError(
    _ requestID: String, code: String, message: String, identity: ExtensionIdentity
  ) {
    port.send(
      extensionErrorMessage(
        identity: identity, requestId: requestID, code: code, message: message))
  }

  private func handle(
    _ requestID: String, method: String, params: String?, identity: ExtensionIdentity
  ) {
    let refusal: (code: String, message: String)? =
      if !granted.contains(method) {
        ("MethodNotFound", "Host method is not available")
      } else if pending[requestID] != nil {
        ("DuplicateRequest", "Request ID is already active")
      } else if pending.count >= 32 { ("Busy", "Too many extension host requests") } else { nil }
    if let refusal {
      sendError(requestID, code: refusal.code, message: refusal.message, identity: identity)
      return
    }
    let services = services
    let work = Task { [weak self] in
      let outcome: Result<String, ExtensionHostFault>
      do { outcome = .success(try await services.perform(method, params: params)) } catch {
        outcome = .failure(Self.fault(error))
      }
      self?.finish(requestID, method: method, outcome: outcome, identity: identity)
    }
    let timer = Task { [weak self, timeout] in
      guard (try? await Task.sleep(for: timeout)) != nil else { return }
      self?.timedOut(requestID, identity: identity)
    }
    pending[requestID] = (work, timer)
  }

  private func finish(
    _ requestID: String, method: String, outcome: Result<String, ExtensionHostFault>,
    identity: ExtensionIdentity
  ) {
    guard identity == self.identity, let entry = pending.removeValue(forKey: requestID) else {
      return
    }
    entry.timer.cancel()
    switch outcome {
    case .success(let result):
      port.send(
        extensionResponseMessage(
          identity: identity, requestId: requestID, method: method, resultJson: result))
    case .failure(.Failed(let code, let message)):
      sendError(requestID, code: code, message: message, identity: identity)
    }
  }

  nonisolated static func fault(_ error: any Error) -> ExtensionHostFault {
    switch error {
    case let fault as ExtensionHostFault: fault
    case is CancellationError: .Failed(code: "Cancelled", message: "Host operation cancelled")
    case let core as CoreError: .Failed(code: "HostError", message: core.message)
    default: .Failed(code: "HostError", message: "Host call failed")
    }
  }

  private func timedOut(_ requestID: String, identity: ExtensionIdentity) {
    guard identity == self.identity, let entry = pending.removeValue(forKey: requestID) else {
      return
    }
    entry.work.cancel()
    sendError(
      requestID, code: "RequestTimeout", message: "Host request timed out", identity: identity)
  }

  private func sendTheme() {
    guard let identity,
      let event = extensionEventMessage(
        identity: identity, event: "theme.changed", valueJson: extensionThemeResult(dark: isDark))
    else { return }
    port.send(event)
  }

  private func fail(_ message: String) {
    closeRuntime()
    state = ExtensionPageState(title: page.title, phase: .failed(String(message.prefix(512))))
  }

  private func closeRuntime() {
    activation?.cancel()
    activation = nil
    for entry in pending.values {
      entry.timer.cancel()
      entry.work.cancel()
    }
    pending = [:]
    if let identity {
      port.send(extensionDisposeMessage(identity: identity))
      port.close()
    }
    identity = nil
  }

  // MARK: Bundle

  private struct BundleFailure: Error {
    let message: String
    let isStale: Bool
  }

  private func readBundle(_ item: Extension) async throws -> (script: String, styles: String) {
    do { return try await readAssets(item) } catch let failure as BundleFailure
      where failure.isStale && !staleRetryDone
    {
      staleRetryDone = true
      guard let refreshed = await bundle.refresh().first(where: { $0.id == item.id }) else {
        throw failure
      }
      extensionItem = refreshed
      return try await readAssets(refreshed)
    }
  }

  private func readAssets(_ item: Extension) async throws -> (script: String, styles: String) {
    guard let assets = item.bundle else {
      throw BundleFailure(message: "Extension bundle is unavailable", isStale: false)
    }
    let script = try await asset(item.id, assets.scriptUrl, kind: "script")
    let styles =
      if let styleURL = assets.styleUrl {
        try await asset(item.id, styleURL, kind: "styles")
      } else { "" }
    return (script, styles)
  }

  private func asset(_ extensionID: String, _ url: String, kind: String) async throws -> String {
    let read: ExtensionAsset
    do { read = try await bundle.read(extensionID, url) } catch {
      let reason = (error as? CoreError)?.message ?? String(describing: error)
      throw BundleFailure(message: "Extension \(kind) failed to load: \(reason)", isStale: false)
    }
    switch read {
    case .loaded(let text): return text
    case .stale:
      throw BundleFailure(message: "Extension \(kind) failed to load (404)", isStale: true)
    }
  }
}

// MARK: - Page Adapter

struct ExtensionPageAdapter: PageAdapter {
  let connection: ConnectionStore
  let extensionID: String
  let route: String
  let show: @MainActor (SidebarDestination) -> Void
  let newSession: @MainActor (ProjectSummary?) -> Void

  var local = NativeValue<ExtensionPageController?>.local(nil)
  var identity: AnyHashable { ObjectIdentifier(connection) }

  func render(in page: PageAdapterContent<Self>) {
    let open = page.context.openURL
    page.load("mount", key: "\(extensionID)/\(route)/\(resolved?.1.id ?? "")") { mount(open: open) }
    if let controller = local.value {
      page.show(
        ExtensionPageView(
          state: controller.state, channel: controller.channel,
          actions: ExtensionPageActions(
            retry: { controller.retry() }, themeChanged: { controller.themeChanged(dark: $0) })))
    } else {
      let phase: ExtensionPageState.Phase =
        connection.extensions?.isLoading == true ? .loading : .notFound
      page.show(
        ExtensionPageView(
          state: ExtensionPageState(title: "", phase: phase),
          channel: ExtensionFrameChannel(), actions: .inert))
    }
  }

  func stop() { local.value?.stop() }

  private var resolved: (Extension, ExtensionPage)? {
    connection.extensions?.page(extensionID: extensionID, route: route)
  }

  private func mount(open: @escaping @MainActor (URL) -> Void) {
    let controller = local.value
    guard let (item, page) = resolved else {
      controller?.stop()
      local.value = nil
      return
    }
    if let controller, controller.matches(item, page) {
      controller.start()
      return
    }
    controller?.stop()
    let made = Self.controller(
      item, page: page, connection: connection,
      routes: ExtensionNavigationRoutes(show: show, newSession: newSession, openExternal: open))
    local.value = made
    made.start()
  }

  static func controller(
    _ item: Extension, page: ExtensionPage, connection: ConnectionStore,
    routes: ExtensionNavigationRoutes
  ) -> ExtensionPageController {
    let storage = connection.connectedServer.map {
      ExtensionUserStorage(server: $0.baseUrl, userID: $0.userId, extensionID: item.id)
    }
    let services = LiveExtensionHostServices(
      extensionItem: item, connection: connection, routes: routes, storage: storage)
    let extensions = connection.extensions
    let core = connection.core
    let controller = ExtensionPageController(
      extensionItem: item, page: page,
      bundle: ExtensionBundleSource(
        read: { extensionID, url in
          guard let core else { throw LiveExtensionHostServices.unavailable("Extension bundle") }
          return try await core.extensionAsset(extensionId: extensionID, url: url)
        },
        refresh: { await extensions?.reload() ?? [] }),
      services: services)
    services.isDark = { [weak controller] in controller?.isDark ?? false }
    return controller
  }
}

// MARK: - User Storage

@MainActor
final class ExtensionUserStorage {
  static let maxBytes = 256 * 1024
  static let maxKeys = 128

  private let defaults: UserDefaults
  private let key: String

  init(server: String, userID: String, extensionID: String, defaults: UserDefaults = .standard) {
    self.defaults = defaults
    let parts = [server, userID, extensionID].map {
      $0.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? $0
    }
    key = "omnigent.extension-storage.v1/" + parts.joined(separator: "/")
  }

  private var values: [String: String] {
    defaults.dictionary(forKey: key) as? [String: String] ?? [:]
  }

  func get(_ key: String) -> String? { values[key] }

  func set(_ write: ExtensionStorageWrite) throws(ExtensionHostFault) {
    var stored = values
    stored[write.key] = write.json
    guard stored.values.reduce(0, { $0 + $1.utf8.count }) <= Self.maxBytes,
      stored.count <= Self.maxKeys
    else { throw .Failed(code: "QuotaExceeded", message: "Extension storage quota exceeded") }
    defaults.set(stored, forKey: key)
  }

  func delete(_ key: String) {
    var stored = values
    if stored.removeValue(forKey: key) != nil { defaults.set(stored, forKey: self.key) }
  }
}
