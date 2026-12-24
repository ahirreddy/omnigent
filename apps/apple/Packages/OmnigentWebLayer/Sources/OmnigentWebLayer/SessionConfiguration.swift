internal import CryptoKit
public import Foundation
internal import OWLProtocol
public import Observation

/// How the host delivers pixels to the client. See DESIGN.md, "Rendering".
nonisolated public enum RenderMode: String, Sendable, Hashable, CaseIterable {
  /// The host draws into its own CAContext; the client embeds it with the private CALayerHost.
  case remoteLayer
  /// The host sends each frame's IOSurface over the channel; the client sets it as layer
  /// contents. Public API only.
  case ioSurface

  var wireValue: OWLRenderMode { self == .remoteLayer ? .remoteLayer : .ioSurface }

  init(wireValue: UInt64) {
    self = wireValue == OWLRenderMode.ioSurface.rawValue ? .ioSurface : .remoteLayer
  }
}

/// Start-up and supervision settings for the web host.
nonisolated public struct SessionConfiguration: Sendable, Hashable {
  /// Name of the host bundle and executable.
  public static let hostAppName = "Omnigent Web Host"

  /// The `Omnigent Web Host.app` bundle to launch.
  public var hostAppURL: URL
  /// App-private directory holding every persistent Chromium profile.
  public var rootCacheURL: URL
  /// Preferred rendering path. Falls back to `.ioSurface` when the private API is missing.
  public var renderMode: RenderMode
  /// Chrome remote debugging port; 0 disables it. Unauthenticated: any local process can
  /// attach, so apps leave it closed and use `agentDevTools`.
  public var remoteDebuggingPort: Int
  /// Gives agents DevTools through a pipe only this app holds, behind the loopback gate that
  /// `Session.agentDevToolsEndpoint(scope:)` opens on demand.
  public var agentDevTools: Bool
  /// How long the agent DevTools gate stays open with no connection.
  public var agentDevToolsIdleTimeout: Duration
  /// Uses Chromium's mock keychain so unsigned rebuilds do not trigger Keychain prompts.
  public var useMockKeychain: Bool
  /// Keychain service for Chromium's cookie-encryption key.
  public var keychainServiceName: String?
  /// UI locale for Chromium, for example "en-US".
  public var locale: String?
  /// Disables Chromium's helper-process sandbox. Only for diagnosing sandbox failures.
  public var disableSandbox: Bool
  /// Time allowed from spawn to the host's Hello.
  public var handshakeTimeout: Duration
  /// Time allowed from spawn to Chromium being ready.
  public var readyTimeout: Duration
  /// Interval between watchdog pings.
  public var pingInterval: Duration
  /// A ping unanswered for this long marks the host as hung; it is killed.
  public var hangTimeout: Duration
  /// Time the host gets to exit after a shutdown request before it is killed.
  public var shutdownGrace: Duration
  /// Time a request (evaluate, snapshot, DevTools call) may take before it fails.
  public var requestTimeout: Duration
  /// Unpacked Chrome extension folders the host loads at start-up into every persistent
  /// profile. Ephemeral profiles get none. Changing it takes effect at the next start.
  public var extensionDirectories: [URL] = []

  /// Creates a configuration.
  public init(
    hostAppURL: URL,
    rootCacheURL: URL,
    renderMode: RenderMode = .remoteLayer,
    remoteDebuggingPort: Int = 0,
    useMockKeychain: Bool = false,
    keychainServiceName: String? = nil,
    locale: String? = nil,
    disableSandbox: Bool = false,
    agentDevTools: Bool = false
  ) {
    self.hostAppURL = hostAppURL
    self.rootCacheURL = rootCacheURL
    self.renderMode = renderMode
    self.remoteDebuggingPort = remoteDebuggingPort
    self.useMockKeychain = useMockKeychain
    self.keychainServiceName = keychainServiceName
    self.locale = locale
    self.disableSandbox = disableSandbox
    self.agentDevTools = agentDevTools
    agentDevToolsIdleTimeout = .seconds(60)
    handshakeTimeout = .seconds(10)
    readyTimeout = .seconds(30)
    pingInterval = .seconds(1)
    hangTimeout = .seconds(8)
    shutdownGrace = .seconds(3)
    requestTimeout = .seconds(30)
  }

  /// The host bundle inside `bundle`'s `Contents/Helpers`.
  public static func bundledHostURL(in bundle: Bundle = .main) -> URL {
    bundle.bundleURL
      .appending(path: "Contents/Helpers", directoryHint: .isDirectory)
      .appending(path: "\(hostAppName).app", directoryHint: .isDirectory)
  }

  /// Defaults derived from `bundle`: the bundled host, profiles under
  /// `Application Support/<bundle id>/Chromium`, and a bundle-specific Keychain service. Debug
  /// builds use the mock keychain.
  public static func standard(bundle: Bundle = .main) -> Self {
    let bundleID = bundle.bundleIdentifier ?? "ai.omnigent.weblayer"
    let root = URL.applicationSupportDirectory
      .appending(path: bundleID, directoryHint: .isDirectory)
      .appending(path: "Chromium", directoryHint: .isDirectory)
    #if DEBUG
      let mockKeychain = true
    #else
      let mockKeychain = false
    #endif
    return Self(
      hostAppURL: bundledHostURL(in: bundle),
      rootCacheURL: root,
      useMockKeychain: mockKeychain,
      keychainServiceName: "\(bundleID) Browser Safe Storage")
  }

  var hostExecutableURL: URL {
    hostAppURL.appending(path: "Contents/MacOS/\(Self.hostAppName)", directoryHint: .notDirectory)
  }
}

