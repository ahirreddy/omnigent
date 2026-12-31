import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentDeepLinks
import OmnigentPlatform
import OmnigentServices
import OmnigentStores
import OmnigentUIComponents
import WebKit

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Request sent by an embedded workspace web view to open a workspace tab natively.
struct EmbeddedWorkspaceTabRequest {
  var sessionID: String
  var kind: String
  var path: String?
  var line: Int?
  var comment: String?
  var url: String?
  var commit: String?
  var query: String?
  var newTab: Bool
}

/// Navigation actions invoked by an embedded web SPA page back into the native shell.
struct EmbeddedWebRoutes {
  var openDestination: @MainActor (NavTarget) -> Void
  var syncDestination: @MainActor (NavTarget) -> Void
  var syncProjectByName: @MainActor (String) -> Void
  var openLinkedSession: @MainActor (String) -> Void
  var openLinkedFile: @MainActor (String, String?, String) -> Void
  var openLinkedMessage: @MainActor (String, String) -> Void
  var openSettings: @MainActor (String?) -> Void
  var openApproval: @MainActor (OmnigentDeepLinks.DeepLinkRoute) -> Void
  var openExternalURL: @MainActor (URL) -> Void
  var openNewSession: @MainActor (String?) -> Void
  var openWorkspaceTab: (@MainActor (EmbeddedWorkspaceTabRequest) -> Void)?
  var syncTabTitle: (@MainActor (String) -> Void)?
  var onSignOut: (@MainActor () -> Void)?
  var syncSettingsSection: (@MainActor (String) -> Void)?
  var onEmbeddedHeight: (@MainActor (CGFloat, Bool) -> Void)?
  var onChooseIdea: (@MainActor (String, String) -> Void)?
}

/// Owns a single loopback `LocalWebAppBridge` and a warm pool (size 1 normally, growing only for
/// split panes) of `WKWebView` instances for one `ServerSession`.
@Observable final class EmbeddedWebPagesHost {
  enum Availability: Equatable {
    case idle
    case starting
    case ready(mountPath: String)
    case unavailable
  }

  private(set) var availability: Availability = .idle

  @ObservationIgnored private weak var connection: ConnectionStore?
  @ObservationIgnored private var bridge: LocalWebAppBridge?
  @ObservationIgnored private var startTask: Task<Void, Never>?
  @ObservationIgnored private var recoveryTask: (id: UUID, task: Task<Bool, Never>)?
  @ObservationIgnored private var boundAccount: String?
  @ObservationIgnored private var boundGeneration: UInt64 = 0
  @ObservationIgnored private var serverBaseURL: String?
  @ObservationIgnored private var slots: [WebSPASlot] = []
  @ObservationIgnored private var webDataStore = WKWebsiteDataStore.nonPersistent()
  @ObservationIgnored private var observers: [any NSObjectProtocol] = []
  #if os(iOS)
    private static let maxWarmSlots = 1
  #else
    private static let maxWarmSlots = 6
  #endif

  convenience init(session: ServerSession) {
    self.init(connection: session.connection)
  }

