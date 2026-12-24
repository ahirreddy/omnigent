internal import AppKit
internal import Darwin
public import Foundation
internal import OWLProtocol
public import Observation
internal import os

/// The OWL client's connection to one web host process: launches it asynchronously, performs
/// the versioned handshake, supervises it with a watchdog, and restarts it on request. Owns every
/// `Profile` and `WebView` and re-creates them in a restarted host.
@Observable
public final class Session {
  /// Start-up settings.
  public let configuration: SessionConfiguration
  /// Current lifecycle state.
  public internal(set) var state: SessionState = .idle
  /// The most recent non-fatal channel or protocol problem (unknown messages, rejected senders).
  public internal(set) var lastProtocolError: WebLayerError?
  /// Every download any view in this session started.
  public let downloads = WebDownloadList()
  /// The most recent freeze diagnostics, oldest first, as they were written to the log: the
  /// client's own lines and the host's (`from=host`). See DESIGN.md, "Freeze diagnostics".
  @ObservationIgnored public internal(set) var freezeLines: [String] = []
  /// Unpacked extension folders each host launch loads, starting as the configuration's. A
  /// change takes effect at the next launch, e.g. `restart()`.
  @ObservationIgnored public var extensionDirectories: [URL]
  /// Whether agents may reach browser extensions (their pages, frames and content-script
  /// worlds) through the DevTools gate. Off by default; see `DevToolsMultiplexer`.
  @ObservationIgnored public var agentsMayUseExtensions = false {
    didSet { devTools?.multiplexer.setAllowsExtensions(agentsMayUseExtensions) }
  }

  @ObservationIgnored var process: HostProcess?
  @ObservationIgnored var channel: HostChannel?
  /// The running host's DevTools pipe and gate, when `configuration.agentDevTools` is on.
  @ObservationIgnored var devTools: DevToolsBridge?
  @ObservationIgnored var generation = 0
  @ObservationIgnored var token = ""
  @ObservationIgnored var requestedMode = RenderMode.remoteLayer
  /// Whether this macOS has remote layers. A test answers no.
  @ObservationIgnored var remoteLayerSupported: () -> Bool = { LayerHost.isRemoteLayerSupported }
  @ObservationIgnored var launchStart = ContinuousClock.now
  @ObservationIgnored var spawnDuration = Duration.zero
  @ObservationIgnored var helloDuration: Duration?
  @ObservationIgnored var helloInfo: HelloInfo?
  /// The host's protocol minor from Hello.
  @ObservationIgnored var hostMinor: UInt64 = 0
  @ObservationIgnored var pendingFailure: WebLayerError?
  @ObservationIgnored var timers: [Timer] = []
  @ObservationIgnored var outstandingPing: (id: UInt64, sent: ContinuousClock.Instant)?
  @ObservationIgnored var nextRequestID: UInt64 = 1
  @ObservationIgnored var replies: [UInt64: (Result<WireDecoder, WebLayerError>) -> Void] =
    [:]
  @ObservationIgnored var nextObjectID: UInt64 = 1
  @ObservationIgnored var profilesByKey: [String: Profile] = [:]
  @ObservationIgnored var profiles: [UInt64: Profile] = [:]
  @ObservationIgnored var views: [UInt64: WebView] = [:]
  @ObservationIgnored var terminationObserver: (any NSObjectProtocol)?
  @ObservationIgnored var freeze = SessionFreezeState()
  /// The clock freeze diagnostics measure with, in uptime nanoseconds. A test supplies its own.
  @ObservationIgnored var uptimeNanos: () -> UInt64 = { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }
  /// CPU time a process has used; a test supplies its own.
  @ObservationIgnored var hostCPUNanos: (pid_t) -> UInt64? = Session.processCPUNanos
  /// Tests only: receives every message `post` would send, instead of the channel.
  @ObservationIgnored var outgoingTap: ((OWLMessageKind, UInt64, WireDecoder) -> Void)?