/// What the client knows about a running host.
nonisolated public struct HostInfo: Sendable, Hashable {
  /// Host process ID.
  public let pid: pid_t
  /// CEF version the host was built with.
  public let cefVersion: String
  /// Chromium version.
  public let chromiumVersion: String
  /// Protocol version the host speaks, "major.minor".
  public let protocolVersion: String
  /// The rendering path in effect.
  public let renderMode: RenderMode
  /// From `start()` to the process being spawned.
  public let spawnDuration: Duration
  /// From `start()` to the handshake.
  public let helloDuration: Duration
  /// From `start()` to Chromium being ready.
  public let readyDuration: Duration
  /// The host's own measurement from its launch to Chromium being ready.
  public let hostInitMilliseconds: UInt64
}

/// Lifecycle of the web host.
nonisolated public enum SessionState: Sendable, Hashable {
  /// Not started.
  case idle
  /// Spawned; waiting for the handshake and for Chromium to initialize.
  case launching
  /// Chromium is running.
  case ready(HostInfo)
  /// The host could not start. `start()` tries again.
  case failed(WebLayerError)
  /// The host was running and then exited or hung. `start()` restarts it.
  case crashed(WebLayerError)
  /// Shut down on request.
  case stopped

  /// The error behind `.failed` or `.crashed`.
  public var error: WebLayerError? {
    switch self {
    case .failed(let error), .crashed(let error): error
    default: nil
    }
  }
}

/// Per-profile browser state in the host: cookies, storage and cache. Views in one profile share
/// them; different profiles are isolated. Backed by one `CefRequestContext` in the host.
@Observable
public final class Profile {
  /// How long profile data lives.
  public enum Persistence: Sendable, Hashable {
    /// On disk under the session's root cache directory, kept across launches.
    case persistent
    /// In memory in the host; gone when the profile closes or the host restarts.
    case ephemeral
  }

  /// Session-unique ID used on the wire.
  public let id: UInt64
  /// Caller-chosen identity, for example a server ID.
  public let identifier: String
  /// Whether data survives relaunch.
  public let persistence: Persistence
  /// The most recent host error for this profile, such as a failed context creation.
  public internal(set) var lastError: WebLayerError?
  /// Whether `close()` was called.
  public private(set) var isClosed = false

  @ObservationIgnored let session: Session

  init(session: Session, id: UInt64, identifier: String, persistence: Persistence) {
    self.session = session
    self.id = id
    self.identifier = identifier
    self.persistence = persistence
  }

  /// Filesystem-safe directory key derived from the identifier: the first 16 bytes of its
  /// SHA-256, hex encoded.
  public var storageKey: String {
    Self.storageKey(for: identifier)
  }