  init(connection: ConnectionStore) {
    self.connection = connection
    observers.append(
      NotificationCenter.default.addObserver(
        forName: UserDefaults.didChangeNotification,
        object: nil,
        queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.syncAppearanceToAllSlots() }
      })
    #if os(macOS)
      observers.append(
        NotificationCenter.default.addObserver(
          forName: NSColor.systemColorsDidChangeNotification,
          object: nil,
          queue: .main
        ) { [weak self] _ in
          MainActor.assumeIsolated { self?.syncAppearanceToAllSlots() }
        })
    #else
      for name in [
        UIApplication.willEnterForegroundNotification,
        UIApplication.didBecomeActiveNotification,
      ] {
        observers.append(
          NotificationCenter.default.addObserver(
            forName: name,
            object: nil,
            queue: .main
          ) { [weak self] _ in
            MainActor.assumeIsolated { self?.ensureBridgeAlive() }
          })
      }
      for name in [
        UIApplication.didReceiveMemoryWarningNotification,
        UIApplication.didEnterBackgroundNotification,
      ] {
        observers.append(
          NotificationCenter.default.addObserver(
            forName: name,
            object: nil,
            queue: .main
          ) { [weak self] _ in
            MainActor.assumeIsolated { self?.evictIdleSlots() }
          })
      }
    #endif
  }

  isolated deinit {
    for observer in observers { NotificationCenter.default.removeObserver(observer) }
    observers.removeAll()
    reset()
  }

  /// Whether the host has an active online server connection to retry loading the SPA.
  var canRetry: Bool {
    guard let conn = connection else { return false }
    let visiblyOffline = conn.isOffline && conn.health.visibleDisruption == .offline
    return conn.isSignedIn && !visiblyOffline && conn.webTransports != nil
  }

  /// Ensures the loopback bridge is started for the currently signed-in server.
  func ensureStarted() {
    guard let conn = connection else { return }
    let visiblyOffline = conn.isOffline && conn.health.visibleDisruption == .offline
    guard conn.isSignedIn, !visiblyOffline, let core = conn.core,
      let server = conn.connectedServer, let transports = conn.webTransports
    else {
      reset()
      availability = .unavailable
      return
    }
    if boundAccount != server.accountId || boundGeneration != conn.signedInGeneration {
      reset()
      boundAccount = server.accountId
      boundGeneration = conn.signedInGeneration
    }
    serverBaseURL = server.baseUrl
    guard availability == .idle else { return }
    availability = .starting

    let bundled = LocalWebAppBridge.defaultBundledWebRoot()
    let rawMount = URL(string: server.baseUrl)?.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) ?? ""
    let serverMount = rawMount.isEmpty ? "" : "/\(rawMount)"
    let effectiveMount = bundled != nil ? "" : serverMount
    let newBridge = LocalWebAppBridge(core: core, transports: transports, bundledWebRoot: bundled)
    bridge = newBridge

    startTask = Task { [weak self, weak newBridge] in
      guard let self, let newBridge else { return }
      do {
        _ = try await newBridge.start()
        let hasSPA = await newBridge.probeSPA(mountPath: serverMount)
        guard !Task.isCancelled, self.bridge === newBridge else {
          newBridge.stop()
          return
        }
        if hasSPA {
          self.availability = .ready(mountPath: effectiveMount)
        } else {
          newBridge.stop()
          self.bridge = nil
          self.availability = .unavailable
        }
      } catch {
        guard !Task.isCancelled, self.bridge === newBridge else {
          newBridge.stop()
          return
        }
        newBridge.stop()
        self.bridge = nil
        self.availability = .unavailable
      }
    }
  }

  /// Stops the bridge and tears down all web views (called on sign-out, account switch, or deinit).
  func reset() {
    startTask?.cancel()
    startTask = nil
    recoveryTask?.task.cancel()
    recoveryTask = nil
    for slot in slots { slot.teardown() }
    slots.removeAll()
    webDataStore = .nonPersistent()
    bridge?.stop()
    bridge = nil
    boundAccount = nil
    boundGeneration = 0
    availability = .idle
  }

  /// Checks whether the loopback bridge survived background suspension and recovers active slots if restarted.
  func ensureBridgeAlive() {
    _ = beginBridgeRecoveryTask()
  }

  fileprivate func ensureBridgeAliveAsync() async -> Bool {
    guard let task = beginBridgeRecoveryTask() else {
      if case .ready = availability, bridge != nil { return true }
      return false
    }
    return await task.value
  }

  private func beginBridgeRecoveryTask() -> Task<Bool, Never>? {
    if let existing = recoveryTask { return existing.task }
    guard case .ready = availability, let currentBridge = bridge else { return nil }
    let id = UUID()
    let task = Task { [weak self, weak currentBridge] () -> Bool in
      defer {
        if self?.recoveryTask?.id == id { self?.recoveryTask = nil }
      }
      guard let self, let currentBridge else { return false }
      do {
        let restarted = try await currentBridge.ensureAlive()
        guard !Task.isCancelled, self.bridge === currentBridge else { return false }
        if restarted { self.recoverSlotsAfterBridgeRestart() }
        return true
      } catch {
        guard !Task.isCancelled, self.bridge === currentBridge else { return false }
        self.markUnavailable()
        return false
      }
    }
    recoveryTask = (id, task)
    return task
  }

  private func recoverSlotsAfterBridgeRestart() {
    evictIdleSlots()
    for slot in slots {
      slot.rebootstrapAfterBridgeRestart()
    }
  }

  private func evictIdleSlots() {
    var mounted: [WebSPASlot] = []
    for slot in slots {
      if slot.owner == nil {
        slot.teardown()
      } else {
        mounted.append(slot)
      }
    }
    slots = mounted
  }

  private func markUnavailable() {
    startTask?.cancel()
    startTask = nil
    recoveryTask?.task.cancel()
    recoveryTask = nil
    for slot in slots { slot.teardown() }
    slots.removeAll()
    webDataStore = .nonPersistent()
    bridge?.stop()
    bridge = nil
    availability = .unavailable
  }

  fileprivate func handleIdleSlotTerminated(_ slot: WebSPASlot) {
    guard slot.owner == nil else { return }
    slots.removeAll { $0 === slot }
    slot.teardown()
  }

  fileprivate func handleSlotTerminationExhausted(_ slot: WebSPASlot) {
    guard slots.contains(where: { $0 === slot }) else { return }
    markUnavailable()
  }

  /// Releases and tears down any warm slot explicitly pinned to `key` (e.g. when a workspace tab closes).
  func releaseSlotKey(_ key: String) {
    guard let index = slots.firstIndex(where: { $0.slotKey == key }) else { return }
    let removed = slots.remove(at: index)
    removed.teardown()
  }

  private func touch(_ slot: WebSPASlot) {
    if let index = slots.firstIndex(where: { $0 === slot }), index != slots.count - 1 {
      slots.remove(at: index)
      slots.append(slot)
    }
  }

  private func pruneIdleSlots() {
    while slots.count > Self.maxWarmSlots, let idleIndex = slots.firstIndex(where: { $0.owner == nil }) {
      let evicted = slots.remove(at: idleIndex)
      evicted.teardown()
    }
  }

  /// Claims a warm `WebSPASlot` for `owner` (preferring an exact `slotKey` match so switching tabs is
  /// instant and keeps scroll/tree state, bounded by an LRU pool of warm slots).
  fileprivate func acquireSlot(
    for owner: ObjectIdentifier,
    slotKey: String?,
    path: String,
    routePrefix: String,
    forceNavigation: Bool,
    allowsSettingsNavigation: Bool,
    nonScrolling: Bool = false,
    routes: EmbeddedWebRoutes,
    context: ViewContext
  ) -> WebSPASlot? {
    guard case .ready(let mountPath) = availability, let bridge else { return nil }
    let fullPath = Self.withMount(mountPath, path: path)
    let fullPrefix = Self.withMount(mountPath, path: routePrefix)
    let appearance = Self.currentAppearance(in: context)

    if let existing = slots.first(where: { $0.owner == owner && $0.nonScrolling == nonScrolling }) {
      existing.slotKey = slotKey
      existing.update(
        path: fullPath, routePrefix: fullPrefix, forceNavigation: forceNavigation,
        allowsSettingsNavigation: allowsSettingsNavigation, routes: routes, appearance: appearance)
      touch(existing)
      return existing
    }
    if let slotKey,
      let keyed = slots.first(where: {
        $0.owner == nil && $0.slotKey == slotKey && $0.nonScrolling == nonScrolling
      })
    {
      keyed.owner = owner
      keyed.update(
        path: fullPath, routePrefix: fullPrefix, forceNavigation: forceNavigation,
        allowsSettingsNavigation: allowsSettingsNavigation, routes: routes, appearance: appearance)
      touch(keyed)
      return keyed
    }
    if slotKey == nil,
      let warm = slots.last(where: {
        $0.owner == nil && $0.slotKey == nil && $0.nonScrolling == nonScrolling
      })
    {
      warm.owner = owner
      warm.update(
        path: fullPath, routePrefix: fullPrefix, forceNavigation: forceNavigation,
        allowsSettingsNavigation: allowsSettingsNavigation, routes: routes, appearance: appearance)
      touch(warm)
      return warm
    }
    if slots.count >= Self.maxWarmSlots,
      let reusable = slots.first(where: { $0.owner == nil && $0.nonScrolling == nonScrolling })
    {
      reusable.owner = owner
      reusable.slotKey = slotKey
      reusable.update(
        path: fullPath, routePrefix: fullPrefix, forceNavigation: true,
        allowsSettingsNavigation: allowsSettingsNavigation, routes: routes, appearance: appearance)
      touch(reusable)
      return reusable
    }
    let created = WebSPASlot(
      owner: owner,
      slotKey: slotKey,
      host: self,
      bridge: bridge,
      dataStore: webDataStore,
      mountPath: mountPath,
      publicBaseURL: serverBaseURL,
      initialPath: fullPath,
      allowsSettingsNavigation: allowsSettingsNavigation,
      nonScrolling: nonScrolling,
      routes: routes,
      appearance: appearance
    )
    slots.append(created)
    pruneIdleSlots()
    return created
  }

  fileprivate func releaseSlot(for owner: ObjectIdentifier) {
    for slot in slots where slot.owner == owner {
      slot.detachOwner()
    }
    pruneIdleSlots()
  }

  private func syncAppearanceToAllSlots() {
    #if os(macOS)
      let systemDark: Bool? = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    #else
      let systemDark: Bool? = nil
    #endif
    for slot in slots {
      slot.syncAppearance(
        Self.currentAppearance(in: ViewContext(), fallbackIsDark: systemDark ?? slot.lastAppearance.isDark)
      )
    }
  }

  private static func withMount(_ mountPath: String, path: String) -> String {
    guard !mountPath.isEmpty else { return path }
    if path == mountPath || path.hasPrefix("\(mountPath)/") || path.hasPrefix("\(mountPath)?") {
      return path
    }
    return path == "/" ? mountPath : "\(mountPath)\(path)"
  }

  static func currentAppearance(in context: ViewContext, fallbackIsDark: Bool? = nil) -> WebAppearanceSnapshot {
    let defaults = context.settingsDefaults
    let storedMode = defaults.string(forKey: ThemePreferences.modeKey) ?? "system"
    let isDark: Bool
    switch storedMode {
    case "dark": isDark = true
    case "light": isDark = false
    default: isDark = fallbackIsDark ?? (context.colorScheme == .dark)
    }
    let usesSystemAccent = defaults.bool(forKey: ThemePreferences.systemAccentKey)
    return WebAppearanceSnapshot(
      mode: storedMode,
      isDark: isDark,
      isDesktopApp: AppPlatform.isMac,
      palette: defaults.string(forKey: ThemePreferences.paletteKey),
      customTheme: defaults.string(forKey: ThemePreferences.customKey),
      systemAccentHex: usesSystemAccent ? resolvedSystemAccentHex(isDark: isDark) : nil,
      uiFontSizePx: readFontInt(forKey: "omnigent:ui-font-size", in: defaults),
      uiFontFamily: readFontFamily(forKey: "omnigent:ui-font-family", in: defaults),
      codeFontSizePx: readFontInt(forKey: "omnigent:code-font-size", in: defaults),
      codeFontFamily: readFontFamily(forKey: "omnigent:code-font-family", in: defaults),
      codeFontWeight: readFontInt(forKey: "omnigent:code-font-weight", in: defaults)
    )
  }

  private static func readFontInt(forKey key: String, in defaults: UserDefaults) -> Int? {
    guard let raw = defaults.object(forKey: key) else { return nil }
    if let number = raw as? NSNumber { return Int(number.doubleValue.rounded()) }
    if let text = raw as? String, let parsed = Double(text.trimmingCharacters(in: .whitespaces)) {
      return Int(parsed.rounded())
    }
    return nil
  }

  private static func readFontFamily(forKey key: String, in defaults: UserDefaults) -> String? {
    guard let raw = defaults.string(forKey: key)?.trimmingCharacters(in: .whitespacesAndNewlines),
      !raw.isEmpty
    else { return nil }
    if raw.hasPrefix("\""), let data = raw.data(using: .utf8),
      let decoded = try? JSONDecoder().decode(String.self, from: data)
    {
      let trimmed = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
      return trimmed.isEmpty ? nil : trimmed
    }
    return raw
  }

  #if os(macOS)
    private static func resolvedSystemAccentHex(isDark: Bool) -> String? {
      let appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
      var resolved: NSColor?
      appearance?.performAsCurrentDrawingAppearance {
        resolved = NSColor.controlAccentColor.usingColorSpace(.sRGB)
      }
      guard let rgb = resolved else { return nil }
      let r = Int((min(1, max(0, rgb.redComponent)) * 255).rounded())
      let g = Int((min(1, max(0, rgb.greenComponent)) * 255).rounded())
      let b = Int((min(1, max(0, rgb.blueComponent)) * 255).rounded())
      func hex(_ v: Int) -> String {
        let s = String(v, radix: 16)
        return s.count == 1 ? "0" + s : s
      }
      return "#\(hex(r))\(hex(g))\(hex(b))"
    }
  #else
    private static func resolvedSystemAccentHex(isDark: Bool) -> String? { nil }
  #endif
}

