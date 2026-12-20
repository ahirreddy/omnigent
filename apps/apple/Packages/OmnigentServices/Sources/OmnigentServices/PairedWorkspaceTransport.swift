public import Foundation
public import OmnigentCoreFFI
import OmnigentPlatform

/// Account metadata supplied by the Mac that authenticated the pairing.
public struct PairedWorkspaceIdentity: Codable, Sendable, Equatable {
  private let baseURL: String
  private let name: String?
  private let userID: String
  private let accountID: String
  private let mode: String
  private let unsupportedMode: String?
  /// Older sharing hosts omit this capability.
  public let sandboxChromeProvider: String?

  /// Copies the display and account identity fields from the core.
  public init(server: ConnectedServer, sandboxChromeProvider: String? = nil) {
    self.sandboxChromeProvider = sandboxChromeProvider
    baseURL = server.baseUrl
    name = server.serverName
    userID = server.userId
    accountID = server.accountId
    if case .unsupported(let value) = server.mode {
      unsupportedMode = value
    } else {
      unsupportedMode = nil
    }
    mode =
      switch server.mode {
      case .localSingleUser: "localSingleUser"
      case .accounts: "accounts"
      case .oidc: "oidc"
      case .proxy: "proxy"
      case .unsupported: "unsupported"
      }
  }

  /// The signed-in identity to use for this phone workspace.
  public var connectedServer: ConnectedServer {
    let authentication: AuthenticationMode =
      switch mode {
      case "localSingleUser": .localSingleUser
      case "accounts": .accounts
      case "oidc": .oidc
      case "proxy": .proxy
      default: .unsupported(mode: unsupportedMode ?? mode)
      }
    return ConnectedServer(
      baseUrl: baseURL, serverName: name, userId: userID, accountId: accountID, mode: authentication
    )
  }
}

/// Origin-free request sent over one authenticated sharing connection.
public struct PairedTransportRequest: Codable, Sendable {
  /// The upstream protocol selected by the phone's core.
  public enum Kind: String, Codable, Sendable {
    case http, events, socket
  }

  let kind: Kind
  private let method: String
  private let route: String
  private let headers: [PairedTransportHeader]
  let bodyLength: Int?

  init(request: HttpRequest, kind: Kind, serverURL: URL) throws {
    guard let url = URL(string: request.url, encodingInvalidCharacters: false),
      PhoneRelayLink.origin(for: url) == PhoneRelayLink.origin(for: serverURL),
      url.scheme?.lowercased() == (kind == .socket ? "wss" : "https"),
      url.fragment == nil, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
    else { throw PairedTransportError.invalidRequest }
    self.kind = kind
    method = request.method
    route = parts.percentEncodedPath + (parts.percentEncodedQuery.map { "?" + $0 } ?? "")
    headers = request.headers.filter {
      PairedTransportHeader.requestNames.contains($0.name.lowercased())
    }
    .map(PairedTransportHeader.init)
    bodyLength = request.body?.count
    _ = try unsignedRequest(serverURL: serverURL)
  }

  /// Rebuild the authority from the selected Mac workspace even for a hand-crafted frame.
  func unsignedRequest(serverURL: URL) throws -> HttpRequest {
    guard
      let base = URLComponents(url: serverURL, resolvingAgainstBaseURL: false),
      var parts = URLComponents(string: route),
      parts.scheme == nil, parts.host == nil, parts.fragment == nil, route.hasPrefix("/"),
      !route.hasPrefix("//"), route.utf8.count <= 32 * 1024,
      validPath(parts.percentEncodedPath, mount: base.percentEncodedPath),
      parts.queryItems?.contains(where: { Self.privateQueryNames.contains($0.name.lowercased()) })
        != true,
      headers.count <= 32, headers.allSatisfy(\.isValidRequestHeader),
      (0...PairedWorkspaceChannel.httpBodyLimit).contains(bodyLength ?? 0),
      ["GET", "HEAD", "POST", "PUT", "PATCH", "DELETE"].contains(method),
      kind == .http || (method == "GET" && bodyLength == nil)
    else { throw PairedTransportError.invalidRequest }
    parts.scheme = kind == .socket ? "wss" : "https"
    parts.host = base.host
    parts.port = base.port
    guard let url = parts.url,
      PhoneRelayLink.origin(for: url) == PhoneRelayLink.origin(for: serverURL)
    else { throw PairedTransportError.invalidRequest }
    return HttpRequest(
      method: method, url: url.absoluteString, headers: headers.map(\.httpHeader),
      body: bodyLength == nil ? nil : Data())
  }