  /// Creates a view in this profile. It appears once the host is ready.
  public func makeWebView(initialURL: URL? = nil) -> WebView {
    let view = WebView(profile: self, id: session.allocateID(), initialURL: initialURL)
    session.register(view)
    return view
  }

  /// Closes every view in this profile and releases its storage in the host. Ephemeral data is
  /// discarded.
  public func close() {
    guard !isClosed else { return }
    isClosed = true
    for view in session.views.values where view.profile === self {
      view.close()
    }
    session.remove(self)
  }
}

/// The first 16 bytes of SHA-256, hex encoded.
nonisolated enum SHA256Digest16 {
  static func hex(_ text: String) -> String {
    SHA256.hash(data: Data(text.utf8)).prefix(16).map(\.hexByte).joined()
  }
}

extension UInt8 {
  /// Two lowercase hex digits.
  nonisolated var hexByte: String {
    let digits = String(self, radix: 16)
    return digits.count == 1 ? "0" + digits : digits
  }
}

/// Every failure the web layer reports. Errors reach the caller or the UI; none are dropped.
nonisolated public enum WebLayerError: Error, Hashable, Sendable {
  /// The host app is missing from the bundle.
  case hostNotBundled(path: String)
  /// The host process could not be spawned.
  case launchFailed(String)
  /// The Mach channel could not be created or used.
  case channelFailed(String)
  /// The host connected but the handshake was invalid.
  case handshakeFailed(String)
  /// Client and host speak incompatible protocol major versions.
  case protocolMismatch(host: String, client: String)
  /// The host could not initialize Chromium.
  case hostInitializationFailed(String)
  /// The host did not reach a start-up milestone in time.
  case hostTimedOut(phase: String, seconds: Double)
  /// The host process exited while in use.
  case hostExited(status: Int32, reason: String)
  /// The host stopped answering pings and was terminated.
  case hostUnresponsive(seconds: Double)
  /// The host reported an error for a request or view.
  case hostError(code: UInt64, message: String)
  /// The session or view is not ready for this request yet.
  case notReady
  /// The view was closed.
  case viewClosed
  /// A main-frame navigation failed.
  case navigationFailed(url: URL?, code: Int, message: String)
  /// A navigation was superseded or stopped.
  case navigationCancelled(url: URL?)
  /// The page's renderer process exited; the text says how. Reloading the view starts a new one.
  case rendererTerminated(String)
  /// Script evaluation threw.
  case scriptFailed(String)
  /// Script evaluation returned a value with no `WebScriptValue` equivalent.
  case unsupportedScriptResult(String)
  /// A DevTools Protocol call failed.
  case devToolsFailed(method: String, message: String)
  /// Capturing the page failed.
  case snapshotFailed(String)
  /// The page tried to download a file; downloads are not supported yet.
  case downloadBlocked(url: URL?)
  /// The page asked for UI the web layer does not project yet (dialogs, permission prompts,
  /// file choosers). The request was denied.
  case featureBlocked(feature: String, detail: String)
  /// The chosen rendering path cannot work on this system.
  case renderingUnavailable(String)
  /// A caller passed an invalid argument.
  case invalidArgument(String)
  /// The view's navigation rules stopped a navigation (protocol 1.1).
  case navigationBlocked(url: URL?, reason: String)
  /// The popup policy stopped a window.open or target=_blank (protocol 1.1).
  case popupBlocked(url: URL?, reason: String)
  /// The prompt was already answered or withdrawn (protocol 1.1).
  case promptFinished(String)

  /// Whether restarting the host can fix the error.
  public var isRecoverableByRestart: Bool {
    switch self {
    case .hostExited, .hostUnresponsive, .hostTimedOut, .channelFailed, .hostInitializationFailed:
      true
    default:
      false
    }
  }

  /// Whether the error only reflects a superseded or stopped navigation.
  public var isCancellation: Bool {
    if case .navigationCancelled = self { return true }
    return false
  }
}