/// Page wrapper that displays a route inside the server's shared SPA `WKWebView`.
struct EmbeddedWebPage: PageContent {
  let host: EmbeddedWebPagesHost
  let title: String
  let path: String
  let routePrefix: String
  let slotKey: String?
  let forceNavigation: Bool
  let allowsSettingsNavigation: Bool
  let routes: EmbeddedWebRoutes

  init(
    host: EmbeddedWebPagesHost,
    title: String,
    path: String,
    routePrefix: String? = nil,
    slotKey: String? = nil,
    forceNavigation: Bool = false,
    allowsSettingsNavigation: Bool = false,
    routes: EmbeddedWebRoutes
  ) {
    self.host = host
    self.title = title
    self.path = path
    self.routePrefix = routePrefix ?? path
    self.slotKey = slotKey
    self.forceNavigation = forceNavigation
    self.allowsSettingsNavigation = allowsSettingsNavigation
    self.routes = routes
  }

  func makeView(in context: ViewContext) -> NativeView {
    let view = EmbeddedWebPageView(frame: .zero)
    view.apply(self, in: context)
    return view
  }

  func update(_ view: NativeView, in context: ViewContext) {
    (view as? EmbeddedWebPageView)?.apply(self, in: context)
  }
}

private final class EmbeddedWebPageView: NativeSlot {
  private let watch = Watch()
  private var page: EmbeddedWebPage?
  private var context = ViewContext()
  private var attached = false
  private var unavailableKey: String?
  private weak var activeSlot: WebSPASlot?

  override init(frame: CGRect) {
    super.init(frame: frame)
    attachmentDidChange = { [weak self] isAttached in
      guard let self, attached != isAttached else { return }
      attached = isAttached
      if isAttached {
        startObserving()
      } else {
        stopObserving()
      }
    }
  }

  isolated deinit { stopObserving() }

  func apply(_ page: EmbeddedWebPage, in context: ViewContext) {
    self.page = page
    self.context = context
    if attached { refresh() }
  }

  private func startObserving() {
    guard let page else { return }
    page.host.ensureStarted()
    watch.bind(
      { [weak self] in self?.page?.host.availability ?? .idle },
      update: { [weak self] _ in self?.refresh() }
    )
  }

  private func stopObserving() {
    watch.cancel()
    releaseActiveSlot()
  }

  private func releaseActiveSlot() {
    guard let page, activeSlot != nil else { return }
    if content === activeSlot?.webView { content = nil }
    page.host.releaseSlot(for: ObjectIdentifier(self))
    activeSlot = nil
  }

  private func refresh() {
    guard attached, let page else { return }
    page.host.ensureStarted()
    switch page.host.availability {
    case .idle, .starting:
      releaseActiveSlot()
      unavailableKey = nil
      if !(content is LoadingCaptionView) {
        content = LoadingCaptionView(title: "Loading…")
      }
    case .ready:
      unavailableKey = nil
      if let slot = page.host.acquireSlot(
        for: ObjectIdentifier(self),
        slotKey: page.slotKey,
        path: page.path,
        routePrefix: page.routePrefix,
        forceNavigation: page.forceNavigation,
        allowsSettingsNavigation: page.allowsSettingsNavigation,
        routes: page.routes,
        context: context
      ) {
        activeSlot = slot
        if content !== slot.webView {
          slot.webView.removeFromSuperview()
          content = slot.webView
        }
        slot.syncAppearance(EmbeddedWebPagesHost.currentAppearance(in: context))
      }
    case .unavailable:
      releaseActiveSlot()
      let canRetry = page.host.canRetry
      let key = "\(page.title)|\(canRetry)"
      guard unavailableKey != key else { return }
      unavailableKey = key
      let message =
        canRetry
        ? "Could not load the embedded web view from this server."
        : "Connect to an Omnigent server to open this page."
      var views: [NativeView] = [
        contentCaption("\(page.title) Unavailable", symbol: "globe", in: context),
        context.formDetail(message),
      ]
      if canRetry {
        views.append(
          ContentAction("Retry", in: context) { [weak host = page.host] in
            host?.reset()
            host?.ensureStarted()
          })
      }
      content = NativeStack.centered(spacing: 8, insets: .init(16), views: views)
    }
  }
}

/// Auto-sized, non-scrolling web view rendering the Agent Factory ideas below the native composer.
final class EmbeddedNewSessionIdeasView: NativeLayoutView {
  private let host: EmbeddedWebPagesHost
  private let watch = Watch()
  private var context = ViewContext()
  private var attached = false
  private var measuredHeight: CGFloat = 0
  private(set) var isAvailable = false
  private weak var activeSlot: WebSPASlot?
  private var chosenTitle: String?
  var onStateChange: (@MainActor (Bool) -> Void)?
  var onChooseIdea: (@MainActor (String, String) -> Void)?

  init(host: EmbeddedWebPagesHost, in context: ViewContext) {
    self.host = host
    self.context = context
    super.init(frame: .zero)
    #if os(macOS)
      wantsLayer = true
      layer?.masksToBounds = true
    #else
      clipsToBounds = true
    #endif
    attachmentDidChange = { [weak self] isAttached in
      guard let self, attached != isAttached else { return }
      attached = isAttached
      if isAttached { startObserving() } else { stopObserving() }
    }
  }

  isolated deinit { stopObserving() }

  func update(in context: ViewContext) {
    self.context = context
    guard attached else { return }
    if let slot = activeSlot, case .ready = host.availability {
      slot.syncAppearance(EmbeddedWebPagesHost.currentAppearance(in: context))
      return
    }
    refresh()
  }

  func setChosenIdea(_ title: String?) {
    chosenTitle = title
    activeSlot?.setChosenIdea(title)
  }

