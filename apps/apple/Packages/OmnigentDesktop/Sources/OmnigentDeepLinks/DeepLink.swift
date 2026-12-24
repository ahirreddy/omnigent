public import Foundation

// Pure `omnigent://` parsing, standard library only so it stays portable across platforms.

/// Why a string is not an `omnigent://` link the desktop app handles.
nonisolated public enum DeepLinkError: Error, Equatable, Sendable {
  case unsupportedScheme
  case missingHost
  case invalidOrigin(ServerOriginError)
  case unsupportedPath(String)
  case invalidCharacters
  case invalidAcknowledgment(String)
}

/// Where inside a server a deep link points.
nonisolated public enum DeepLinkRoute: Hashable, Sendable {
  case home
  case conversation(sessionID: String)
  case message(sessionID: String, messageID: String)
  case file(sessionID: String, path: String, commentID: String?)
  case register(invite: String)
  case page(DeepLinkPage)
  case automation(id: String)
  case workflow(id: String)
  case canvas(board: String?, sessionID: String?)
  case extensionPage(extensionID: String, route: String)
  case settings(section: String?)
  case approval(sessionID: String, elicitationID: String)

  /// The basename-less SPA path for this route, `/`, `/c/<id>`, `/register`.
  public var path: String {
    switch self {
    case .home: "/"
    case .conversation(let sessionID), .message(let sessionID, _), .file(let sessionID, _, _):
      "/c/\(sessionID)"
    case .register: "/register"
    case .page(let page): "/\(page.rawValue)"
    case .automation(let id): "/tasks/\(id)"
    case .workflow(let id): "/workflows/\(id)"
    case .canvas(_, let sessionID): sessionID.map { "/canvas/c/\($0)" } ?? "/canvas"
    case .extensionPage(let extensionID, let route): "/extensions/\(extensionID)/\(route)"
    case .settings(let section): section.map { "/settings/\($0)" } ?? "/settings"
    case .approval(let sessionID, let elicitationID): "/approve/\(sessionID)/\(elicitationID)"
    }
  }

  /// The session the route shows, if any.
  public var sessionID: String? {
    switch self {
    case .conversation(let sessionID), .message(let sessionID, _), .file(let sessionID, _, _),
      .approval(let sessionID, _):
      sessionID
    case .home, .register, .page, .automation, .workflow, .canvas, .extensionPage, .settings: nil
    }
  }

  /// Whether a window opens the route while still signing in, as an invite must.
  public var appliesBeforeSignIn: Bool {
    if case .register = self { return true }
    return false
  }
}

/// A top-level page a link can open, by the web app's path.
nonisolated public enum DeepLinkPage: String, Hashable, Sendable, CaseIterable {
  case newSession = "new"
  case inbox
  case automations = "tasks"
  case workflows
  case usage
  case canvas
}

/// A one-time CLI handshake.
nonisolated public struct DeepLinkAcknowledgment: Hashable, Sendable {
  /// IPv4 loopback port the CLI listens on, 1 to 65535.
  public let port: Int
  /// 64 lowercase hex characters.
  public let nonce: String

  /// The callback the desktop POSTs to. Always loopback, never a URL supplied by the link.
  public var callbackPath: String { "/desktop-open/\(nonce)" }
}