  func readsWorkspaceFiles(on serverURL: URL) -> Bool {
    guard kind == .http, method == "GET",
      let path = URLComponents(string: route)?.percentEncodedPath
    else { return false }
    let mountCount = serverURL.pathComponents.filter { $0 != "/" }.count
    let parts = Array(path.split(separator: "/").dropFirst(mountCount))
    return parts.count >= 7 && parts[0] == "v1" && parts[1] == "sessions" && parts[3] == "resources"
      && parts[4] == "environments" && parts[6] == "filesystem"
  }

  private static let privateQueryNames: Set<String> = [
    "o", "authorization", "token", "access_token", "refresh_token", "id_token", "api_key",
    "password",
  ]

  private func validPath(_ path: String, mount: String) -> Bool {
    let prefix = mount.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    guard prefix.isEmpty || path.hasPrefix("/" + prefix + "/") else { return false }
    let segments = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
    return segments.allSatisfy { segment in
      guard let value = segment.removingPercentEncoding else { return false }
      return !value.isEmpty && value != "." && value != ".."
        && !value.contains(where: { "/\\%?#".contains($0) || $0.isNewline })
        && !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }
  }
}

struct PairedTransportHeader: Codable, Sendable {
  let name: String
  let value: String

  init(_ header: HttpHeader) {
    name = header.name
    value = header.value
  }

  var httpHeader: HttpHeader { HttpHeader(name: name, value: value) }

  static let requestNames: Set<String> = [
    "accept", "content-type", "connect-protocol-version", "if-match", "if-none-match", "range",
    "last-event-id",
    "x-omnigent-timezone", "x-omnigent-background-session-titles",
    "x-omnigent-codex-goal-read", "x-omnigent-hold-when-host-offline",
  ]

  var isValidRequestHeader: Bool {
    Self.requestNames.contains(name.lowercased()) && value.utf8.count <= 8192
      && !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
  }

  static func response(_ headers: [HttpHeader]) -> [Self] {
    let names = [
      "content-type", "content-length", "content-disposition", "content-range", "accept-ranges",
      "etag", "last-modified", "retry-after", "x-omnigent-file-scope",
    ]
    return headers.filter { names.contains($0.name.lowercased()) }.map(Self.init)
  }
}

/// Both peers write complete length-prefixed frames. Only sockets accept inbound frames after opening.
enum PairedTransportFrame: Codable, Sendable {
  case response(status: UInt16, headers: [PairedTransportHeader])
  case bytes(Data)
  case finished
  case opened
  case text(PairedSocketText)
  case binary(Data)
  case closed(code: UInt16, reason: String)
  case rejected(status: UInt16)
  case failure(String)

  static func text(_ value: String) -> Self { .text(PairedSocketText(value)) }
}

/// JSON escaping can expand a terminal control byte sixfold. Bound its wire size just like binary frames.
struct PairedSocketText: Codable, Sendable {
  let value: String
  init(_ value: String) { self.value = value }

  init(from decoder: any Decoder) throws {
    let data = try decoder.singleValueContainer().decode(Data.self)
    guard data.count <= URLSessionWebSocketTransport.maximumMessageSize,
      let text = String(data: data, encoding: .utf8)
    else { throw PairedTransportError.invalidFrame }
    value = text
  }

  func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(Data(value.utf8))
  }
}

enum PairedTransportError: LocalizedError {
  case invalidRequest, invalidFrame
  var errorDescription: String? {
    switch self {
    case .invalidRequest: "The request is outside the shared workspace."
    case .invalidFrame: "The paired device sent an unexpected transport frame."
    }
  }
}