  private func startObserving() {
    host.ensureStarted()
    watch.bind(
      { [weak self] in self?.host.availability ?? .idle },
      update: { [weak self] _ in self?.refresh() }
    )
  }

  private func stopObserving() {
    watch.cancel()
    releaseActiveSlot()
  }

  private func releaseActiveSlot() {
    guard activeSlot != nil else { return }
    activeSlot?.webView.removeFromSuperview()
    host.releaseSlot(for: ObjectIdentifier(self))
    activeSlot = nil
  }

  private func refresh() {
    guard attached else { return }
    host.ensureStarted()
    guard case .ready = host.availability else {
      releaseActiveSlot()
      applySize(height: 0, available: false)
      return
    }
    var routes = EmbeddedWebRoutes(
      openDestination: { _ in },
      syncDestination: { _ in },
      syncProjectByName: { _ in },
      openLinkedSession: { _ in },
      openLinkedFile: { _, _, _ in },
      openLinkedMessage: { _, _ in },
      openSettings: { _ in },
      openApproval: { _ in },
      openExternalURL: { [context] url in context.openURL(url) },
      openNewSession: { _ in }
    )
    routes.onEmbeddedHeight = { [weak self] height, available in
      self?.applySize(height: height, available: available)
    }
    routes.onChooseIdea = { [weak self] title, prompt in
      self?.chosenTitle = title
      self?.onChooseIdea?(title, prompt)
    }
    guard
      let slot = host.acquireSlot(
        for: ObjectIdentifier(self),
        slotKey: "new-session-ideas",
        path: "/embed/new-session-ideas",
        routePrefix: "/embed/new-session-ideas",
        forceNavigation: false,
        allowsSettingsNavigation: false,
        nonScrolling: true,
        routes: routes,
        context: context
      )
    else { return }
    activeSlot = slot
    if slot.webView.parentView !== self {
      slot.webView.removeFromSuperview()
      addSubview(slot.webView)
    }
    slot.setChosenIdea(chosenTitle)
    slot.syncAppearance(EmbeddedWebPagesHost.currentAppearance(in: context))
    if let cached = slot.lastEmbeddedHeight {
      applySize(height: cached.height, available: cached.available)
    }
    requestLayout()
  }

  private func applySize(height: CGFloat, available: Bool) {
    let nextHeight = available ? max(0, ceil(height)) : 0
    let availabilityChanged = isAvailable != available
    let heightChanged = measuredHeight != nextHeight
    isAvailable = available
    measuredHeight = nextHeight
    if availabilityChanged { onStateChange?(available) }
    if availabilityChanged || heightChanged { invalidateMeasurement() }
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: limit.width ?? 768, height: isAvailable ? measuredHeight : 0)
  }

  override func arrange(in rect: CGRect) {
    // Keep at least 1pt height while probing so WebKit still lays out and reports DOM height.
    activeSlot?.webView.place(
      x: 0, y: 0, width: max(1, rect.width), height: max(1, rect.height))
  }
}

#if os(macOS)
  private final class InlineNonScrollingWebView: WKWebView {
    override func scrollWheel(with event: NSEvent) {
      unsafe nextResponder?.scrollWheel(with: event)
    }
  }
#endif

struct WebAppearanceSnapshot: Equatable {
  let mode: String
  let isDark: Bool
  let isDesktopApp: Bool
  let palette: String?
  let customTheme: String?
  let systemAccentHex: String?
  let uiFontSizePx: Int?
  let uiFontFamily: String?
  let codeFontSizePx: Int?
  let codeFontFamily: String?
  let codeFontWeight: Int?

  func jsonLiteral() -> String {
    var dict: [String: Any] = [
      "mode": mode,
      "isDark": isDark,
      "isDesktopApp": isDesktopApp,
    ]
    dict["palette"] = palette ?? NSNull()
    dict["customTheme"] = customTheme ?? NSNull()
    dict["systemAccentHex"] = systemAccentHex ?? NSNull()
    dict["uiFontSizePx"] = uiFontSizePx ?? NSNull()
    dict["uiFontFamily"] = uiFontFamily ?? NSNull()
    dict["codeFontSizePx"] = codeFontSizePx ?? NSNull()
    dict["codeFontFamily"] = codeFontFamily ?? NSNull()
    dict["codeFontWeight"] = codeFontWeight ?? NSNull()
    guard let data = try? JSONSerialization.data(withJSONObject: dict),
      let json = String(data: data, encoding: .utf8)
    else { return "{}" }
    return json
  }
}

private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
  weak var target: (any WKScriptMessageHandler)?
  init(_ target: any WKScriptMessageHandler) { self.target = target }
  func userContentController(
    _ userContentController: WKUserContentController,
    didReceive message: WKScriptMessage
  ) {
    target?.userContentController(userContentController, didReceive: message)
  }
}