/// A parsed `omnigent://<host>[:port]/c/<session>[?message=<id>]` link.
nonisolated public struct OmnigentDeepLink: Hashable, Sendable {
  /// The URL scheme the app registers in `CFBundleURLTypes`.
  public static let scheme = "omnigent"

  /// The server origin with its inferred scheme.
  public let origin: ServerOrigin
  /// The in-app destination.
  public let route: DeepLinkRoute
  /// The CLI handshake, when the link came from `omnigent start --open-in-desktop`.
  public let acknowledgment: DeepLinkAcknowledgment?

  /// Parses a deep link.
  public init(parsing raw: String) throws(DeepLinkError) {
    let trimmed = raw.trimmingASCIIWhitespace()
    guard trimmed.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value != 0x7F }) else {
      throw .invalidCharacters
    }
    guard let colon = trimmed.firstIndex(of: ":"), trimmed[..<colon].lowercased() == Self.scheme
    else { throw .unsupportedScheme }
    let afterScheme = trimmed[trimmed.index(after: colon)...]
    guard afterScheme.hasPrefix("//") else { throw .missingHost }
    let afterSlashes = afterScheme.dropFirst(2)

    let authorityEnd = afterSlashes.firstIndex { $0 == "/" || $0 == "?" || $0 == "#" }
    let authority = afterSlashes[..<(authorityEnd ?? afterSlashes.endIndex)]
    guard !authority.isEmpty else { throw .missingHost }
    let rest = afterSlashes[(authorityEnd ?? afterSlashes.endIndex)...]

    let pathEnd = rest.firstIndex { $0 == "?" || $0 == "#" } ?? rest.endIndex
    let path = rest[..<pathEnd]
    var query: Substring = ""
    if rest[pathEnd...].hasPrefix("?") {
      let afterQuestion = rest[rest.index(after: pathEnd)...]
      query = afterQuestion[..<(afterQuestion.firstIndex(of: "#") ?? afterQuestion.endIndex)]
    }

    do {
      let (host, port) = try OriginGrammar.splitAuthority(authority)
      let normalizedHost = try OriginGrammar.normalizedHost(host)
      origin = try ServerOrigin(
        scheme: ServerOrigin.inferredScheme(forHost: normalizedHost), host: normalizedHost,
        port: port)
    } catch {
      throw .invalidOrigin(error)
    }
    route = try Self.route(path, query: query)
    acknowledgment = try Self.acknowledgment(query)
  }

  private static func route(_ path: Substring, query: Substring) throws(DeepLinkError)
    -> DeepLinkRoute
  {
    if path.isEmpty || path == "/" { return .home }
    if path == "/register" || path == "/register/" {
      guard let invite = queryValue("invite", in: query), !invite.isEmpty else {
        throw .unsupportedPath(String(path))
      }
      return .register(invite: invite)
    }
    var segments = path.split(separator: "/", omittingEmptySubsequences: false)
    if segments.last?.isEmpty == true { segments.removeLast() }
    if segments.count == 2, segments[0].isEmpty,
      let page = DeepLinkPage(rawValue: String(segments[1]))
    {
      if page == .canvas, let board = queryValue("canvas", in: query), !board.isEmpty {
        return .canvas(board: board, sessionID: nil)
      }
      return .page(page)
    }
    if (2...4).contains(segments.count), segments[0].isEmpty, segments[1] == "settings" {
      // `/settings/harnesses/<harness>` opens the section; the harness is not addressable.
      guard segments.count > 2 else { return .settings(section: nil) }
      let section = String(segments[2])
      guard !section.isEmpty, section.allSatisfy({ $0.isLetter || $0 == "-" }) else {
        throw .unsupportedPath(String(path))
      }
      return .settings(section: section)
    }
    guard segments.first?.isEmpty == true,
      let route = segments.count == 4
        ? fourSegmentRoute(segments, query: query)
        : (segments.count == 3 ? item(segments, query: query) : nil)
    else { throw .unsupportedPath(String(path)) }
    return route
  }

  private static func fourSegmentRoute(_ segments: [Substring], query: Substring)
    -> DeepLinkRoute?
  {
    switch segments[1] {
    case "canvas":
      guard segments[2] == "c", let sessionID = identifier(segments[3]) else { return nil }
      let board = queryValue("canvas", in: query).flatMap { $0.isEmpty ? nil : $0 }
      return .canvas(board: board, sessionID: sessionID)
    case "approve":
      guard let sessionID = identifier(segments[2]), let elicitationID = identifier(segments[3])
      else { return nil }
      return .approval(sessionID: sessionID, elicitationID: elicitationID)
    case "extensions":
      guard let extensionID = identifier(segments[2]), extensionID.contains("."),
        let route = identifier(segments[3])
      else { return nil }
      return .extensionPage(extensionID: extensionID, route: route)
    default: return nil
    }
  }

  private static func item(_ segments: [Substring], query: Substring) -> DeepLinkRoute? {
    guard let id = identifier(segments[2]) else { return nil }
    switch segments[1] {
    case "tasks": return .automation(id: id)
    case "workflows": return .workflow(id: id)
    case "c":
      if let file = queryValue("file", in: query), DeepLinkRoute.isWorkspaceFile(file) {
        let comment = queryValue("comment", in: query).flatMap { $0.isEmpty ? nil : $0 }
        return .file(sessionID: id, path: file, commentID: comment)
      }
      if let messageID = queryValue("message", in: query), !messageID.isEmpty {
        return .message(sessionID: id, messageID: messageID)
      }
      return .conversation(sessionID: id)
    default: return nil
    }
  }

  private static func identifier(_ segment: Substring) -> String? {
    guard let id = percentDecoded(segment), !id.isEmpty, !id.contains("/"),
      id.unicodeScalars.allSatisfy({ $0.value >= 0x20 })
    else { return nil }
    return id
  }

  private static func acknowledgment(_ query: Substring) throws(DeepLinkError)
    -> DeepLinkAcknowledgment?
  {
    let rawValues = queryValues("desktop_ack", in: query)
    guard !rawValues.isEmpty else { return nil }
    var values: [String] = []
    for encoded in rawValues {
      guard let encoded else {
        values.append("")
        continue
      }
      guard let value = formDecoded(encoded) else { throw .invalidAcknowledgment(String(encoded)) }
      values.append(value)
    }
    guard values.count == 1 else { throw .invalidAcknowledgment("duplicate desktop_ack") }
    let value = values[0]
    let parts = value.split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 2, let portText = parts.first, let nonce = parts.last,
      (1...5).contains(portText.count), portText.first != "0",
      portText.allSatisfy(\.isASCIIDigit), let port = Int(portText), port <= 65_535,
      nonce.count == 64,
      nonce.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) })
    else { throw .invalidAcknowledgment(value) }
    return DeepLinkAcknowledgment(port: port, nonce: String(nonce))
  }

  private static func queryValues(_ name: String, in query: Substring) -> [Substring?] {
    query.split(separator: "&").compactMap { pair in
      let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
      guard let key = parts.first, formDecoded(key) == name else { return nil }
      return parts.dropFirst().first
    }
  }

  private static func queryValue(_ name: String, in query: Substring) -> String? {
    queryValues(name, in: query).first.map { $0.flatMap(formDecoded) ?? "" }
  }

  private static func formDecoded(_ text: Substring) -> String? {
    percentDecoded(Substring(text.replacing("+", with: " ")))
  }

  private static func percentDecoded(_ text: Substring) -> String? {
    var bytes: [UInt8] = []
    var utf8 = text.utf8[...]
    while let byte = utf8.popFirst() {
      if byte == UInt8(ascii: "%"), utf8.count >= 2,
        let high = hexValue(utf8[utf8.startIndex]),
        let low = hexValue(utf8[utf8.index(after: utf8.startIndex)])
      {
        bytes.append(high << 4 | low)
        utf8 = utf8.dropFirst(2)
      } else {
        bytes.append(byte)
      }
    }
    return String(validating: bytes, as: UTF8.self)
  }

  private static func hexValue(_ byte: UInt8) -> UInt8? {
    switch byte {
    case UInt8(ascii: "0")...UInt8(ascii: "9"): byte - UInt8(ascii: "0")
    case UInt8(ascii: "a")...UInt8(ascii: "f"): byte - UInt8(ascii: "a") + 10
    case UInt8(ascii: "A")...UInt8(ascii: "F"): byte - UInt8(ascii: "A") + 10
    default: nil
    }
  }
}