  /// Creates a session. Nothing launches until `start()`.
  public init(configuration: SessionConfiguration) {
    self.configuration = configuration
    extensionDirectories = configuration.extensionDirectories
    downloads.session = self
    terminationObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.willTerminateNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.shutdown() }
    }
  }

  /// Whether Chromium is running.
  public var isReady: Bool {
    if case .ready = state { return true }
    return false
  }

  /// Whether the running host projects browser UI (prompts, downloads, popups, IME, drag and
  /// drop): protocol 1.1 or later. Older hosts deny those requests themselves.
  public var supportsBrowserUI: Bool {
    isReady && hostMinor >= UInt64(OWL_PROTOCOL_MINOR_PROMPTS)
  }

  /// Whether the running host reports browsing state (favicons, navigation history, audible
  /// state) and takes mute and hard reload: protocol 1.2 or later.
  public var supportsBrowsing: Bool {
    isReady && hostMinor >= UInt64(OWL_PROTOCOL_MINOR_BROWSING)
  }

  /// The running host, if any.
  public var hostInfo: HostInfo? {
    if case .ready(let info) = state { return info }
    return nil
  }

  /// Launches the host and returns immediately; `state` reports progress. Restarts a failed or
  /// crashed host. Does nothing while launching or ready.
  public func start() {
    switch state {
    case .launching, .ready:
      return
    case .idle, .failed, .crashed, .stopped:
      launch()
    }
  }

  /// Kills any running host and launches a new one. Profiles and views are re-created.
  public func restart() {
    if let process {
      pendingFailure = nil
      state = .stopped
      process.kill()
    }
    tearDownConnection()
    launch()
  }

  /// Asks the host to exit, waits up to `shutdownGrace`, then kills it. Blocks the caller for at
  /// most that long; called automatically when the app terminates.
  public func shutdown() {
    guard let process else {
      state = .stopped
      return
    }
    state = .stopped
    do {
      try channel?.send(.shutdown)
    } catch {
      Logger.session.error(
        "Shutdown request failed, killing the host: \(error.localizedDescription, privacy: .public)"
      )
      process.kill()
    }
    if !process.waitForExit(timeout: configuration.shutdownGrace) {
      Logger.session.error("The host did not exit within the grace period; killing it.")
      process.kill()
      if !process.waitForExit(timeout: .seconds(1)) {
        Logger.session.error("The host \(process.pid) survived SIGKILL for 1s.")
      }
    }
    tearDownConnection()
    failReplies(.notReady)
    for view in views.values {
      view.hostBecameUnavailable(nil)
    }
  }

  /// Polls until the host is ready.
  /// - Throws: The launch failure, or `.hostTimedOut` after `timeout`.
  public func waitUntilReady(timeout: Duration = .seconds(60)) async throws(WebLayerError) {
    let deadline = ContinuousClock.now + timeout
    while try !launchFinished() {
      if ContinuousClock.now >= deadline {
        throw .hostTimedOut(phase: "start-up", seconds: Double(timeout.components.seconds))
      }
      do {
        try await Task.sleep(for: .milliseconds(20))
      } catch {
        throw .notReady
      }
    }
  }

  /// Whether the host is ready, false while it launches.
  /// - Throws: The launch failure, or `.notReady` when no launch is under way.
  private func launchFinished() throws(WebLayerError) -> Bool {
    switch state {
    case .ready: true
    case .launching: false
    case .failed(let error), .crashed(let error): throw error
    case .idle, .stopped: throw .notReady
    }
  }

  /// The profile for `identifier`, created on first use. Equal identifiers share storage.
  public func profile(identifier: String, persistence: Profile.Persistence) -> Profile {
    let key = "\(persistence == .persistent ? "p" : "e"):\(identifier)"
    if let existing = profilesByKey[key] {
      return existing
    }
    let profile = Profile(
      session: self, id: allocateID(), identifier: identifier, persistence: persistence)
    profilesByKey[key] = profile
    profiles[profile.id] = profile
    if isReady {
      createInHost(profile)
    }
    return profile
  }

  /// A fresh in-memory profile isolated from every other profile, for example for one logged-out
  /// agent run. Close it when done to free its storage.
  public func makeEphemeralProfile(label: String = "agent") -> Profile {
    profile(identifier: "\(label):\(UUID().uuidString)", persistence: .ephemeral)
  }

  // MARK: Internal API for Profile and WebView

  func allocateID() -> UInt64 {
    defer { nextObjectID += 1 }
    return nextObjectID
  }

  func post(
    _ kind: OWLMessageKind, target: UInt64, _ fields: WireEncoder = WireEncoder()
  ) throws(WebLayerError) {
    if let outgoingTap {
      outgoingTap(kind, target, try WireDecoder(fields.bytes))
      return
    }
    guard isReady, let channel else { throw .notReady }
    do throws(WebLayerError) {
      try channel.send(kind, target: target, fields)
    } catch {
      freeze.sendFailures += 1
      throw error
    }
  }

  func request(
    _ kind: OWLMessageKind, target: UInt64, _ fields: WireEncoder = WireEncoder()
  ) async throws(WebLayerError) -> WireDecoder {
    guard isReady, let channel else { throw .notReady }
    let id = nextRequestID
    nextRequestID += 1
    let result: Result<WireDecoder, WebLayerError> = await withCheckedContinuation { continuation in
      replies[id] = { continuation.resume(returning: $0) }
      do throws(WebLayerError) {
        try channel.send(kind, request: id, target: target, fields)
      } catch {
        replies.removeValue(forKey: id)?(.failure(error))
        return
      }
      let timeout = configuration.requestTimeout
      schedule(after: timeout, generation: generation) { session in
        session.replies.removeValue(forKey: id)?(
          .failure(
            .hostTimedOut(
              phase: "request \(kind.rawValue)", seconds: Double(timeout.components.seconds))))
      }
    }
    return try result.get()
  }

  func register(_ view: WebView) {
    views[view.id] = view
    if isReady {
      view.hostReady()
    }
  }

  func unregister(_ view: WebView) {
    views.removeValue(forKey: view.id)
  }

  func remove(_ profile: Profile) {
    profiles.removeValue(forKey: profile.id)
    profilesByKey = profilesByKey.filter { $0.value !== profile }
    if isReady {
      do {
        try post(.profileDestroy, target: profile.id)
      } catch {
        Logger.session.error(
          "ProfileDestroy for \(profile.id) failed: \(error.localizedDescription, privacy: .public)"
        )
      }
    }
  }

  /// Restarts the host if it failed or crashed; used by a view's Reload.
  func recover() {
    switch state {
    case .failed, .crashed, .stopped, .idle:
      launch()
    case .launching, .ready:
      break
    }
  }
}