private final class WebSPASlot: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
  private static let handlerName = "omnigentHost"
  private static let archivedRetentionDaysKey = "omnigent:archived-retention-days"
  private static let maxTerminationRetries = 2
  private static let terminationWindow: Duration = .seconds(30)

  var owner: ObjectIdentifier?
  var slotKey: String?
  let nonScrolling: Bool
  let webView: WKWebView
  private weak var host: EmbeddedWebPagesHost?
  private let bridge: LocalWebAppBridge
  private let mountPath: String
  private let publicBaseURL: String?
  private var allowsSettingsNavigation: Bool
  private var routes: EmbeddedWebRoutes
  private var currentPath: String
  private var hasFinishedInitialLoad = false
  private var loadedOrigin: URL?
  private var hasRetriedProvisionalFailure = false
  private var terminationTimestamps: [ContinuousClock.Instant] = []
  private var recoveryTask: Task<Void, Never>?
  private var pendingChosenIdea: String?
  private var appliedChosenIdea: String??
  fileprivate var lastEmbeddedHeight: (height: CGFloat, available: Bool)?
  private(set) var lastAppearance: WebAppearanceSnapshot

  init(
    owner: ObjectIdentifier,
    slotKey: String?,
    host: EmbeddedWebPagesHost,
    bridge: LocalWebAppBridge,
    dataStore: WKWebsiteDataStore,
    mountPath: String,
    publicBaseURL: String?,
    initialPath: String,
    allowsSettingsNavigation: Bool,
    nonScrolling: Bool = false,
    routes: EmbeddedWebRoutes,
    appearance: WebAppearanceSnapshot
  ) {
    self.owner = owner
    self.slotKey = slotKey
    self.nonScrolling = nonScrolling
    self.host = host
    self.bridge = bridge
    self.mountPath = mountPath
    self.publicBaseURL = publicBaseURL
    self.allowsSettingsNavigation = allowsSettingsNavigation
    self.routes = routes
    self.currentPath = initialPath
    self.lastAppearance = appearance

    let config = WKWebViewConfiguration()
    config.websiteDataStore = dataStore
    config.defaultWebpagePreferences.allowsContentJavaScript = true
    let controller = WKUserContentController()
    controller.addUserScript(
      WKUserScript(
        source: Self.bootstrapScript(
          appearance: appearance, publicBaseURL: publicBaseURL,
          allowsSettingsNavigation: allowsSettingsNavigation,
          archivedRetentionDays: UserDefaults.standard.string(
            forKey: Self.archivedRetentionDaysKey)),
        injectionTime: .atDocumentStart,
        forMainFrameOnly: true
      )
    )
    config.userContentController = controller
    #if os(macOS)
      webView =
        nonScrolling
        ? InlineNonScrollingWebView(frame: .zero, configuration: config)
        : WKWebView(frame: .zero, configuration: config)
    #else
      webView = WKWebView(frame: .zero, configuration: config)
    #endif
    super.init()

    controller.add(WeakScriptMessageHandler(self), name: Self.handlerName)
    webView.navigationDelegate = self
    webView.uiDelegate = self
    configurePlatformWebView()
    applyNativeAppearance(appearance)
    loadBootstrap(nextPath: initialPath)
  }

  private func configurePlatformWebView() {
    #if os(macOS)
      webView.setValue(false, forKey: "drawsBackground")
    #else
      webView.isOpaque = false
      webView.backgroundColor = .clear
      webView.scrollView.backgroundColor = .clear
      if nonScrolling { webView.scrollView.isScrollEnabled = false }
    #endif
  }

  func setChosenIdea(_ title: String?) {
    pendingChosenIdea = title
    guard hasFinishedInitialLoad else { return }
    if case .some(let applied) = appliedChosenIdea, applied == title { return }
    appliedChosenIdea = .some(title)
    let literal = title.flatMap(Self.jsonString) ?? "null"
    webView.evaluateJavaScript(
      "window.__omnigentSetChosenIdea && window.__omnigentSetChosenIdea(\(literal));",
      completionHandler: nil)
  }

  private func applyNativeAppearance(_ appearance: WebAppearanceSnapshot) {
    #if os(macOS)
      switch appearance.mode {
      case "dark": webView.appearance = NSAppearance(named: .darkAqua)
      case "light": webView.appearance = NSAppearance(named: .aqua)
      default: webView.appearance = nil
      }
    #else
      switch appearance.mode {
      case "dark": webView.overrideUserInterfaceStyle = .dark
      case "light": webView.overrideUserInterfaceStyle = .light
      default: webView.overrideUserInterfaceStyle = .unspecified
      }
    #endif
  }

  func detachOwner() {
    owner = nil
    recoveryTask?.cancel()
    recoveryTask = nil
    webView.removeFromSuperview()
  }

  func teardown() {
    owner = nil
    recoveryTask?.cancel()
    recoveryTask = nil
    webView.stopLoading()
    webView.navigationDelegate = nil
    webView.uiDelegate = nil
    webView.configuration.userContentController.removeScriptMessageHandler(forName: Self.handlerName)
    webView.removeFromSuperview()
  }

  isolated deinit {
    recoveryTask?.cancel()
  }

  func rebootstrapAfterBridgeRestart() {
    recoveryTask?.cancel()
    recoveryTask = nil
    hasRetriedProvisionalFailure = false
    appliedChosenIdea = nil
    loadBootstrap(nextPath: currentPath)
  }

  func update(
    path: String,
    routePrefix: String,
    forceNavigation: Bool,
    allowsSettingsNavigation: Bool,
    routes: EmbeddedWebRoutes,
    appearance: WebAppearanceSnapshot
  ) {
    self.routes = routes
    if self.allowsSettingsNavigation != allowsSettingsNavigation {
      self.allowsSettingsNavigation = allowsSettingsNavigation
      if hasFinishedInitialLoad {
        webView.evaluateJavaScript(
          "window.__omnigentSetAllowsSettings && window.__omnigentSetAllowsSettings(\(allowsSettingsNavigation ? "true" : "false"));",
          completionHandler: nil)
      }
    }
    syncAppearance(appearance)
    if !forceNavigation && Self.isWithinPrefix(currentPath, prefix: routePrefix) {
      return
    }
    guard path != currentPath else { return }
    currentPath = path
    hasRetriedProvisionalFailure = false
    if hasFinishedInitialLoad {
      navigateInSPA(to: path)
    } else {
      loadBootstrap(nextPath: path)
    }
  }

  private static func isWithinPrefix(_ current: String, prefix: String) -> Bool {
    current == prefix || current.hasPrefix("\(prefix)/") || current.hasPrefix("\(prefix)?")
  }

  func syncAppearance(_ appearance: WebAppearanceSnapshot) {
    guard appearance != lastAppearance else { return }
    let previous = lastAppearance
    lastAppearance = appearance
    applyNativeAppearance(appearance)
    guard hasFinishedInitialLoad else { return }
    let js = "window.__omnigentSyncAppearance && window.__omnigentSyncAppearance(\(appearance.jsonLiteral()));"
    let needsCustomThemeReload =
      appearance.palette == "\"custom\""
      && (previous.customTheme != appearance.customTheme || previous.palette != appearance.palette)
    webView.evaluateJavaScript(js) { [weak self] _, _ in
      if needsCustomThemeReload {
        self?.webView.reload()
      }
    }
  }

  private func loadBootstrap(nextPath: String) {
    hasFinishedInitialLoad = false
    loadedOrigin = bridge.originURL
    guard let url = bridge.bootstrapURL(nextPath: nextPath) else {
      if owner != nil { host?.ensureBridgeAlive() }
      return
    }
    webView.load(URLRequest(url: url))
  }

  private func navigateInSPA(to path: String) {
    guard let literal = Self.jsonString(path) else { return }
    let js = "window.__omnigentNavigate && window.__omnigentNavigate(\(literal));"
    webView.evaluateJavaScript(js) { [weak self] _, error in
      if error != nil, let self {
        self.loadBootstrap(nextPath: path)
      }
    }
  }

  // MARK: - WKScriptMessageHandler

  func userContentController(
    _ userContentController: WKUserContentController,
    didReceive message: WKScriptMessage
  ) {
    guard message.name == Self.handlerName,
      let payload = message.body as? [String: Any],
      let kind = payload["type"] as? String
    else { return }

    switch kind {
    case "openNative":
      guard let rawPath = payload["path"] as? String else { return }
      routeToNative(stripMount(from: rawPath))
    case "syncRoute":
      guard let rawPath = payload["path"] as? String else { return }
      let stripped = stripMount(from: rawPath)
      currentPath = rawPath
      if allowsSettingsNavigation, let section = settingsSectionForWebPath(stripped) {
        routes.syncSettingsSection?(section)
      } else if let projectName = projectNameForWebPath(stripped) {
        routes.syncProjectByName(projectName)
      } else if let dest = destinationForWebPath(stripped) {
        routes.syncDestination(dest)
      }
    case "settingsPref":
      guard let key = payload["key"] as? String, key == Self.archivedRetentionDaysKey else {
        return
      }
      if let value = payload["value"] as? String, !value.isEmpty {
        UserDefaults.standard.set(value, forKey: key)
      } else {
        UserDefaults.standard.removeObject(forKey: key)
      }
    case "openWorkspaceTab":
      guard let sessionID = payload["sessionId"] as? String,
        let tabKind = payload["kind"] as? String
      else { return }
      let lineNumber: Int? = (payload["line"] as? NSNumber)?.intValue
      routes.openWorkspaceTab?(
        EmbeddedWorkspaceTabRequest(
          sessionID: sessionID,
          kind: tabKind,
          path: payload["path"] as? String,
          line: lineNumber,
          comment: payload["comment"] as? String,
          url: payload["url"] as? String,
          commit: payload["commit"] as? String,
          query: payload["query"] as? String,
          newTab: (payload["newTab"] as? Bool) ?? false
        ))
    case "syncWorkspaceTitle":
      if let title = payload["title"] as? String, !title.isEmpty {
        routes.syncTabTitle?(title)
      }
    case "embeddedHeight":
      let height = (payload["height"] as? NSNumber)?.doubleValue ?? 0
      let available = (payload["available"] as? Bool) ?? (height > 0)
      lastEmbeddedHeight = (CGFloat(height), available)
      routes.onEmbeddedHeight?(CGFloat(height), available)
    case "chooseNewSessionIdea":
      if let title = payload["title"] as? String, let prompt = payload["prompt"] as? String {
        routes.onChooseIdea?(title, prompt)
      }
    default:
      break
    }
  }

  private func stripMount(from rawPath: String) -> String {
    guard !mountPath.isEmpty else { return rawPath }
    if rawPath == mountPath { return "/" }
    if rawPath.hasPrefix("\(mountPath)/") || rawPath.hasPrefix("\(mountPath)?") {
      let rest = String(rawPath.dropFirst(mountPath.count))
      return rest.hasPrefix("/") ? rest : "/\(rest)"
    }
    return rawPath
  }

  private func routeToNative(_ pathAndQuery: String) {
    guard let url = URL(string: "https://omnigent.local\(pathAndQuery)") else { return }
    let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
    let path = components?.path ?? "/"
    let queryItems = components?.queryItems ?? []

    if path == "/" || path == "/new" {
      let project = queryItems.first { $0.name == "project" }?.value
      routes.openNewSession(project)
      return
    }
    if let server = URL(string: "https://omnigent.local"),
      let route = OmnigentDeepLinks.DeepLinkRoute(webURL: url, server: server)
    {
      switch route {
      case .conversation(let sessionID):
        routes.openLinkedSession(sessionID)
      case .file(let sessionID, let filePath, let commentID):
        routes.openLinkedFile(filePath, commentID, sessionID)
      case .message(let sessionID, let messageID):
        routes.openLinkedMessage(sessionID, messageID)
      case .settings(let section):
        routes.openSettings(section)
      case .approval:
        routes.openApproval(route)
      case .home, .register:
        routes.openNewSession(nil)
      case .page, .automation, .workflow, .canvas, .extensionPage:
        if let dest = destinationForWebPath(pathAndQuery) {
          routes.openDestination(dest)
        }
      }
      return
    }
    if let dest = destinationForWebPath(pathAndQuery) {
      routes.openDestination(dest)
    }
  }

  private func settingsSectionForWebPath(_ pathAndQuery: String) -> String? {
    let path = pathAndQuery.split(separator: "?", maxSplits: 1).first.map(String.init) ?? pathAndQuery
    guard path.hasPrefix("/settings/") else { return nil }
    let section = String(path.dropFirst("/settings/".count)).split(separator: "/", maxSplits: 1).first
    return section.flatMap { $0.isEmpty ? nil : String($0) }
  }

  private func projectNameForWebPath(_ pathAndQuery: String) -> String? {
    let path = pathAndQuery.split(separator: "?", maxSplits: 1).first.map(String.init) ?? pathAndQuery
    guard path.hasPrefix("/projects/") else { return nil }
    let encoded = String(path.dropFirst("/projects/".count)).split(separator: "/", maxSplits: 1).first
    guard let encoded, !encoded.isEmpty else { return nil }
    return String(encoded).removingPercentEncoding ?? String(encoded)
  }

  private func destinationForWebPath(_ pathAndQuery: String) -> NavTarget? {
    let path = pathAndQuery.split(separator: "?", maxSplits: 1).first.map(String.init) ?? pathAndQuery
    if path == "/tasks" || path.hasPrefix("/tasks/") { return .automations }
    if path == "/workflows" || path.hasPrefix("/workflows/") { return .workflows }
    if path == "/inbox" || path.hasPrefix("/inbox/") { return .inbox }
    if path == "/canvas" || path.hasPrefix("/canvas/") { return .canvas }
    if path == "/usage" || path.hasPrefix("/usage/") { return .usage }
    return nil
  }

  // MARK: - WKNavigationDelegate

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) {
    hasFinishedInitialLoad = true
    hasRetriedProvisionalFailure = false
    let js = "window.__omnigentSyncAppearance && window.__omnigentSyncAppearance(\(lastAppearance.jsonLiteral()));"
    webView.evaluateJavaScript(js, completionHandler: nil)
    if let pendingChosenIdea { setChosenIdea(pendingChosenIdea) }
  }

  func webView(
    _ webView: WKWebView,
    didFailProvisionalNavigation navigation: WKNavigation?,
    withError error: any Error
  ) {
    let nsError = error as NSError
    guard !(nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled) else {
      return
    }
    guard owner != nil, !hasRetriedProvisionalFailure else { return }
    let failedURL = (nsError.userInfo[NSURLErrorFailingURLErrorKey] as? URL) ?? webView.url
    guard isBridgeOrLoopbackURL(failedURL) else { return }
    if let failedURL, let currentOrigin = bridge.originURL,
      failedURL.port != currentOrigin.port, loadedOrigin == currentOrigin
    {
      return
    }
    hasRetriedProvisionalFailure = true
    let failedOrigin = loadedOrigin
    recoveryTask?.cancel()
    recoveryTask = Task { [weak self] in
      guard let self else { return }
      let alive = await self.host?.ensureBridgeAliveAsync() ?? false
      guard !Task.isCancelled, alive, self.owner != nil else { return }
      if self.loadedOrigin == failedOrigin {
        self.loadBootstrap(nextPath: self.currentPath)
      }
    }
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    hasFinishedInitialLoad = false
    guard owner != nil else {
      host?.handleIdleSlotTerminated(self)
      return
    }
    let now = ContinuousClock.now
    terminationTimestamps.removeAll { $0.duration(to: now) > Self.terminationWindow }
    guard terminationTimestamps.count < Self.maxTerminationRetries else {
      host?.handleSlotTerminationExhausted(self)
      return
    }
    terminationTimestamps.append(now)
    let failedOrigin = loadedOrigin
    recoveryTask?.cancel()
    recoveryTask = Task { [weak self] in
      guard let self else { return }
      let alive = await self.host?.ensureBridgeAliveAsync() ?? false
      guard !Task.isCancelled, alive, self.owner != nil else { return }
      if self.loadedOrigin == failedOrigin {
        self.loadBootstrap(nextPath: self.currentPath)
      }
    }
  }

  func webView(
    _ webView: WKWebView,
    decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
  ) {
    guard let url = navigationAction.request.url else {
      decisionHandler(.allow)
      return
    }
    if isBridgeURL(url) {
      if allowsSettingsNavigation {
        let logical = stripMount(from: url.path)
        if logical == "/login" || logical.hasPrefix("/auth/logout") {
          routes.onSignOut?()
          decisionHandler(.cancel)
          return
        }
        // OAuth provider connects need real-origin cookies & redirect callback in the system browser.
        if logical.hasPrefix("/v1/connections/"), logical.hasSuffix("/connect"),
          let base = publicBaseURL, var target = URL(string: base)
        {
          let section =
            logical.contains("/mcp") || currentPath.contains("/settings/mcp")
            ? "mcp" : "integrations"
          target.append(path: "settings/\(section)")
          routes.openExternalURL(target)
          decisionHandler(.cancel)
          return
        }
      }
      decisionHandler(.allow)
      return
    }
    if navigationAction.targetFrame == nil || navigationAction.targetFrame?.isMainFrame == true {
      let scheme = url.scheme?.lowercased()
      if scheme == "http" || scheme == "https" || scheme == "mailto" {
        routes.openExternalURL(url)
        decisionHandler(.cancel)
        return
      }
    }
    decisionHandler(.allow)
  }

  // MARK: - WKUIDelegate

  func webView(
    _ webView: WKWebView,
    createWebViewWith configuration: WKWebViewConfiguration,
    for navigationAction: WKNavigationAction,
    windowFeatures: WKWindowFeatures
  ) -> WKWebView? {
    if let url = navigationAction.request.url {
      if isBridgeURL(url) {
        let target = url.path + (url.query.map { "?\($0)" } ?? "")
        routeToNative(stripMount(from: target))
      } else {
        routes.openExternalURL(url)
      }
    }
    return nil
  }

  #if os(macOS)
    private var hostWindow: NSWindow? { unsafe webView.window }

    func webView(
      _ webView: WKWebView,
      runOpenPanelWith parameters: WKOpenPanelParameters,
      initiatedByFrame frame: WKFrameInfo,
      completionHandler: @escaping @MainActor ([URL]?) -> Void
    ) {
      let panel = NSOpenPanel()
      panel.allowsMultipleSelection = parameters.allowsMultipleSelection
      panel.canChooseDirectories = parameters.allowsDirectories
      panel.canChooseFiles = true
      if let window = hostWindow {
        panel.beginSheetModal(for: window) { response in
          completionHandler(response == .OK ? panel.urls : nil)
        }
      } else {
        completionHandler(panel.runModal() == .OK ? panel.urls : nil)
      }
    }

    private func presentAlert(
      message: String, buttons: [String] = ["OK"], accessory: NSView? = nil,
      completion: @escaping @MainActor (NSApplication.ModalResponse) -> Void
    ) {
      let alert = NSAlert()
      alert.messageText = message
      if let accessory { alert.accessoryView = accessory }
      for title in buttons { alert.addButton(withTitle: title) }
      if let window = hostWindow {
        alert.beginSheetModal(for: window) { completion($0) }
      } else {
        completion(alert.runModal())
      }
    }

    func webView(
      _ webView: WKWebView,
      runJavaScriptAlertPanelWithMessage message: String,
      initiatedByFrame frame: WKFrameInfo,
      completionHandler: @escaping @MainActor () -> Void
    ) {
      presentAlert(message: message) { _ in completionHandler() }
    }

    func webView(
      _ webView: WKWebView,
      runJavaScriptConfirmPanelWithMessage message: String,
      initiatedByFrame frame: WKFrameInfo,
      completionHandler: @escaping @MainActor (Bool) -> Void
    ) {
      presentAlert(message: message, buttons: ["OK", "Cancel"]) {
        completionHandler($0 == .alertFirstButtonReturn)
      }
    }

    func webView(
      _ webView: WKWebView,
      runJavaScriptTextInputPanelWithPrompt prompt: String,
      defaultText: String?,
      initiatedByFrame frame: WKFrameInfo,
      completionHandler: @escaping @MainActor (String?) -> Void
    ) {
      let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
      field.stringValue = defaultText ?? ""
      presentAlert(message: prompt, buttons: ["OK", "Cancel"], accessory: field) {
        completionHandler($0 == .alertFirstButtonReturn ? field.stringValue : nil)
      }
    }
  #else
    /// Guarantees WebKit's JavaScript panel completion handler runs exactly once, even if dismissed externally.
    private final class OnceCompletion<Value> {
      private var handler: (@MainActor (Value) -> Void)?
      private let fallback: Value

      init(fallback: Value, _ handler: @escaping @MainActor (Value) -> Void) {
        self.fallback = fallback
        self.handler = handler
      }

      isolated deinit {
        if let handler {
          self.handler = nil
          handler(fallback)
        }
      }

      func call(_ value: Value) {
        guard let handler else { return }
        self.handler = nil
        handler(value)
      }
    }

    private func readyAlertPresenter() -> UIViewController? {
      guard webView.window != nil,
        var current = webView.containingController ?? webView.window?.rootViewController
      else { return nil }
      while let presented = current.presentedViewController, presented !== current {
        if presented.isBeingDismissed { return nil }
        current = presented
      }
      guard current.presentedViewController == nil,
        !current.isBeingDismissed,
        !current.isBeingPresented,
        current.viewIfLoaded?.window != nil
      else { return nil }
      return current
    }

    func webView(
      _ webView: WKWebView,
      runJavaScriptAlertPanelWithMessage message: String,
      initiatedByFrame frame: WKFrameInfo,
      completionHandler: @escaping @MainActor () -> Void
    ) {
      let completion = OnceCompletion<Void>(fallback: (), completionHandler)
      guard let presenter = readyAlertPresenter() else {
        completion.call(())
        return
      }
      let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
      alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completion.call(()) })
      presenter.present(alert, animated: true)
      if alert.presentingViewController == nil {
        completion.call(())
      }
    }

    func webView(
      _ webView: WKWebView,
      runJavaScriptConfirmPanelWithMessage message: String,
      initiatedByFrame frame: WKFrameInfo,
      completionHandler: @escaping @MainActor (Bool) -> Void
    ) {
      let completion = OnceCompletion<Bool>(fallback: false, completionHandler)
      guard let presenter = readyAlertPresenter() else {
        completion.call(false)
        return
      }
      let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
      alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completion.call(false) })
      alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completion.call(true) })
      presenter.present(alert, animated: true)
      if alert.presentingViewController == nil {
        completion.call(false)
      }
    }

    func webView(
      _ webView: WKWebView,
      runJavaScriptTextInputPanelWithPrompt prompt: String,
      defaultText: String?,
      initiatedByFrame frame: WKFrameInfo,
      completionHandler: @escaping @MainActor (String?) -> Void
    ) {
      let completion = OnceCompletion<String?>(fallback: nil, completionHandler)
      guard let presenter = readyAlertPresenter() else {
        completion.call(nil)
        return
      }
      let alert = UIAlertController(title: nil, message: prompt, preferredStyle: .alert)
      alert.addTextField { $0.text = defaultText }
      alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completion.call(nil) })
      alert.addAction(
        UIAlertAction(title: "OK", style: .default) { [weak alert] _ in
          completion.call(alert?.textFields?.first?.text ?? "")
        })
      presenter.present(alert, animated: true)
      if alert.presentingViewController == nil {
        completion.call(nil)
      }
    }
  #endif

  private func isBridgeURL(_ url: URL) -> Bool {
    guard let origin = bridge.originURL else { return false }
    return url.scheme?.lowercased() == origin.scheme?.lowercased()
      && url.host?.lowercased() == origin.host?.lowercased()
      && url.port == origin.port
  }

  private func isBridgeOrLoopbackURL(_ url: URL?) -> Bool {
    guard let url else { return false }
    if isBridgeURL(url) { return true }
    if let loadedOrigin,
      url.scheme?.lowercased() == loadedOrigin.scheme?.lowercased(),
      url.host?.lowercased() == loadedOrigin.host?.lowercased(),
      url.port == loadedOrigin.port
    {
      return true
    }
    return url.scheme?.lowercased() == "http" && url.host?.lowercased() == "127.0.0.1"
  }

  private static func jsonString(_ value: String) -> String? {
    guard let data = try? JSONSerialization.data(withJSONObject: [value]),
      let wrapped = String(data: data, encoding: .utf8),
      wrapped.count >= 2
    else { return nil }
    return String(wrapped.dropFirst().dropLast())
  }

  private static func bootstrapScript(
    appearance: WebAppearanceSnapshot, publicBaseURL: String?, allowsSettingsNavigation: Bool,
    archivedRetentionDays: String?
  ) -> String {
    let css = """
      aside.conversations-sidebar,
      [data-testid="sidebar-scrim"],
      .chat-header-sidebar-toggle,
      .electron-sidebar-header-actions {
        display: none !important;
      }
      header.chat-header:not(:has(h1, input, button:not(.chat-header-sidebar-toggle))) {
        display: none !important;
      }
      [data-main-view]:has(> header.chat-header:not(:has(h1, input, button:not(.chat-header-sidebar-toggle)))) {
        --omnigent-header-height: 0px !important;
      }
      """
    let cssLiteral = jsonString(css) ?? "\"\""
    let appearanceLiteral = appearance.jsonLiteral()
    let publicBaseLiteral = publicBaseURL.flatMap(jsonString) ?? "null"
    let allowsSettingsLiteral = allowsSettingsNavigation ? "true" : "false"
    let retentionLiteral = archivedRetentionDays.flatMap(jsonString) ?? "null"
    let retentionKeyLiteral =
      jsonString(Self.archivedRetentionDaysKey) ?? "\"omnigent:archived-retention-days\""
    return """
      (() => {
        if (window.__omnigentNativeBridgeInstalled) return;
        window.__omnigentNativeBridgeInstalled = true;
        window.__OMNIGENT_PUBLIC_BASE_URL__ = \(publicBaseLiteral);
        window.__omnigentAllowsSettings = \(allowsSettingsLiteral);
        window.__omnigentSetAllowsSettings = function(v) { window.__omnigentAllowsSettings = !!v; };

        const syncedPrefKey = \(retentionKeyLiteral);
        try {
          const initialRetention = \(retentionLiteral);
          if (initialRetention !== null) localStorage.setItem(syncedPrefKey, initialRetention);
          const origSetItem = Storage.prototype.setItem;
          const origRemoveItem = Storage.prototype.removeItem;
          Storage.prototype.setItem = function(key, value) {
            origSetItem.call(this, key, value);
            if (this === window.localStorage && key === syncedPrefKey) {
              try { window.webkit?.messageHandlers?.\(handlerName)?.postMessage({ type: "settingsPref", key, value: String(value) }); } catch (_) {}
            }
          };
          Storage.prototype.removeItem = function(key) {
            origRemoveItem.call(this, key);
            if (this === window.localStorage && key === syncedPrefKey) {
              try { window.webkit?.messageHandlers?.\(handlerName)?.postMessage({ type: "settingsPref", key, value: null }); } catch (_) {}
            }
          };
        } catch (_) {}

        function setStorage(key, value) {
          try {
            if (value === null || value === undefined) localStorage.removeItem(key);
            else localStorage.setItem(key, String(value));
          } catch (_) {}
        }

        function setJSONStorage(key, value) {
          if (value === null || value === undefined || value === "") setStorage(key, null);
          else setStorage(key, JSON.stringify(value));
        }

        function applyAppearance(cfg) {
          if (!cfg) return;
          setStorage("web-theme", cfg.mode);
          setStorage("omnigent:ui-theme-palette", cfg.palette);
          setStorage("omnigent:custom-theme", cfg.customTheme);
          setJSONStorage("omnigent:ui-font-size", cfg.uiFontSizePx);
          setJSONStorage("omnigent:ui-font-family", cfg.uiFontFamily);
          setJSONStorage("omnigent:code-font-size", cfg.codeFontSizePx);
          setJSONStorage("omnigent:code-font-family", cfg.codeFontFamily);
          setJSONStorage("omnigent:code-font-weight", cfg.codeFontWeight);

          const root = document.documentElement;
          if (root) {
            if (cfg.isDesktopApp) root.setAttribute("data-desktop-app", "");
            else root.removeAttribute("data-desktop-app");

            root.classList.toggle("dark", !!cfg.isDark);
            root.style.colorScheme = cfg.isDark ? "dark" : "light";

            let palette = null;
            try { palette = cfg.palette ? JSON.parse(cfg.palette) : null; } catch (_) {}
            if (palette && palette !== "omni") root.setAttribute("data-theme", palette);
            else root.removeAttribute("data-theme");

            if (typeof cfg.uiFontSizePx === "number") {
              root.style.setProperty("--desktop-ui-font-size", cfg.uiFontSizePx + "px");
            } else {
              root.style.removeProperty("--desktop-ui-font-size");
            }

            if (typeof cfg.uiFontFamily === "string" && cfg.uiFontFamily.length > 0) {
              const safe = cfg.uiFontFamily.replace(/[;{}]/g, "").trim();
              if (safe) root.style.setProperty("--ui-font-family", '"' + safe.replace(/"/g, '\\"') + '", var(--font-sans)');
              else root.style.removeProperty("--ui-font-family");
            } else {
              root.style.removeProperty("--ui-font-family");
            }

            const accentVars = ["--primary", "--ring", "--link", "--brand-accent", "--sidebar-primary", "--sidebar-ring"];
            if (typeof cfg.systemAccentHex === "string" && /^#[0-9a-f]{6}$/i.test(cfg.systemAccentHex)) {
              for (const name of accentVars) root.style.setProperty(name, cfg.systemAccentHex);
            } else {
              for (const name of accentVars) root.style.removeProperty(name);
            }
          }
          try {
            window.dispatchEvent(new StorageEvent("storage", { key: "web-theme", newValue: cfg.mode }));
          } catch (_) {}
        }

        applyAppearance(\(appearanceLiteral));
        window.__omnigentSyncAppearance = applyAppearance;

        function installChromeCSS() {
          if (document.querySelector('style[data-omnigent-native-embed]')) return;
          const style = document.createElement("style");
          style.dataset.omnigentNativeEmbed = "true";
          style.textContent = \(cssLiteral);
          (document.head || document.documentElement).appendChild(style);
        }
        if (document.documentElement) installChromeCSS();
        else document.addEventListener("DOMContentLoaded", installChromeCSS, { once: true });

        function stripBase(pathname) {
          const base = typeof window.__OMNIGENT_BASE_PATH__ === "string"
            ? window.__OMNIGENT_BASE_PATH__.replace(/\\/+$/, "") : "";
          if (!base) return pathname;
          if (pathname === base) return "/";
          if (pathname.startsWith(base + "/")) return pathname.slice(base.length);
          return pathname;
        }

        function isNativeOwnedPath(logicalPath) {
          if (logicalPath === "/"
            || logicalPath === "/new"
            || logicalPath.startsWith("/c/")
            || logicalPath.startsWith("/approve/")) {
            return true;
          }
          if (logicalPath === "/settings" || logicalPath.startsWith("/settings/")) {
            return !window.__omnigentAllowsSettings;
          }
          return false;
        }

        function postHost(type, path) {
          try {
            window.webkit?.messageHandlers?.\(handlerName)?.postMessage({ type, path });
          } catch (_) {}
        }

        let fromHost = false;
        const origPushState = history.pushState.bind(history);
        const origReplaceState = history.replaceState.bind(history);

        window.__omnigentNavigate = function(targetPath) {
          const current = window.location.pathname + window.location.search;
          if (current === targetPath) return;
          fromHost = true;
          try {
            origPushState({}, "", targetPath);
            window.dispatchEvent(new PopStateEvent("popstate"));
          } finally {
            fromHost = false;
          }
        };

        function interceptHistory(original) {
          return function(state, unused, url) {
            if (!fromHost && typeof url === "string" && url.length > 0) {
              try {
                const resolved = new URL(url, window.location.href);
                if (resolved.origin === window.location.origin) {
                  const full = resolved.pathname + resolved.search;
                  const logical = stripBase(resolved.pathname);
                  if (isNativeOwnedPath(logical)) {
                    postHost("openNative", full);
                    return;
                  }
                  const res = original(state, unused, url);
                  postHost("syncRoute", full);
                  return res;
                }
              } catch (_) {}
            }
            return original(state, unused, url);
          };
        }
        history.pushState = interceptHistory(origPushState);
        history.replaceState = interceptHistory(origReplaceState);

        document.addEventListener("click", (event) => {
          if (event.defaultPrevented || event.button !== 0) return;
          const anchor = event.target instanceof Element ? event.target.closest("a[href]") : null;
          if (!anchor) return;
          const href = anchor.getAttribute("href");
          if (!href || href.startsWith("#")) return;
          let resolved;
          try { resolved = new URL(href, window.location.href); } catch (_) { return; }
          if (resolved.origin !== window.location.origin) return;
          const logical = stripBase(resolved.pathname);
          if (isNativeOwnedPath(logical)) {
            event.preventDefault();
            event.stopPropagation();
            postHost("openNative", resolved.pathname + resolved.search);
          }
        }, true);
      })();
      """
  }
}