nonisolated extension StringProtocol {
  func trimmingASCIIWhitespace() -> Substring {
    let isTrimmed: (Character) -> Bool = { $0.unicodeScalars.allSatisfy { $0.value <= 0x20 } }
    let string = Substring(self)
    guard let first = string.firstIndex(where: { !isTrimmed($0) }),
      let last = string.lastIndex(where: { !isTrimmed($0) })
    else { return "" }
    return string[first...last]
  }
}

/// What the router knows about one open window.
nonisolated public struct WindowRoutingSnapshot<WindowID: Hashable & Sendable>: Hashable, Sendable {
  /// The window.
  public var id: WindowID
  /// The server the window is bound to, or `nil` while it shows the connect screen.
  public var origin: ServerOrigin?
  /// Whether the window is connected and can navigate in place.
  public var isReady: Bool

  /// Creates a snapshot.
  public init(id: WindowID, origin: ServerOrigin?, isReady: Bool) {
    self.id = id
    self.origin = origin
    self.isReady = isReady
  }
}

/// How to open a route on a server.
nonisolated public enum DeepLinkStrategy<WindowID: Hashable & Sendable>: Hashable, Sendable {
  case navigate(WindowID)
  case navigateWhenReady(WindowID)
  case openKnownServer
  case requireConsent
}