extension WebLayerError: LocalizedError {
  /// Human-readable description for alerts and inline banners.
  nonisolated public var errorDescription: String? {
    switch self {
    case .hostNotBundled(let path):
      "The Chromium web host is not bundled with this app (\(path))."
    case .launchFailed(let message):
      "The Chromium web host could not be launched: \(message)"
    case .channelFailed(let message):
      "The connection to the Chromium web host failed: \(message)"
    case .handshakeFailed(let message):
      "The Chromium web host handshake failed: \(message)"
    case .protocolMismatch(let host, let client):
      "The Chromium web host speaks protocol \(host), but this app needs \(client)."
    case .hostInitializationFailed(let message):
      "Chromium failed to start: \(message)"
    case .hostTimedOut(let phase, let seconds):
      "The Chromium web host did not finish \(phase) within \(Self.wholeSeconds(seconds)) seconds."
    case .hostExited(let status, let reason):
      "The Chromium web host stopped (\(reason), status \(status))."
    case .hostUnresponsive(let seconds):
      "The Chromium web host stopped responding for \(Self.wholeSeconds(seconds)) seconds and was restarted."
    case .hostError(let code, let message):
      "The Chromium web host reported error \(code): \(message)"
    case .notReady:
      "The page is still starting."
    case .viewClosed:
      "The page was closed."
    case .navigationFailed(let url, let code, let message):
      "Could not load \(url?.absoluteString ?? "the page") (\(code)): \(message)"
    case .navigationCancelled(let url):
      "Loading \(url?.absoluteString ?? "the page") was cancelled."
    case .rendererTerminated(let message):
      "The page's renderer process stopped. \(message)"
    case .scriptFailed(let message):
      "Script failed: \(message)"
    case .unsupportedScriptResult(let type):
      "Script returned an unsupported value of type \(type)."
    case .devToolsFailed(let method, let message):
      "DevTools call \(method) failed: \(message)"
    case .snapshotFailed(let message):
      "Could not capture the page: \(message)"
    case .downloadBlocked(let url):
      "Downloads are not supported yet (\(url?.absoluteString ?? "unknown URL"))."
    case .featureBlocked(let feature, let detail):
      "\(feature) is not supported yet and was blocked: \(detail)"
    case .renderingUnavailable(let message):
      "The page cannot be displayed: \(message)"
    case .invalidArgument(let message):
      "Invalid argument: \(message)"
    case .navigationBlocked(let url, let reason):
      "Navigation to \(url?.absoluteString ?? "the page") was blocked: \(reason)"
    case .popupBlocked(let url, let reason):
      "A popup for \(url?.absoluteString ?? "a page") was blocked: \(reason)"
    case .promptFinished(let message):
      "The request was already handled: \(message)"
    }
  }

  /// `seconds` for a sentence, however long it claims to be.
  private static func wholeSeconds(_ seconds: Double) -> String {
    Int(exactly: seconds.rounded()).map(String.init) ?? "\(seconds)"
  }
}

/// How a page's renderer process ended, as the host reports it, put into words.
nonisolated struct RendererTermination {
  /// Chromium's termination status (`cef_termination_status_t`).
  let status: Int64
  /// The process's wait status: the signal that ended it, or its exit code in the next byte.
  let code: Int64
  /// The host's own text, which is usually only the code again.
  let hostMessage: String

  /// One or two sentences naming how the process ended.
  var summary: String {
    let sentence =
      switch status {
      case 0: "It exited unexpectedly (\(ending))."
      case 1: "It was killed (\(ending))."
      case 2: "It crashed (\(ending))."
      case 3: "It ran out of memory."
      case 4: "It could not be launched (error \(code))."
      case 5: "It failed a code integrity check."
      default: "It ended with unrecognised status \(status) (code \(code))."
      }
    let addsNothing = hostMessage.isEmpty || hostMessage == "\(code)"
    return addsNothing ? sentence : "\(sentence) \(hostMessage)"
  }

  /// The wait status in words: the signal that ended the process, or its exit code.
  private var ending: String {
    let signal = code & 0x7f
    guard signal != 0 else { return "exit code \((code >> 8) & 0xff)" }
    guard let meaning = Self.signalMeanings[signal] else { return "signal \(signal)" }
    return "signal \(signal): \(meaning)"
  }

  /// What the signals a renderer usually dies of mean for the person reading the error.
  private static let signalMeanings: [Int64: String] = [
    4: "an illegal instruction",
    5: "out of memory or a failed internal check",
    6: "an abort",
    9: "a forced kill",
    10: "an invalid memory access",
    11: "an invalid memory access",
    15: "a request to quit",
  ]
}
