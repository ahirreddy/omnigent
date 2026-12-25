internal import CryptoKit
public import Foundation
internal import OWLProtocol
public import Observation

/// How the host delivers pixels to the client.
nonisolated public enum RenderMode: String, Sendable, Hashable, CaseIterable {
  /// Host draws into its own CAContext embedded via `CALayerHost`.
  case remoteLayer
  /// Host sends each frame's `IOSurface` over the channel using public APIs.
  case ioSurface
  var wireValue: OWLRenderMode { self == .remoteLayer ? .remoteLayer : .ioSurface }
  init(wireValue: UInt64) {
    self = wireValue == OWLRenderMode.ioSurface.rawValue ? .ioSurface : .remoteLayer
  }
}
/// Start-up and supervision settings for the Chromium web host.
nonisolated public struct SessionConfiguration: Sendable, Hashable {
  /// Name of the host bundle and executable.
  public static let hostAppName = "Omnigent Web Host"
  /// Bundled `Omnigent Web Host.app` URL to launch.
  public var hostAppURL: URL
  /// App-private directory storing persistent Chromium profiles.
  public var rootCacheURL: URL
  /// Preferred rendering path; falls back to `.ioSurface` when `CALayerHost` is absent.
  public var renderMode: RenderMode
  /// Unauthenticated Chrome remote debugging port (0 disables).
  public var remoteDebuggingPort: Int
  /// Enables pipe-backed agent DevTools behind `Session.agentDevToolsEndpoint(scope:)`.
  public var agentDevTools: Bool
  /// Idle duration before the loopback DevTools gate closes automatically.
  public var agentDevToolsIdleTimeout: Duration = .seconds(60)
  /// Uses Chromium's mock keychain to avoid Keychain prompts on unsigned builds.
  public var useMockKeychain: Bool
  /// Keychain service name for Chromium's cookie-encryption key.
  public var keychainServiceName: String?
  /// UI locale for Chromium (for example `"en-US"`).
  public var locale: String?
  /// Disables Chromium's helper-process sandbox (diagnostic use only).
  public var disableSandbox: Bool
  /// Maximum time from spawn to host Hello.
  public var handshakeTimeout: Duration = .seconds(10)
  /// Maximum time from spawn to Chromium Ready.
  public var readyTimeout: Duration = .seconds(30)
  /// Interval between watchdog pings.
  public var pingInterval: Duration = .seconds(1)
  /// Unanswered ping duration before terminating a hung host.
  public var hangTimeout: Duration = .seconds(8)
  /// Grace period for host shutdown before SIGKILL.
  public var shutdownGrace: Duration = .seconds(3)
  /// Timeout for evaluate, snapshot, and DevTools requests.
  public var requestTimeout: Duration = .seconds(30)
  /// Unpacked Chrome extension directories loaded into persistent profiles at start-up.
  public var extensionDirectories: [URL] = []
  /// Creates a web host session configuration.
  public init(hostAppURL: URL, rootCacheURL: URL, renderMode: RenderMode = .remoteLayer,
    remoteDebuggingPort: Int = 0, useMockKeychain: Bool = false,
    keychainServiceName: String? = nil, locale: String? = nil,
    disableSandbox: Bool = false, agentDevTools: Bool = false) {
    (self.hostAppURL, self.rootCacheURL, self.renderMode, self.remoteDebuggingPort,
      self.useMockKeychain, self.keychainServiceName, self.locale, self.disableSandbox,
      self.agentDevTools) = (
      hostAppURL, rootCacheURL, renderMode, remoteDebuggingPort, useMockKeychain,
      keychainServiceName, locale, disableSandbox, agentDevTools)
  }
  /// Resolves the host bundle inside `bundle`'s `Contents/Helpers`.
  public static func bundledHostURL(in bundle: Bundle = .main) -> URL {
    bundle.bundleURL.appending(path: "Contents/Helpers", directoryHint: .isDirectory)
      .appending(path: "\(hostAppName).app", directoryHint: .isDirectory)
  }
  /// Standard configuration derived from `bundle` using Application Support storage.
  public static func standard(bundle: Bundle = .main) -> Self {
    let bundleID = bundle.bundleIdentifier ?? "ai.omnigent.weblayer"
    let root = URL.applicationSupportDirectory.appending(path: bundleID, directoryHint: .isDirectory)
      .appending(path: "Chromium", directoryHint: .isDirectory)
    #if DEBUG
      let mockKeychain = true
    #else
      let mockKeychain = false
    #endif
    return Self(
      hostAppURL: bundledHostURL(in: bundle), rootCacheURL: root, useMockKeychain: mockKeychain,
      keychainServiceName: "\(bundleID) Browser Safe Storage")
  }
  var hostExecutableURL: URL {
    hostAppURL.appending(path: "Contents/MacOS/\(Self.hostAppName)", directoryHint: .notDirectory)
  }
}
/// Runtime metadata reported by an active Chromium web host.
nonisolated public struct HostInfo: Sendable, Hashable {
  /// Host process ID.
  public let pid: pid_t
  /// CEF version bundled with the host.
  public let cefVersion: String
  /// Chromium version.
  public let chromiumVersion: String
  /// Negotiated protocol version (`"major.minor"`).
  public let protocolVersion: String
  /// Active rendering mode.
  public let renderMode: RenderMode
  /// Duration from `start()` to process spawn.
  public let spawnDuration: Duration
  /// Duration from `start()` to Hello handshake.
  public let helloDuration: Duration
  /// Duration from `start()` to Chromium Ready.
  public let readyDuration: Duration
  /// Host-reported initialization time in milliseconds.
  public let hostInitMilliseconds: UInt64
}
/// Lifecycle state of the Chromium web host.
nonisolated public enum SessionState: Sendable, Hashable {
  /// Not started.
  case idle
  /// Spawned and waiting for handshake and Chromium initialization.
  case launching
  /// Chromium is ready.
  case ready(HostInfo)
  /// Startup failed; `start()` retries.
  case failed(WebLayerError)
  /// Running host exited or hung; `start()` restarts it.
  case crashed(WebLayerError)
  /// Shut down on request.
  case stopped
  /// Underlying error for `.failed` or `.crashed`.
  public var error: WebLayerError? {
    switch self {
    case .failed(let error), .crashed(let error): error
    default: nil
    }
  }
}
/// Per-profile browser storage context (`CefRequestContext`) isolating cookies and cache.
@Observable public final class Profile {
  /// Storage persistence mode for a browser profile.
  public enum Persistence: Sendable, Hashable {
    /// Stored on disk under the session's root cache directory.
    case persistent
    /// Kept in memory and discarded on close or host restart.
    case ephemeral
  }
  /// Session-unique wire identifier.
  public let id: UInt64
  /// Caller-chosen profile identity.
  public let identifier: String
  /// Storage persistence mode.
  public let persistence: Persistence
  /// Most recent host error reported for this profile.
  public internal(set) var lastError: WebLayerError?
  /// Whether `close()` has been called.
  public private(set) var isClosed = false
  @ObservationIgnored let session: Session
  init(session: Session, id: UInt64, identifier: String, persistence: Persistence) {
    (self.session, self.id, self.identifier, self.persistence) = (session, id, identifier, persistence)
  }
  /// Filesystem-safe hex key derived from the first 16 bytes of `SHA256(identifier)`.
  public var storageKey: String { Self.storageKey(for: identifier) }
  /// Creates and registers a `WebView` backed by this profile.
  public func makeWebView(initialURL: URL? = nil) -> WebView {
    let view = WebView(profile: self, id: session.allocateID(), initialURL: initialURL)
    session.register(view)
    return view
  }
  /// Closes every view in this profile and releases its host context.
  public func close() {
    guard !isClosed else { return }
    isClosed = true
    for view in session.views.values where view.profile === self { view.close() }
    session.remove(self)
  }
}
nonisolated enum SHA256Digest16 {
  static func hex(_ text: String) -> String {
    SHA256.hash(data: Data(text.utf8)).prefix(16).map(\.hexByte).joined()
  }
}
extension UInt8 {
  nonisolated var hexByte: String {
    let digits = String(self, radix: 16)
    return digits.count == 1 ? "0" + digits : digits
  }
}
/// Errors reported by the web layer to callers and UI observers.
nonisolated public enum WebLayerError: Error, Hashable, Sendable {
  /// Host app bundle is missing.
  case hostNotBundled(path: String)
  /// Host process failed to spawn.
  case launchFailed(String)
  /// Mach IPC channel error.
  case channelFailed(String)
  /// Host handshake validation failed.
  case handshakeFailed(String)
  /// Client and host protocol major versions do not match.
  case protocolMismatch(host: String, client: String)
  /// Host failed to initialize Chromium.
  case hostInitializationFailed(String)
  /// Host missed a startup or request deadline.
  case hostTimedOut(phase: String, seconds: Double)
  /// Host process exited unexpectedly.
  case hostExited(status: Int32, reason: String)
  /// Host missed watchdog pings and was terminated.
  case hostUnresponsive(seconds: Double)
  /// Host returned a structured error code for a request or object.
  case hostError(code: UInt64, message: String)
  /// Session or view is not ready yet.
  case notReady
  /// Target view was closed.
  case viewClosed
  /// Main-frame navigation failed.
  case navigationFailed(url: URL?, code: Int, message: String)
  /// Navigation was cancelled or superseded.
  case navigationCancelled(url: URL?)
  /// Page renderer process terminated unexpectedly.
  case rendererTerminated(String)
  /// JavaScript evaluation threw an exception.
  case scriptFailed(String)
  /// Script returned a value without a `WebScriptValue` representation.
  case unsupportedScriptResult(String)
  /// Chrome DevTools Protocol call failed.
  case devToolsFailed(method: String, message: String)
  /// Page snapshot capture failed.
  case snapshotFailed(String)
  /// Page download was blocked.
  case downloadBlocked(url: URL?)
  /// Unsupported browser UI or feature request was blocked.
  case featureBlocked(feature: String, detail: String)
  /// Requested rendering path is unavailable.
  case renderingUnavailable(String)
  /// Caller supplied an invalid argument.
  case invalidArgument(String)
  /// Declarative navigation rules blocked a navigation (protocol 1.1).
  case navigationBlocked(url: URL?, reason: String)
  /// Popup policy blocked a new window (protocol 1.1).
  case popupBlocked(url: URL?, reason: String)
  /// Prompt was already answered or withdrawn (protocol 1.1).
  case promptFinished(String)
  /// Whether restarting the host can recover from this error.
  public var isRecoverableByRestart: Bool {
    switch self {
    case .hostExited, .hostUnresponsive, .hostTimedOut, .channelFailed, .hostInitializationFailed:
      true
    default: false
    }
  }
  /// Whether this error represents a cancelled or superseded navigation.
  public var isCancellation: Bool { if case .navigationCancelled = self { true } else { false } }
}
extension WebLayerError: LocalizedError {
  /// Human-readable description for alerts and inline banners.
  nonisolated public var errorDescription: String? {
    func whole(_ seconds: Double) -> String {
      Int(exactly: seconds.rounded()).map(String.init) ?? "\(seconds)"
    }
    switch self {
    case .hostNotBundled(let path):
      return "The Chromium web host is not bundled with this app (\(path))."
    case .launchFailed(let message): return "The Chromium web host could not be launched: \(message)"
    case .channelFailed(let message):
      return "The connection to the Chromium web host failed: \(message)"
    case .handshakeFailed(let message): return "The Chromium web host handshake failed: \(message)"
    case .protocolMismatch(let host, let client):
      return "The Chromium web host speaks protocol \(host), but this app needs \(client)."
    case .hostInitializationFailed(let message): return "Chromium failed to start: \(message)"
    case .hostTimedOut(let phase, let seconds):
      return "The Chromium web host did not finish \(phase) within \(whole(seconds)) seconds."
    case .hostExited(let status, let reason):
      return "The Chromium web host stopped (\(reason), status \(status))."
    case .hostUnresponsive(let seconds):
      return "The Chromium web host stopped responding for \(whole(seconds)) seconds and was restarted."
    case .hostError(let code, let message):
      return "The Chromium web host reported error \(code): \(message)"
    case .notReady: return "The page is still starting."
    case .viewClosed: return "The page was closed."
    case .navigationFailed(let url, let code, let message):
      return "Could not load \(url?.absoluteString ?? "the page") (\(code)): \(message)"
    case .navigationCancelled(let url):
      return "Loading \(url?.absoluteString ?? "the page") was cancelled."
    case .rendererTerminated(let message): return "The page's renderer process stopped. \(message)"
    case .scriptFailed(let message): return "Script failed: \(message)"
    case .unsupportedScriptResult(let type):
      return "Script returned an unsupported value of type \(type)."
    case .devToolsFailed(let method, let message): return "DevTools call \(method) failed: \(message)"
    case .snapshotFailed(let message): return "Could not capture the page: \(message)"
    case .downloadBlocked(let url):
      return "Downloads are not supported yet (\(url?.absoluteString ?? "unknown URL"))."
    case .featureBlocked(let feature, let detail):
      return "\(feature) is not supported yet and was blocked: \(detail)"
    case .renderingUnavailable(let message): return "The page cannot be displayed: \(message)"
    case .invalidArgument(let message): return "Invalid argument: \(message)"
    case .navigationBlocked(let url, let reason):
      return "Navigation to \(url?.absoluteString ?? "the page") was blocked: \(reason)"
    case .popupBlocked(let url, let reason):
      return "A popup for \(url?.absoluteString ?? "a page") was blocked: \(reason)"
    case .promptFinished(let message): return "The request was already handled: \(message)"
    }
  }
}
nonisolated struct RendererTermination {
  let status: Int64
  let code: Int64
  let hostMessage: String
  var summary: String {
    let sentence = switch status {
      case 0: "It exited unexpectedly (\(ending))."
      case 1: "It was killed (\(ending))."
      case 2: "It crashed (\(ending))."
      case 3: "It ran out of memory."
      case 4: "It could not be launched (error \(code))."
      case 5: "It failed a code integrity check."
      default: "It ended with unrecognised status \(status) (code \(code))."
      }
    return (hostMessage.isEmpty || hostMessage == "\(code)") ? sentence : "\(sentence) \(hostMessage)"
  }
  private var ending: String {
    let signal = code & 0x7f
    guard signal != 0 else { return "exit code \((code >> 8) & 0xff)" }
    return Self.signalMeanings[signal].map { "signal \(signal): \($0)" } ?? "signal \(signal)"
  }
  private static let signalMeanings: [Int64: String] = [
    4: "an illegal instruction", 5: "out of memory or a failed internal check", 6: "an abort",
    9: "a forced kill", 10: "an invalid memory access", 11: "an invalid memory access",
    15: "a request to quit"]
}