/// Chooses the window for a deep link.
nonisolated public enum DeepLinkRouting {
  /// Picks a strategy.
  public static func strategy<WindowID>(
    target: ServerOrigin, windows: [WindowRoutingSnapshot<WindowID>],
    knownOrigins: Set<ServerOrigin>, focused: WindowID?
  ) -> DeepLinkStrategy<WindowID> {
    let pinned = windows.filter { $0.origin == target }
    let pick: ([WindowRoutingSnapshot<WindowID>]) -> WindowID? = {
      ($0.first { $0.id == focused } ?? $0.first)?.id
    }
    if let id = pick(pinned.filter(\.isReady)) { return .navigate(id) }
    if let id = pick(pinned) { return .navigateWhenReady(id) }
    return knownOrigins.contains(target) ? .openKnownServer : .requireConsent
  }
}

/// Why a scheme, host or port does not form a usable server origin.
nonisolated public enum ServerOriginError: Error, Equatable, Sendable {
  case unsupportedScheme(String)
  case missingHost
  case invalidHost(String)
  case invalidPort(String)
  case credentialsNotAllowed
}

/// An http(s) origin: scheme, lowercased host and non-default port, as in WHATWG `URL.origin`.
nonisolated public struct ServerOrigin: Hashable, Sendable, CustomStringConvertible {
  /// The origin scheme.
  public enum Scheme: String, Hashable, Sendable {
    case http
    case https

    /// The port that is omitted from a serialized origin.
    public var defaultPort: Int { self == .http ? 80 : 443 }
  }

  /// Hosts that run on this machine. They default to `http`, everything else to `https`.
  public static let loopbackHosts: Set<String> = ["localhost", "127.0.0.1", "[::1]"]

  /// The scheme.
  public let scheme: Scheme
  /// Lowercased host; IPv6 literals keep their brackets, for example `[::1]`.
  public let host: String
  /// Explicit port, or `nil` when it is the scheme's default.
  public let port: Int?

  /// Validates and normalizes an origin.
  public init(scheme: Scheme, host: String, port: Int? = nil) throws(ServerOriginError) {
    self.scheme = scheme
    self.host = try OriginGrammar.normalizedHost(host)
    if let port {
      guard (0...65_535).contains(port) else { throw .invalidPort(String(port)) }
      self.port = port == scheme.defaultPort ? nil : port
    } else {
      self.port = nil
    }
  }

  /// The origin of an absolute http(s) URL. Paths, queries and fragments are ignored.
  public init(url: URL) throws(ServerOriginError) {
    let rawScheme = url.scheme?.lowercased() ?? ""
    guard let scheme = Scheme(rawValue: rawScheme) else { throw .unsupportedScheme(rawScheme) }
    guard url.user(percentEncoded: true) == nil, url.password(percentEncoded: true) == nil else {
      throw .credentialsNotAllowed
    }
    guard var host = url.host(percentEncoded: true), !host.isEmpty else { throw .missingHost }
    if host.contains(":"), !host.hasPrefix("[") { host = "[\(host)]" }
    try self.init(scheme: scheme, host: host, port: url.port)
  }

  /// Parses a serialized origin such as `https://example.com:8443`.
  public init(serialized: String) throws(ServerOriginError) {
    guard let separator = serialized.range(of: "://") else { throw .unsupportedScheme(serialized) }
    let rawScheme = serialized[..<separator.lowerBound].lowercased()
    guard let scheme = Scheme(rawValue: rawScheme) else { throw .unsupportedScheme(rawScheme) }
    var authority = serialized[separator.upperBound...]
    if authority.hasSuffix("/") { authority = authority.dropLast() }
    let (host, port) = try OriginGrammar.splitAuthority(authority)
    try self.init(scheme: scheme, host: host, port: port)
  }

  /// Whether the host is this machine.
  public var isLoopback: Bool { Self.loopbackHosts.contains(host) }
  /// `host[:port]`, the form a deep link carries and a server label shows.
  public var authority: String { port.map { "\(host):\($0)" } ?? host }
  /// `scheme://host[:port]` with no trailing slash, matching WHATWG `URL.origin`.
  public var serialized: String { "\(scheme.rawValue)://\(authority)" }
  /// The origin as a URL with an empty path. `nil` only if Foundation rejects a validated host.
  public var url: URL? { URL(string: serialized) }
  /// The serialized origin.
  public var description: String { serialized }

  /// The scheme a schemeless `host[:port]` gets: `http` for loopback, otherwise `https`.
  public static func inferredScheme(forHost normalizedHost: String) -> Scheme {
    loopbackHosts.contains(normalizedHost) ? .http : .https
  }
}

