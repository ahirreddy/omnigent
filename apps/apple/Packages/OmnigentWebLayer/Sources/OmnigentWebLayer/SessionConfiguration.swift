internal import CryptoKit
public import Foundation
internal import OWLProtocol
public import Observation

/// How the host delivers pixels to the client.
nonisolated public enum RenderMode: String, Sendable, Hashable, CaseIterable {
  case remoteLayer, ioSurface
  var wireValue: OWLRenderMode { self == .remoteLayer ? .remoteLayer : .ioSurface }
  init(wireValue: UInt64) { self = wireValue == OWLRenderMode.ioSurface.rawValue ? .ioSurface : .remoteLayer }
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
  public init(hostAppURL: URL, rootCacheURL: URL, renderMode: RenderMode = .remoteLayer, remoteDebuggingPort: Int = 0, useMockKeychain: Bool = false, keychainServiceName: String? = nil, locale: String? = nil, disableSandbox: Bool = false, agentDevTools: Bool = false) {
    (self.hostAppURL, self.rootCacheURL, self.renderMode, self.remoteDebuggingPort, self.useMockKeychain, self.keychainServiceName, self.locale, self.disableSandbox, self.agentDevTools) = (
      hostAppURL, rootCacheURL, renderMode, remoteDebuggingPort, useMockKeychain, keychainServiceName, locale, disableSandbox, agentDevTools)
  }
  /// Resolves the host bundle inside `bundle`'s `Contents/Helpers`.
  public static func bundledHostURL(in bundle: Bundle = .main) -> URL {
    bundle.bundleURL.appending(path: "Contents/Helpers", directoryHint: .isDirectory).appending(path: "\(hostAppName).app", directoryHint: .isDirectory)
  }
  /// Standard configuration derived from `bundle` using Application Support storage.
  public static func standard(bundle: Bundle = .main) -> Self {
    let bundleID = bundle.bundleIdentifier ?? "ai.omnigent.weblayer"
    let root = URL.applicationSupportDirectory.appending(path: bundleID, directoryHint: .isDirectory).appending(path: "Chromium", directoryHint: .isDirectory)
    #if DEBUG
      let mockKeychain = true
    #else
      let mockKeychain = false
    #endif
    return Self(hostAppURL: bundledHostURL(in: bundle), rootCacheURL: root, useMockKeychain: mockKeychain, keychainServiceName: "\(bundleID) Browser Safe Storage")
  }
  var hostExecutableURL: URL { hostAppURL.appending(path: "Contents/MacOS/\(Self.hostAppName)", directoryHint: .notDirectory) }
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
  case idle, launching, stopped
  case ready(HostInfo)
  case failed(WebLayerError)
  case crashed(WebLayerError)
  /// Underlying error for `.failed` or `.crashed`.
  public var error: WebLayerError? { if case .failed(let err) = self { err } else if case .crashed(let err) = self { err } else { nil } }
}
/// Per-profile browser storage context (`CefRequestContext`) isolating cookies and cache.
@Observable public final class Profile {
  /// Storage persistence mode for a browser profile.
  public enum Persistence: Sendable, Hashable { case persistent, ephemeral }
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
  init(session: Session, id: UInt64, identifier: String, persistence: Persistence) { (self.session, self.id, self.identifier, self.persistence) = (session, id, identifier, persistence) }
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
nonisolated enum SHA256Digest16 { static func hex(_ text: String) -> String { SHA256.hash(data: Data(text.utf8)).prefix(16).map(\.hexByte).joined() } }
extension UInt8 { nonisolated var hexByte: String { (self < 0x10 ? "0" : "") + String(self, radix: 16) } }
/// Errors reported by the web layer to callers and UI observers.
nonisolated public enum WebLayerError: Error, Hashable, Sendable {
  case notReady, viewClosed
  case hostNotBundled(path: String)
  case launchFailed(String)
  case channelFailed(String)
  case handshakeFailed(String)
  case protocolMismatch(host: String, client: String)
  case hostInitializationFailed(String)
  case hostTimedOut(phase: String, seconds: Double)
  case hostExited(status: Int32, reason: String)
  case hostUnresponsive(seconds: Double)
  case hostError(code: UInt64, message: String)
  case navigationFailed(url: URL?, code: Int, message: String)
  case navigationCancelled(url: URL?)
  case rendererTerminated(String)
  case scriptFailed(String)
  case unsupportedScriptResult(String)
  case devToolsFailed(method: String, message: String)
  case snapshotFailed(String)
  case downloadBlocked(url: URL?)
  case featureBlocked(feature: String, detail: String)
  case renderingUnavailable(String)
  case invalidArgument(String)
  case navigationBlocked(url: URL?, reason: String)
  case popupBlocked(url: URL?, reason: String)
  case promptFinished(String)
  /// Whether restarting the host can recover from this error.
  public var isRecoverableByRestart: Bool {
    switch self {
    case .hostExited, .hostUnresponsive, .hostTimedOut, .channelFailed, .hostInitializationFailed: true
    default: false
    }
  }
  /// Whether this error represents a cancelled or superseded navigation.
  public var isCancellation: Bool { if case .navigationCancelled = self { true } else { false } }
}
extension WebLayerError: LocalizedError {
  /// Human-readable description for alerts and inline banners.
  nonisolated public var errorDescription: String? {
    func whole(_ seconds: Double) -> String { Int(exactly: seconds.rounded()).map(String.init) ?? "\(seconds)" }
    return switch self {
    case .hostNotBundled(let path): "The Chromium web host is not bundled with this app (\(path))."
    case .launchFailed(let msg): "The Chromium web host could not be launched: \(msg)"
    case .channelFailed(let msg): "The connection to the Chromium web host failed: \(msg)"
    case .handshakeFailed(let msg): "The Chromium web host handshake failed: \(msg)"
    case .protocolMismatch(let host, let client): "The Chromium web host speaks protocol \(host), but this app needs \(client)."
    case .hostInitializationFailed(let msg): "Chromium failed to start: \(msg)"
    case .hostTimedOut(let phase, let secs): "The Chromium web host did not finish \(phase) within \(whole(secs)) seconds."
    case .hostExited(let status, let reason): "The Chromium web host stopped (\(reason), status \(status))."
    case .hostUnresponsive(let secs): "The Chromium web host stopped responding for \(whole(secs)) seconds and was restarted."
    case .hostError(let code, let msg): "The Chromium web host reported error \(code): \(msg)"
    case .notReady: "The page is still starting."
    case .viewClosed: "The page was closed."
    case .navigationFailed(let url, let code, let msg): "Could not load \(url?.absoluteString ?? "the page") (\(code)): \(msg)"
    case .navigationCancelled(let url): "Loading \(url?.absoluteString ?? "the page") was cancelled."
    case .rendererTerminated(let msg): "The page's renderer process stopped. \(msg)"
    case .scriptFailed(let msg): "Script failed: \(msg)"
    case .unsupportedScriptResult(let type): "Script returned an unsupported value of type \(type)."
    case .devToolsFailed(let method, let msg): "DevTools call \(method) failed: \(msg)"
    case .snapshotFailed(let msg): "Could not capture the page: \(msg)"
    case .downloadBlocked(let url): "Downloads are not supported yet (\(url?.absoluteString ?? "unknown URL"))."
    case .featureBlocked(let feature, let detail): "\(feature) is not supported yet and was blocked: \(detail)"
    case .renderingUnavailable(let msg): "The page cannot be displayed: \(msg)"
    case .invalidArgument(let msg): "Invalid argument: \(msg)"
    case .navigationBlocked(let url, let reason): "Navigation to \(url?.absoluteString ?? "the page") was blocked: \(reason)"
    case .popupBlocked(let url, let reason): "A popup for \(url?.absoluteString ?? "a page") was blocked: \(reason)"
    case .promptFinished(let msg): "The request was already handled: \(msg)"
    }
  }
}
nonisolated struct RendererTermination {
  let status: Int64
  let code: Int64
  let hostMessage: String
  var summary: String {
    let sentence = Self.statusText(status: status, ending: ending, code: code)
    return (hostMessage.isEmpty || hostMessage == "\(code)") ? sentence : "\(sentence) \(hostMessage)"
  }
  private var ending: String {
    let signal = code & 0x7f
    guard signal != 0 else { return "exit code \((code >> 8) & 0xff)" }
    return Self.signalMeanings[signal].map { "signal \(signal): \($0)" } ?? "signal \(signal)"
  }
  private static func statusText(status: Int64, ending: String, code: Int64) -> String {
    switch status {
    case 0: "It exited unexpectedly (\(ending))."
    case 1: "It was killed (\(ending))."
    case 2: "It crashed (\(ending))."
    case 3: "It ran out of memory."
    case 4: "It could not be launched (error \(code))."
    case 5: "It failed a code integrity check."
    default: "It ended with unrecognised status \(status) (code \(code))."
    }
  }
  private static let signalMeanings: [Int64: String] = [
    4: "an illegal instruction", 5: "out of memory or a failed internal check", 6: "an abort",
    9: "a forced kill", 10: "an invalid memory access", 11: "an invalid memory access", 15: "a request to quit",
  ]
}