/// What the host said about itself in Hello.
struct HelloInfo {
  let pid: pid_t
  let cefVersion: String
  let chromiumVersion: String
  let protocolVersion: String
}

/// Launch, handshake, supervision and exit handling.
extension Session {
  // MARK: Launch

  func launch() {
    generation += 1
    pendingFailure = nil
    helloDuration = nil
    helloInfo = nil
    outstandingPing = nil
    launchStart = .now
    let executable = configuration.hostExecutableURL
    guard FileManager.default.isExecutableFile(atPath: executable.path) else {
      state = .failed(.hostNotBundled(path: configuration.hostAppURL.path))
      return
    }
    do throws(WebLayerError) {
      try sweepPendingDeletions()
    } catch {
      // Leftover storage of a deleted profile is retried at the next launch.
      Logger.session.error(
        "Removing deleted profiles failed: \(error.localizedDescription, privacy: .public)")
      lastProtocolError = error
    }
    requestedMode = configuration.renderMode
    if requestedMode == .remoteLayer, !remoteLayerSupported() {
      Logger.session.error("CALayerHost is unavailable; using the IOSurface rendering path.")
      requestedMode = .ioSurface
    }
    token = Self.randomToken()
    do throws(WebLayerError) {
      try spawn(executable: executable, generation: generation)
    } catch {
      tearDownConnection()
      process?.kill()
      process = nil
      state = .failed(error)
    }
  }

  /// Registers the channel, spawns the host and arms the start-up timeouts.
  private func spawn(executable: URL, generation current: Int) throws(WebLayerError) {
    let service = "ai.omnigent.owl.\(getpid()).\(current).\(token.prefix(8))"
    let channel = try HostChannel.listen(serviceName: service)
    channel.onEvent = { [weak self] event in self?.handle(event, generation: current) }
    channel.start()
    self.channel = channel
    var arguments = [
      "--owl-service=\(service)", "--owl-token=\(token)", "--owl-parent-pid=\(getpid())",
    ]
    let pipe = try makeDevToolsPipe(arguments: &arguments)
    let process = try HostProcess(
      executable: executable, arguments: arguments,
      descriptors: pipe?.childDescriptors ?? [:])
    adoptDevToolsPipe(pipe)
    channel.expect(pid: process.pid)
    process.onExit = { [weak self] status, signaled in
      self?.hostExited(status: status, signaled: signaled, generation: current)
    }
    self.process = process
    spawnDuration = ContinuousClock.now - launchStart
    state = .launching
    Logger.session.info("Spawned host \(process.pid)")
    logFreeze("kind=client-host-spawned pid=\(process.pid) generation=\(current)")
    let handshake = configuration.handshakeTimeout
    schedule(after: handshake, generation: current) { session in
      if session.helloDuration == nil {
        session.abortLaunch(
          .hostTimedOut(phase: "the handshake", seconds: Double(handshake.components.seconds)))
      }
    }
    let ready = configuration.readyTimeout
    schedule(after: ready, generation: current) { session in
      if case .launching = session.state {
        session.abortLaunch(
          .hostTimedOut(phase: "starting Chromium", seconds: Double(ready.components.seconds)))
      }
    }
  }

  func abortLaunch(_ error: WebLayerError) {
    Logger.session.error("Host launch failed: \(error.localizedDescription, privacy: .public)")
    pendingFailure = error
    if let process {
      process.kill()
    } else {
      state = .failed(error)
    }
  }