extension ServerOrigin: Codable {
  /// Decodes a serialized origin string.
  nonisolated public init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    let raw = try container.decode(String.self)
    do { try self.init(serialized: raw) } catch {
      throw DecodingError.dataCorruptedError(
        in: container, debugDescription: "Invalid server origin \(raw): \(error)")
    }
  }

  /// Encodes the serialized origin string.
  nonisolated public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(serialized)
  }
}

nonisolated enum OriginGrammar {
  static func splitAuthority(_ authority: Substring) throws(ServerOriginError) -> (String, Int?) {
    guard !authority.isEmpty else { throw .missingHost }
    guard !authority.contains("@") else { throw .credentialsNotAllowed }
    let host: Substring
    let portText: Substring?
    if authority.hasPrefix("[") {
      guard let close = authority.firstIndex(of: "]") else { throw .invalidHost(String(authority)) }
      host = authority[...close]
      let rest = authority[authority.index(after: close)...]
      if rest.isEmpty {
        portText = nil
      } else if rest.hasPrefix(":") {
        portText = rest.dropFirst()
      } else {
        throw .invalidHost(String(authority))
      }
    } else if let colon = authority.firstIndex(of: ":") {
      host = authority[..<colon]
      portText = authority[authority.index(after: colon)...]
    } else {
      host = authority
      portText = nil
    }
    return (String(host), try parsePort(portText))
  }

  static func parsePort(_ text: Substring?) throws(ServerOriginError) -> Int? {
    guard let text, !text.isEmpty else { return nil }
    guard text.count <= 5, text.allSatisfy(\.isASCIIDigit), let value = Int(text), value <= 65_535
    else { throw .invalidPort(String(text)) }
    return value
  }

  static func normalizedHost(_ raw: String) throws(ServerOriginError) -> String {
    guard !raw.isEmpty else { throw .missingHost }
    // Reject non-ASCII before case folding so scalars like KELVIN SIGN cannot map to ASCII.
    guard raw.unicodeScalars.allSatisfy(\.isASCII) else { throw .invalidHost(raw) }
    let host = raw.lowercased()
    if host.hasPrefix("[") {
      let inner = host.dropFirst().dropLast()
      guard host.hasSuffix("]"), inner.contains(":"),
        inner.allSatisfy({ $0.isHexDigit || $0 == ":" || $0 == "." })
      else { throw .invalidHost(raw) }
      return host
    }
    guard host.allSatisfy(\.isASCIIHostCharacter), !host.hasPrefix("."), !host.contains("..") else {
      throw .invalidHost(raw)
    }
    try rejectAmbiguousNumericHost(host, raw: raw)
    return host
  }

  private static func rejectAmbiguousNumericHost(_ host: String, raw: String)
    throws(ServerOriginError)
  {
    let labels = host.split(separator: ".", omittingEmptySubsequences: false)
    let trimmed = labels.last?.isEmpty == true ? labels.dropLast() : labels[...]
    guard let last = trimmed.last else { throw .invalidHost(raw) }
    let lastIsNumeric =
      last.allSatisfy(\.isASCIIDigit)
      || (last.lowercased().hasPrefix("0x") && last.dropFirst(2).allSatisfy(\.isHexDigit))
    guard lastIsNumeric else { return }
    guard trimmed.count == 4, labels.count == 4,
      trimmed.allSatisfy({ label in
        !label.isEmpty && label.count <= 3 && label.allSatisfy(\.isASCIIDigit)
          && (label == "0" || !label.hasPrefix("0")) && (Int(label) ?? 256) <= 255
      })
    else { throw .invalidHost(raw) }
  }
}

