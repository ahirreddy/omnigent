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
    case .conversation(let id), .message(let id, _), .file(let id, _, _): "/c/\(id)"
    case .register: "/register"
    case .page(let page): "/\(page.rawValue)"
    case .automation(let id): "/tasks/\(id)"
    case .workflow(let id): "/workflows/\(id)"
    case .canvas(_, let id): id.map { "/canvas/c/\($0)" } ?? "/canvas"
    case .extensionPage(let ext, let route): "/extensions/\(ext)/\(route)"
    case .settings(let section): section.map { "/settings/\($0)" } ?? "/settings"
    case .approval(let id, let elicitationID): "/approve/\(id)/\(elicitationID)"
    }
  }
  /// The session the route shows, if any.
  public var sessionID: String? {
    switch self {
    case .conversation(let id), .message(let id, _), .file(let id, _, _), .approval(let id, _): id
    default: nil
    }
  }
  /// Whether a window opens the route while still signing in, as an invite must.
  public var appliesBeforeSignIn: Bool { if case .register = self { true } else { false } }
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
    let after = trimmed[trimmed.index(after: colon)...]
    guard after.hasPrefix("//") else { throw .missingHost }
    let body = after.dropFirst(2)
    let auth = body.prefix { !"/#?".contains($0) }
    guard !auth.isEmpty else { throw .missingHost }
    let rest = body.dropFirst(auth.count)
    let path = rest.prefix { !"#?".contains($0) }
    let tail = rest.dropFirst(path.count)
    let query = tail.hasPrefix("?") ? tail.dropFirst().prefix { $0 != "#" } : ""
    do {
      let (host, port) = try OriginGrammar.splitAuthority(auth)
      let norm = try OriginGrammar.normalizedHost(host)
      origin = try ServerOrigin(
        scheme: ServerOrigin.inferredScheme(forHost: norm), host: norm, port: port)
    } catch { throw .invalidOrigin(error) }
    route = try Self.parseRoute(path, query: query)
    acknowledgment = try Self.acknowledgment(query)
  }
  private static func parseRoute(_ path: Substring, query: Substring) throws(DeepLinkError)
    -> DeepLinkRoute
  {
    if path.isEmpty || path == "/" { return .home }
    var segs = path.split(separator: "/", omittingEmptySubsequences: false)
    if segs.last?.isEmpty == true { segs.removeLast() }
    guard segs.first?.isEmpty == true, segs.count >= 2 else { throw .unsupportedPath(String(path)) }
    let resolved: DeepLinkRoute? =
      switch (segs.count, segs[1]) {
      case (2, "register"): nonEmptyQuery("invite", in: query).map { .register(invite: $0) }
      case (2, let name):
        DeepLinkPage(rawValue: String(name)).map { page in
          page == .canvas
            ? nonEmptyQuery("canvas", in: query).map { .canvas(board: $0, sessionID: nil) }
              ?? .page(page)
            : .page(page)
        }
      case (2...4, "settings"):
        // `/settings/harnesses/<harness>` opens the section; the harness is not addressable.
        segs.count == 2
          ? .settings(section: nil)
          : (!segs[2].isEmpty && segs[2].allSatisfy { $0.isLetter || $0 == "-" }
            ? .settings(section: String(segs[2])) : nil)
      case (3, "tasks"): identifier(segs[2]).map { .automation(id: $0) }
      case (3, "workflows"): identifier(segs[2]).map { .workflow(id: $0) }
      case (3, "c"):
        identifier(segs[2]).map { id in
          if let file = queryValue("file", in: query), DeepLinkRoute.isWorkspaceFile(file) {
            return .file(sessionID: id, path: file, commentID: nonEmptyQuery("comment", in: query))
          }
          return nonEmptyQuery("message", in: query).map { .message(sessionID: id, messageID: $0) }
            ?? .conversation(sessionID: id)
        }
      case (4, "canvas") where segs[2] == "c":
        identifier(segs[3]).map {
          .canvas(board: nonEmptyQuery("canvas", in: query), sessionID: $0)
        }
      case (4, "approve"):
        identifier(segs[2]).flatMap { sid in
          identifier(segs[3]).map { .approval(sessionID: sid, elicitationID: $0) }
        }
      case (4, "extensions"):
        identifier(segs[2]).flatMap { ext in
          ext.contains(".")
            ? identifier(segs[3]).map { .extensionPage(extensionID: ext, route: $0) } : nil
        }
      default: nil
      }
    guard let resolved else { throw .unsupportedPath(String(path)) }
    return resolved
  }
  private static func identifier(_ seg: Substring) -> String? {
    guard let id = percentDecoded(seg), !id.isEmpty, !id.contains("/"),
      id.unicodeScalars.allSatisfy({ $0.value >= 0x20 })
    else { return nil }
    return id
  }
  private static func acknowledgment(_ query: Substring) throws(DeepLinkError)
    -> DeepLinkAcknowledgment?
  {
    let raw = queryValues("desktop_ack", in: query)
    guard !raw.isEmpty else { return nil }
    var vals: [String] = []
    for enc in raw {
      guard let enc else {
        vals.append("")
        continue
      }
      guard let dec = formDecoded(enc) else { throw .invalidAcknowledgment(String(enc)) }
      vals.append(dec)
    }
    guard vals.count == 1 else { throw .invalidAcknowledgment("duplicate desktop_ack") }
    let parts = vals[0].split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 2, (1...5).contains(parts[0].count), parts[0].first != "0",
      parts[0].allSatisfy(\.isASCIIDigit), let port = Int(parts[0]), port <= 65_535,
      parts[1].count == 64,
      parts[1].unicodeScalars.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) })
    else { throw .invalidAcknowledgment(vals[0]) }
    return DeepLinkAcknowledgment(port: port, nonce: String(parts[1]))
  }
  private static func queryValues(_ name: String, in query: Substring) -> [Substring?] {
    query.split(separator: "&").compactMap { pair in
      let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
      return parts.first.flatMap(formDecoded) == name ? parts.dropFirst().first : nil
    }
  }
  private static func queryValue(_ name: String, in query: Substring) -> String? {
    queryValues(name, in: query).first.map { $0.flatMap(formDecoded) ?? "" }
  }
  private static func nonEmptyQuery(_ name: String, in query: Substring) -> String? {
    queryValue(name, in: query).flatMap { $0.isEmpty ? nil : $0 }
  }
  private static func formDecoded(_ text: Substring) -> String? {
    percentDecoded(Substring(text.replacing("+", with: " ")))
  }
  private static func percentDecoded(_ text: Substring) -> String? {
    var (bytes, utf8): ([UInt8], Substring.UTF8View) = ([], text.utf8[...])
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
    let str = Substring(self)
    let kept: (Character) -> Bool = { !$0.unicodeScalars.allSatisfy { $0.value <= 0x20 } }
    guard let first = str.firstIndex(where: kept), let last = str.lastIndex(where: kept) else {
      return ""
    }
    return str[first...last]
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
    (self.id, self.origin, self.isReady) = (id, origin, isReady)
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
nonisolated public struct ServerOrigin: Hashable, Sendable, CustomStringConvertible, Codable {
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
    (self.scheme, self.host) = (scheme, try OriginGrammar.normalizedHost(host))
    if let port {
      guard (0...65_535).contains(port) else { throw .invalidPort(String(port)) }
      self.port = port == scheme.defaultPort ? nil : port
    } else {
      self.port = nil
    }
  }
  /// The origin of an absolute http(s) URL. Paths, queries and fragments are ignored.
  public init(url: URL) throws(ServerOriginError) {
    let raw = url.scheme?.lowercased() ?? ""
    guard let scheme = Scheme(rawValue: raw) else { throw .unsupportedScheme(raw) }
    guard url.user(percentEncoded: true) == nil, url.password(percentEncoded: true) == nil else {
      throw .credentialsNotAllowed
    }
    guard var host = url.host(percentEncoded: true), !host.isEmpty else { throw .missingHost }
    if host.contains(":"), !host.hasPrefix("[") { host = "[\(host)]" }
    try self.init(scheme: scheme, host: host, port: url.port)
  }
  /// Parses a serialized origin such as `https://example.com:8443`.
  public init(serialized: String) throws(ServerOriginError) {
    guard let sep = serialized.range(of: "://") else { throw .unsupportedScheme(serialized) }
    let raw = serialized[..<sep.lowerBound].lowercased()
    guard let scheme = Scheme(rawValue: raw) else { throw .unsupportedScheme(raw) }
    let rest = serialized[sep.upperBound...]
    let (host, port) = try OriginGrammar.splitAuthority(
      rest.hasSuffix("/") ? rest.dropLast() : rest)
    try self.init(scheme: scheme, host: host, port: port)
  }
  /// Decodes a serialized origin string.
  public init(from decoder: any Decoder) throws {
    let box = try decoder.singleValueContainer()
    let raw = try box.decode(String.self)
    do { try self.init(serialized: raw) } catch {
      throw DecodingError.dataCorruptedError(
        in: box, debugDescription: "Invalid server origin \(raw): \(error)")
    }
  }
  /// Encodes the serialized origin string.
  public func encode(to encoder: any Encoder) throws {
    var box = encoder.singleValueContainer()
    try box.encode(serialized)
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

nonisolated enum OriginGrammar {
  static func splitAuthority(_ auth: Substring) throws(ServerOriginError) -> (String, Int?) {
    guard !auth.isEmpty else { throw .missingHost }
    guard !auth.contains("@") else { throw .credentialsNotAllowed }
    let (host, portText): (Substring, Substring?)
    if auth.hasPrefix("[") {
      guard let close = auth.firstIndex(of: "]") else { throw .invalidHost(String(auth)) }
      let rest = auth[auth.index(after: close)...]
      guard rest.isEmpty || rest.hasPrefix(":") else { throw .invalidHost(String(auth)) }
      (host, portText) = (auth[...close], rest.isEmpty ? nil : rest.dropFirst())
    } else if let colon = auth.firstIndex(of: ":") {
      (host, portText) = (auth[..<colon], auth[auth.index(after: colon)...])
    } else {
      (host, portText) = (auth, nil)
    }
    guard let portText, !portText.isEmpty else { return (String(host), nil) }
    guard portText.count <= 5, portText.allSatisfy(\.isASCIIDigit), let val = Int(portText),
      val <= 65_535
    else { throw .invalidPort(String(portText)) }
    return (String(host), val)
  }
  static func normalizedHost(_ raw: String) throws(ServerOriginError) -> String {
    // Reject non-ASCII before case folding so scalars like KELVIN SIGN cannot map to ASCII.
    guard !raw.isEmpty else { throw .missingHost }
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
    let labels = host.split(separator: ".", omittingEmptySubsequences: false)
    let trimmed = labels.last?.isEmpty == true ? labels.dropLast() : labels[...]
    guard let last = trimmed.last else { throw .invalidHost(raw) }
    let numeric =
      last.allSatisfy(\.isASCIIDigit)
      || (last.hasPrefix("0x") && last.dropFirst(2).allSatisfy(\.isHexDigit))
    if numeric {
      guard trimmed.count == 4, labels.count == 4,
        trimmed.allSatisfy({
          !$0.isEmpty && $0.count <= 3 && $0.allSatisfy(\.isASCIIDigit)
            && ($0 == "0" || !$0.hasPrefix("0")) && (Int($0) ?? 256) <= 255
        })
      else { throw .invalidHost(raw) }
    }
    return host
  }
}

nonisolated extension Character {
  var isASCIIDigit: Bool { isASCII && isNumber }
  var isASCIIHostCharacter: Bool {
    guard isASCII, let scalar = unicodeScalars.first else { return false }
    return ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar)
      || scalar == "-" || scalar == "." || scalar == "_"
  }
}

nonisolated extension DeepLinkRoute {
  /// The in-app route of a web link on `server`, so links to the connected server open in-app.
  public init?(webURL: URL, server: URL) {
    guard let target = try? ServerOrigin(url: webURL), target == (try? ServerOrigin(url: server)),
      var comps = URLComponents(url: webURL, resolvingAgainstBaseURL: false)
    else { return nil }
    var mount = server.path(percentEncoded: true)
    while mount.hasSuffix("/") { mount.removeLast() }
    let path = comps.percentEncodedPath
    guard mount.isEmpty || path == mount || path.hasPrefix("\(mount)/") else { return nil }
    // The origin was matched above; the link parser only reads the path and query.
    (comps.percentEncodedPath, comps.scheme, comps.host, comps.port, comps.fragment) =
      (String(path.dropFirst(mount.count)), OmnigentDeepLink.scheme, "localhost", nil, nil)
    guard let link = comps.string, let route = try? OmnigentDeepLink(parsing: link).route else {
      return nil
    }
    if case .register = route { return nil }
    if case .file = route {
      let sel =
        URLComponents(url: server, resolvingAgainstBaseURL: false)?.queryItems?.filter {
          $0.name == "o"
        } ?? []
      guard (comps.queryItems?.filter { $0.name == "o" } ?? []) == sel else { return nil }
    }
    self = route
  }
  /// The mobile QR destination for a canonical web session URL.
  public static func mobileShareURL(session: URL, file: String? = nil) -> URL? {
    let segs = session.path(percentEncoded: true).split(separator: "/").suffix(2)
    guard let origin = try? ServerOrigin(url: session), segs.count == 2, segs.first == "c",
      var link = URLComponents(string: "\(OmnigentDeepLink.scheme)://\(origin.authority)")
    else { return nil }
    link.percentEncodedPath = "/" + segs.joined(separator: "/")
    if let file {
      guard isWorkspaceFile(file), let query = fileQuery(file, key: "fullscreen", value: "1") else {
        return nil
      }
      link.percentEncodedQuery = query
    }
    return link.url
  }
  /// A shareable comment link under the owning session's web URL.
  public static func fileCommentURL(session: URL, path: String, commentID: String) -> URL? {
    guard isWorkspaceFile(path), !commentID.isEmpty,
      var url = URLComponents(url: session, resolvingAgainstBaseURL: false),
      let appended = fileQuery(path, key: "comment", value: commentID)
    else { return nil }
    url.percentEncodedQuery = [url.percentEncodedQuery, appended].compactMap(\.self)
      .filter { !$0.isEmpty }.joined(separator: "&")
    return url.url
  }
  private static func fileQuery(_ path: String, key: String, value: String) -> String? {
    // Match URLSearchParams: a space is +, a literal plus is %2B, and slashes are encoded.
    let ok = CharacterSet(
      charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789*-._ ")
    guard let file = path.addingPercentEncoding(withAllowedCharacters: ok),
      let val = value.addingPercentEncoding(withAllowedCharacters: ok)
    else { return nil }
    return "file=\(file)&\(key)=\(val)".replacingOccurrences(of: " ", with: "+")
  }
  static func isWorkspaceFile(_ path: String) -> Bool {
    let parts = path.split(separator: "/")
    return !path.hasPrefix("/") && !parts.contains("..") && parts.contains { $0 != "." }
      && path.utf8.count <= 4096
      && !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
  }
}