  private static func randomToken() -> String {
    var generator = SystemRandomNumberGenerator()
    return (0..<16).map { _ in UInt8.random(in: 0...255, using: &generator).hexByte }.joined()
  }

  func schedule(
    after delay: Duration, generation: Int, repeats: Bool = false,
    _ action: @escaping @MainActor (Session) -> Void
  ) {
    let interval =
      Double(delay.components.seconds)
      + Double(delay.components.attoseconds) / 1e18
    let timer = Timer(timeInterval: interval, repeats: repeats) { [weak self] fired in
      let firedID = ObjectIdentifier(fired)
      MainActor.assumeIsolated {
        guard let self else { return }
        if !repeats {
          self.timers.removeAll { ObjectIdentifier($0) == firedID }
        }
        guard self.generation == generation else { return }
        action(self)
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    timers.append(timer)
  }

  func tearDownConnection() {
    for timer in timers {
      timer.invalidate()
    }
    timers.removeAll()
    channel?.invalidate()
    channel = nil
    process = nil
    outstandingPing = nil
    devTools?.shutDown()
    devTools = nil
  }

  // MARK: Events

  func handle(_ event: HostChannel.Event, generation: Int) {
    guard generation == self.generation else { return }
    switch event {
    case .message(let message):
      handle(message)
    case .peerDied:
      // The exit handler reports the status; this only covers a host that closed its port but
      // kept running.
      schedule(after: .seconds(2), generation: generation) { session in
        if let process = session.process, process.isRunning {
          session.pendingFailure = .channelFailed("The host closed its channel.")
          process.kill()
        }
      }
    case .failure(let error):
      Logger.session.error("Channel problem: \(error.localizedDescription, privacy: .public)")
      lastProtocolError = error
    }
  }

  func handle(_ message: IncomingMessage) {
    if message.request != 0, let reply = replies.removeValue(forKey: message.request) {
      reply(.success(message.fields))
      return
    }
    switch message.kind {
    case .hello:
      handleHello(message)
    case .ready:
      handleReady(message.fields)
    case .initFailed:
      abortLaunch(.hostInitializationFailed(message.fields.string(.reason) ?? "No reason given."))
    case .pong:
      outstandingPing = nil
    case .hostError:
      handleHostError(message)
    case .popupCreated:
      adoptPopup(message)
    case .none:
      let error = WebLayerError.channelFailed("Unknown message kind \(message.kindValue).")
      Logger.session.error("\(error.localizedDescription, privacy: .public)")
      lastProtocolError = error
    default:
      route(message)
    }
  }

  /// Hands a message to the view it targets; the host's reports about itself target none.
  private func route(_ message: IncomingMessage) {
    if let view = views[message.target] {
      view.handle(message)
    } else if message.kind == .healthReport, message.target == 0 {
      noteHostReport(message.fields, view: nil)
    } else {
      Logger.session.debug(
        "Message \(message.kindValue) for unknown view \(message.target) ignored after close.")
    }
  }

  private func handleHello(_ message: IncomingMessage) {
    guard let channel, let process else { return }
    guard let port = message.port else {
      abortLaunch(.handshakeFailed("Hello carried no host port."))
      return
    }
    do throws(WebLayerError) {
      try channel.adoptPeer(port)
    } catch {
      abortLaunch(error)
      return
    }
    let fields = message.fields
    if let rejection = validateHello(message, hostPID: process.pid) {
      do {
        try channel.send(
          .helloAck,
          WireEncoder().bool(.accepted, false).string(.reason, rejection.localizedDescription))
      } catch {
        Logger.session.error(
          "Could not send the handshake rejection: \(error.localizedDescription, privacy: .public)")
      }
      abortLaunch(rejection)
      return
    }
    helloDuration = ContinuousClock.now - launchStart
    hostMinor = fields.u64(.protocolMinor) ?? 0
    helloInfo = HelloInfo(
      pid: process.pid, cefVersion: fields.string(.cefVersion) ?? "unknown",
      chromiumVersion: fields.string(.chromiumVersion) ?? "unknown",
      protocolVersion: "\(fields.u64(.protocolMajor) ?? 0).\(fields.u64(.protocolMinor) ?? 0)")
    do throws(WebLayerError) {
      try channel.send(.helloAck, helloAck())
    } catch {
      abortLaunch(error)
    }
  }

  /// Why Hello must be rejected, or nil when it is valid.
  private func validateHello(_ message: IncomingMessage, hostPID: pid_t) -> WebLayerError? {
    let fields = message.fields
    let major = fields.u64(.protocolMajor) ?? 0
    if major != UInt64(OWL_PROTOCOL_MAJOR) || message.protocolMajor != UInt16(OWL_PROTOCOL_MAJOR) {
      return .protocolMismatch(
        host: "\(major).\(fields.u64(.protocolMinor) ?? 0)",
        client: "\(OWL_PROTOCOL_MAJOR).\(OWL_PROTOCOL_MINOR)")
    }
    if fields.string(.token) != token {
      return .handshakeFailed("The host presented the wrong token.")
    }
    if fields.u64(.hostPID) != UInt64(hostPID) {
      return .handshakeFailed("The host reported a different process ID.")
    }
    return nil
  }

  func helloAck() -> WireEncoder {
    var ack = WireEncoder()
      .bool(.accepted, true)
      .u64(.protocolMinor, UInt64(OWL_PROTOCOL_MINOR))
      .string(.rootCachePath, configuration.rootCacheURL.path)
      .u64(.remoteDebuggingPort, UInt64(max(0, configuration.remoteDebuggingPort)))
      .bool(.useMockKeychain, configuration.useMockKeychain)
      .bool(.disableSandbox, configuration.disableSandbox)
      .u64(.renderMode, requestedMode.wireValue.rawValue)
    if let locale = configuration.locale {
      ack = ack.string(.locale, locale)
    }
    if let keychain = configuration.keychainServiceName {
      ack = ack.string(.keychainService, keychain)
    }
    if let paths = extensionPathsJSON() { ack = ack.string(.extensionPaths, paths) }
    return ack
  }

  private func handleReady(_ fields: WireDecoder) {
    guard let helloInfo, let helloDuration else {
      abortLaunch(.handshakeFailed("Ready arrived before Hello."))
      return
    }
    let info = HostInfo(
      pid: helloInfo.pid, cefVersion: helloInfo.cefVersion,
      chromiumVersion: helloInfo.chromiumVersion, protocolVersion: helloInfo.protocolVersion,
      renderMode: RenderMode(wireValue: fields.u64(.renderMode) ?? 0),
      spawnDuration: spawnDuration, helloDuration: helloDuration,
      readyDuration: ContinuousClock.now - launchStart,
      hostInitMilliseconds: fields.u64(.elapsedMilliseconds) ?? 0)
    state = .ready(info)
    Logger.session.info(
      "Host \(info.pid) ready: spawn \(info.spawnDuration), hello \(info.helloDuration), ready \(info.readyDuration), mode \(info.renderMode.rawValue)"
    )
    for profile in profiles.values.sorted(by: { $0.id < $1.id }) {
      createInHost(profile)
    }
    for view in views.values.sorted(by: { $0.id < $1.id }) {
      view.hostReady()
    }
    schedule(after: configuration.pingInterval, generation: generation, repeats: true) {
      $0.watchdogTick()
    }
    // A new host: nothing measured against the old one's clock carries over.
    freeze.lastTickNanos = 0
    freeze.hostCPU = nil
    schedule(after: .seconds(1), generation: generation, repeats: true) { $0.freezeTick() }
  }

  private func createInHost(_ profile: Profile) {
    do {
      try post(
        .profileCreate, target: profile.id,
        WireEncoder()
          .string(.storageKey, profile.storageKey)
          .bool(.persistent, profile.persistence == .persistent))
    } catch {
      Logger.session.error(
        "ProfileCreate for \(profile.id) failed: \(error.localizedDescription, privacy: .public)")
      profile.lastError = error
    }
  }

  func handleHostError(_ message: IncomingMessage) {
    let error = WebLayerError.hostError(
      code: message.fields.u64(.errorCode) ?? 0,
      message: message.fields.string(.message) ?? "No message.")
    Logger.session.error(
      "Host error for \(message.target): \(error.localizedDescription, privacy: .public)")
    if message.fields.u64(.errorCode) == OWLHostErrorCode.unknownPrompt.rawValue {
      // A reply crossed the host's withdrawal of the prompt; the view's state is fine.
      lastProtocolError = error
    } else if let view = views[message.target] {
      view.handleHostError(error, code: message.fields.u64(.errorCode) ?? 0)
    } else if let profile = profiles[message.target] {
      profile.lastError = error
    } else {
      lastProtocolError = error
    }
  }

  private func watchdogTick() {
    guard isReady, let channel else { return }
    if let outstandingPing {
      let waited = ContinuousClock.now - outstandingPing.sent
      if waited > configuration.hangTimeout {
        let seconds = Double(waited.components.seconds)
        Logger.session.error("Host unresponsive for \(seconds)s; killing it.")
        pendingFailure = .hostUnresponsive(seconds: seconds)
        process?.kill()
      }
      return
    }
    let id = nextRequestID
    nextRequestID += 1
    outstandingPing = (id, .now)
    do {
      try channel.send(.ping, request: id)
    } catch {
      Logger.session.error("Ping failed: \(error.localizedDescription, privacy: .public)")
    }
  }

  func hostExited(status: Int32, signaled: Bool, generation: Int) {
    guard generation == self.generation else { return }
    let reason = signaled ? "killed by signal \(status)" : "exited"
    let error = pendingFailure ?? .hostExited(status: status, reason: reason)
    pendingFailure = nil
    logFreeze(
      "kind=client-host-exited status=\(status) signaled=\(signaled ? 1 : 0) "
        + "expected=\(state == .stopped ? 1 : 0)")
    tearDownConnection()
    switch state {
    case .stopped:
      Logger.session.info("Host \(reason) after shutdown (status \(status)).")
      return
    case .launching, .idle, .failed:
      state = .failed(error)
    case .ready, .crashed:
      state = .crashed(error)
    }
    Logger.session.error(
      "Host \(reason) unexpectedly (status \(status)): \(error.localizedDescription, privacy: .public)"
    )
    failReplies(error)
    for view in views.values {
      view.hostBecameUnavailable(error)
    }
  }

  func failReplies(_ error: WebLayerError) {
    let pending = replies
    replies.removeAll()
    for reply in pending.values {
      reply(.failure(error))
    }
  }
  // MARK: Extensions
  // Chrome extensions (protocol 1.7). The host loads `extensionDirectories` at launch; the rest
  // of Chrome's extension UI (commands, actions) has no browser window to live in, so the app
  // drives it over DevTools. See DESIGN.md, "Extensions (protocol 1.7)".

  /// Whether the running host loads extensions: protocol 1.7 or later.
  public var supportsExtensions: Bool {
    isReady && hostMinor >= UInt64(OWL_PROTOCOL_MINOR_EXTENSIONS)
  }

  /// HelloAck's ExtensionPaths: `extensionDirectories` as a JSON list, or nil when there are
  /// none or the host predates 1.7.
  private func extensionPathsJSON() -> String? {
    let paths = extensionDirectories.map(\.path)
    guard !paths.isEmpty, hostMinor >= UInt64(OWL_PROTOCOL_MINOR_EXTENSIONS) else { return nil }
    do throws(WebLayerError) {
      return try Self.jsonString(paths, escapingSlashes: false)
    } catch {
      Logger.session.error(
        "Extension paths could not be encoded: \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }

  /// Fires an extension's keyboard command the way Chrome's shortcut does: dispatches
  /// `chrome.commands.onCommand` in the extension's service worker in `view`'s profile, starting
  /// the worker if it sleeps. Chrome passes the active tab too; it is left out, because
  /// `chrome.tabs` does not know these views.
  /// - Parameters:
  ///   - command: The command's name in the manifest.
  ///   - extensionID: The extension.
  ///   - view: A view in the profile whose copy of the extension runs it.
  /// - Throws: `.devToolsFailed` when the worker cannot be reached or the dispatch throws.
  public func dispatchExtensionCommand(_ command: String, extensionID: String, in view: WebView)
    async throws(WebLayerError)
  {
    let method = "chrome.commands.onCommand"
    guard let devTools else {
      throw .devToolsFailed(method: method, message: "This browser runs without DevTools.")
    }
    guard Self.isExtensionID(extensionID) else {
      throw .devToolsFailed(method: method, message: "\(extensionID) is not an extension ID.")
    }
    let infoJSON = try await view.callDevToolsMethod("Target.getTargetInfo")
    let info = try DevToolsJSON.object(infoJSON, method: "Target.getTargetInfo")
    guard
      let context = (info["targetInfo"] as? [String: Any])?["browserContextId"] as? String
    else {
      throw .devToolsFailed(method: method, message: "The view's profile is unknown.")
    }
    let multiplexer = devTools.multiplexer
    var worker = try await Self.workerTarget(extensionID, context: context, multiplexer)
    if worker == nil {
      try await Self.startWorker(extensionID, through: view)
      for _ in 0..<30 where worker == nil {
        try await Self.pause(.milliseconds(100))
        worker = try await Self.workerTarget(extensionID, context: context, multiplexer)
      }
    }
    guard let worker else {
      throw .devToolsFailed(
        method: method, message: "The extension's service worker did not start.")
    }
    try await Self.dispatch(command, to: worker, multiplexer)
  }

  /// Whether `id` is shaped like a Chrome extension ID: 32 letters a to p.
  public static func isExtensionID(_ id: String) -> Bool {
    id.count == 32 && id.allSatisfy { ("a"..."p").contains($0) }
  }

  private static func workerTarget(
    _ extensionID: String, context: String, _ multiplexer: DevToolsMultiplexer
  ) async throws(WebLayerError) -> String? {
    let reply = try await request(multiplexer, "Target.getTargets")
    let infos = reply["targetInfos"] as? [[String: Any]] ?? []
    let prefix = "chrome-extension://\(extensionID)/"
    return infos.first {
      $0["type"] as? String == "service_worker"
        && ($0["url"] as? String)?.hasPrefix(prefix) == true
        && $0["browserContextId"] as? String == context
    }?["targetId"] as? String
  }

  private static func startWorker(_ extensionID: String, through view: WebView)
    async throws(WebLayerError)
  {
    let scope = try jsonString(["scopeURL": "chrome-extension://\(extensionID)/"])
    _ = try await view.callDevToolsMethod("ServiceWorker.enable")
    do {
      _ = try await view.callDevToolsMethod("ServiceWorker.startWorker", paramsJSON: scope)
    } catch {
      _ = try await view.callDevToolsMethod("ServiceWorker.disable")
      throw error
    }
    _ = try await view.callDevToolsMethod("ServiceWorker.disable")
  }

  private static func dispatch(
    _ command: String, to worker: String, _ multiplexer: DevToolsMultiplexer
  ) async throws(WebLayerError) {
    let attached = try await request(
      multiplexer, "Target.attachToTarget", ["targetId": worker, "flatten": true])
    guard let session = attached["sessionId"] as? String else {
      throw .devToolsFailed(method: "Target.attachToTarget", message: "No session was attached.")
    }
    let name = try jsonString(command)
    let result: [String: Any]
    do {
      _ = try await request(multiplexer, "Runtime.runIfWaitingForDebugger", session: session)
      result = try await request(
        multiplexer, "Runtime.evaluate",
        ["expression": "chrome.commands.onCommand.dispatch(\(name)); true", "returnByValue": true],
        session: session)
    } catch {
      _ = try await request(multiplexer, "Target.detachFromTarget", ["sessionId": session])
      throw error
    }
    _ = try await request(multiplexer, "Target.detachFromTarget", ["sessionId": session])
    if let details = result["exceptionDetails"] as? [String: Any] {
      let text = (details["exception"] as? [String: Any])?["description"] as? String
      throw .devToolsFailed(
        method: "chrome.commands.onCommand", message: text ?? "The extension's listener threw.")
    }
  }

  /// One app request over the DevTools pipe; returns its `result`.
  private static func request(
    _ multiplexer: DevToolsMultiplexer, _ method: String, _ params: [String: Any] = [:],
    session: String? = nil
  ) async throws(WebLayerError) -> [String: Any] {
    let reply: [String: Any]
    do {
      reply = try await multiplexer.appRequest(method, params, session: session)
    } catch {
      throw .devToolsFailed(method: method, message: "\(error)")
    }
    if let error = reply["error"] as? [String: Any] {
      throw .devToolsFailed(
        method: method, message: error["message"] as? String ?? "Chromium refused it.")
    }
    return reply["result"] as? [String: Any] ?? [:]
  }

  private static func jsonString(_ value: some Encodable, escapingSlashes: Bool = true)
    throws(WebLayerError) -> String
  {
    let encoder = JSONEncoder()
    if !escapingSlashes { encoder.outputFormatting = [.withoutEscapingSlashes] }
    let data: Data
    do {
      data = try encoder.encode(value)
    } catch {
      throw .devToolsFailed(method: "JSON", message: error.localizedDescription)
    }
    guard let text = String(bytes: data, encoding: .utf8) else {
      throw .devToolsFailed(method: "JSON", message: "The encoder wrote invalid UTF-8.")
    }
    return text
  }

  private static func pause(_ duration: Duration) async throws(WebLayerError) {
    do {
      try await Task.sleep(for: duration)
    } catch {
      throw .devToolsFailed(method: "chrome.commands.onCommand", message: "Cancelled.")
    }
  }
  // MARK: Popups
  // Views the host creates on its own initiative (protocol 1.1).

  /// The host created a view for a page's window.open, target=_blank or modified link click.
  private func adoptPopup(_ message: IncomingMessage) {
    let fields = message.fields
    guard let openerID = fields.u64(.openerID), let opener = views[openerID],
      opener.status != .closed, views[message.target] == nil
    else {
      Logger.session.error("Popup \(message.target) has no live opener; closing it.")
      do {
        try post(.viewClose, target: message.target)
      } catch {
        lastProtocolError = error
      }
      return
    }
    let url = fields.string(.URL).flatMap(URL.init(string:))
    let popup = WebView(profile: opener.profile, id: message.target, initialURL: url)
    popup.opener = opener
    popup.status = .creating
    popup.popupPolicy = opener.popupPolicy
    popup.navigationRules = opener.navigationRules
    var requested: CGSize?
    if let width = fields.double(.width), let height = fields.double(.height) {
      requested = CGSize(width: width, height: height)
      popup.size = CGSize(width: width, height: height)
    }
    views[popup.id] = popup
    opener.didOpen(
      WebPopup(
        webView: popup, opener: opener, targetURL: url,
        disposition: WebPopupDisposition(wire: fields.u64(.disposition) ?? 0),
        userGesture: fields.bool(.userGesture), frameName: fields.string(.frameName) ?? "",
        requestedSize: requested))
  }
  // MARK: Storage
  // Removing a persistent profile's storage. The host may still write to a context it is
  // releasing, so the directory is removed now and again before the next host starts.

  /// The file listing storage keys whose directories are removed at the next launch.
  var pendingDeletionsURL: URL {
    configuration.rootCacheURL.appending(path: "pending-profile-deletions.json")
  }

  /// The directory of a persistent profile's storage.
  public func storageDirectory(forProfileIdentifier identifier: String) -> URL {
    configuration.rootCacheURL.appending(
      path: "Profile-\(Profile.storageKey(for: identifier))", directoryHint: .isDirectory)
  }

  /// The open profile for `identifier`, if any.
  public func existingProfile(identifier: String, persistence: Profile.Persistence) -> Profile? {
    profilesByKey["\(persistence == .persistent ? "p" : "e"):\(identifier)"]
  }

  /// Closes the persistent profile `identifier` (and its views) and deletes its cookies, storage
  /// and cache from disk. The host releases the profile asynchronously and may still be writing
  /// to it, so the directory is also queued and removed before the next host starts.
  /// - Returns: Whether the directory is gone now; otherwise the next launch removes it.
  /// - Throws: `.invalidArgument` when the queue of pending deletions cannot be written.
  @discardableResult
  public func deletePersistentStorage(identifier: String) throws(WebLayerError) -> Bool {
    existingProfile(identifier: identifier, persistence: .persistent)?.close()
    let key = Profile.storageKey(for: identifier)
    var pending = try readPendingDeletions()
    if !pending.contains(key) { pending.append(key) }
    try writePendingDeletions(pending)
    do {
      try removeStorageDirectory(key: key)
      return true
    } catch {
      Logger.session.info(
        "Profile \(key, privacy: .public) is still in use; removing it at the next launch: \(error.localizedDescription, privacy: .public)"
      )
      return false
    }
  }

  /// Removes directories queued by `deletePersistentStorage` while no host runs.
  func sweepPendingDeletions() throws(WebLayerError) {
    let pending = try readPendingDeletions()
    guard !pending.isEmpty else { return }
    for key in pending {
      try removeStorageDirectory(key: key)
    }
    try writePendingDeletions([])
  }

  private func removeStorageDirectory(key: String) throws(WebLayerError) {
    let directory = configuration.rootCacheURL.appending(
      path: "Profile-\(key)", directoryHint: .isDirectory)
    guard FileManager.default.fileExists(atPath: directory.path) else { return }
    do {
      try FileManager.default.removeItem(at: directory)
    } catch {
      throw .invalidArgument(
        "Could not delete \(directory.path): \(error.localizedDescription)")
    }
  }

  private func readPendingDeletions() throws(WebLayerError) -> [String] {
    guard FileManager.default.fileExists(atPath: pendingDeletionsURL.path) else { return [] }
    do {
      return try JSONDecoder().decode([String].self, from: Data(contentsOf: pendingDeletionsURL))
    } catch {
      throw .invalidArgument(
        "Could not read \(pendingDeletionsURL.path): \(error.localizedDescription)")
    }
  }

  private func writePendingDeletions(_ keys: [String]) throws(WebLayerError) {
    do {
      try FileManager.default.createDirectory(
        at: configuration.rootCacheURL, withIntermediateDirectories: true)
      try JSONEncoder().encode(keys).write(to: pendingDeletionsURL, options: .atomic)
    } catch {
      throw .invalidArgument(
        "Could not write \(pendingDeletionsURL.path): \(error.localizedDescription)")
    }
  }
}

extension Profile {
  /// The storage key for `identifier`; see `storageKey`.
  nonisolated static func storageKey(for identifier: String) -> String {
    SHA256Digest16.hex(identifier)
  }

  /// The views open in this profile.
  public var views: [WebView] {
    session.views.values.filter { $0.profile === self }.sorted { $0.id < $1.id }
  }
}