nonisolated extension Character {
  var isASCIIDigit: Bool { isASCII && isNumber }

  var isASCIIHostCharacter: Bool {
    guard isASCII, let scalar = unicodeScalars.first else { return false }
    switch scalar {
    case "a"..."z", "0"..."9", "-", ".", "_": return true
    default: return false
    }
  }
}

nonisolated extension DeepLinkRoute {
  /// The in-app route of a web link on `server`, so links to the connected server open in-app.
  public init?(webURL: URL, server: URL) {
    guard let target = Self.origin(webURL), target == Self.origin(server),
      var components = Self.components(webURL)
    else { return nil }
    var mount = server.path(percentEncoded: true)
    while mount.hasSuffix("/") { mount.removeLast() }
    let path = components.percentEncodedPath
    guard mount.isEmpty || path == mount || path.hasPrefix("\(mount)/") else { return nil }
    components.percentEncodedPath = String(path.dropFirst(mount.count))
    components.scheme = OmnigentDeepLink.scheme
    // The origin was matched above; the link parser only reads the path and query.
    components.host = "localhost"
    components.port = nil
    components.fragment = nil
    guard let link = components.string, let route = try? OmnigentDeepLink(parsing: link).route
    else { return nil }
    if case .register = route { return nil }
    if case .file = route {
      let selector = Self.components(server)?.queryItems?.filter { $0.name == "o" } ?? []
      guard (components.queryItems?.filter { $0.name == "o" } ?? []) == selector else { return nil }
    }
    self = route
  }

  /// The mobile QR destination for a canonical web session URL.
  public static func mobileShareURL(session: URL, file: String? = nil) -> URL? {
    let segments = session.path(percentEncoded: true).split(separator: "/").suffix(2)
    guard let origin = Self.origin(session), segments.count == 2, segments.first == "c",
      var link = URLComponents(string: "\(OmnigentDeepLink.scheme)://\(origin.authority)")
    else { return nil }
    link.percentEncodedPath = "/" + segments.joined(separator: "/")
    if let file {
      guard isWorkspaceFile(file),
        let query = fileQuery(file, extra: URLQueryItem(name: "fullscreen", value: "1"))
      else { return nil }
      link.percentEncodedQuery = query
    }
    return link.url
  }

  /// A shareable comment link under the owning session's web URL.
  public static func fileCommentURL(session: URL, path: String, commentID: String) -> URL? {
    guard isWorkspaceFile(path), !commentID.isEmpty, var url = components(session),
      let appended = fileQuery(path, extra: URLQueryItem(name: "comment", value: commentID))
    else { return nil }
    url.percentEncodedQuery = [url.percentEncodedQuery, appended].compactMap(\.self)
      .filter { !$0.isEmpty }.joined(separator: "&")
    return url.url
  }

  private static func components(_ url: URL) -> URLComponents? {
    URLComponents(url: url, resolvingAgainstBaseURL: false)
  }

  private static func fileQuery(_ path: String, extra: URLQueryItem) -> String? {
    // Match URLSearchParams: a space is +, a literal plus is %2B, and slashes are encoded.
    let allowed = CharacterSet(
      charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789*-._ ")
    guard let file = path.addingPercentEncoding(withAllowedCharacters: allowed),
      let value = extra.value?.addingPercentEncoding(withAllowedCharacters: allowed)
    else { return nil }
    return "file=\(file)&\(extra.name)=\(value)".replacingOccurrences(of: " ", with: "+")
  }

  static func isWorkspaceFile(_ path: String) -> Bool {
    let parts = path.split(separator: "/")
    return !path.hasPrefix("/") && !parts.contains("..") && parts.contains(where: { $0 != "." })
      && path.utf8.count <= 4096
      && !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
  }

  private static func origin(_ url: URL) -> ServerOrigin? {
    guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
    return try? ServerOrigin(url: url)
  }
}
