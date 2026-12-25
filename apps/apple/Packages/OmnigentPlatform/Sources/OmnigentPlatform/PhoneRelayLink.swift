import CryptoKit
public import Foundation
public import Network
import Security

/// Camera-scanned capability for one Mac sharing one upstream server.
public nonisolated struct PhoneRelayLink: Sendable, Equatable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  /// Prefix identifying a network-only relay QR payload.
  public static let qrPrefix = "Omnigent Phone Relay 1 "
  /// Prefix identifying a signed-in workspace sharing QR payload.
  public static let workspacePrefix = "Omnigent Paired Workspace 1 "
  /// Whether the pairing shares the Mac's signed-in workspace account.
  public let sharesAccount: Bool
  /// Upstream server URL including application path.
  public let serverURL: URL
  /// Mac host or LAN address.
  public let host: String
  /// Assigned local TCP listener port.
  public let port: UInt16
  /// Optional Bonjour identifier for nearby discovery.
  public let nearbyID: UUID?
  /// Pre-shared 256-bit TLS secret.
  public let key: Data
  /// Complete QR text payload including the secret.
  public let qrText: String
  /// Log-safe description omitting secret material.
  public var description: String { "Omnigent phone relay" }
  /// Debugger summary omitting secret material.
  public var debugDescription: String { description }
  /// Validation errors when constructing or scanning a pairing link.
  public enum LinkError: LocalizedError {
    case invalidLink, unsupportedServer
    /// User-facing guidance for the error.
    public var errorDescription: String? {
      switch self {
      case .invalidLink: "The Mac sharing code is invalid. Scan a new code in Omnigent."
      case .unsupportedServer:
        "Mac sharing requires an HTTPS server with a fully qualified DNS name."
      }
    }
  }
  private struct Payload: Codable {
    let server, host: String
    let port: UInt16
    let key: Data
    let nearbyID: UUID?
  }
  /// Creates a pairing offer for an eligible server and local listener.
  public init(
    serverURL: URL, host: String, port: UInt16, key: Data, sharesAccount: Bool = false,
    nearbyID: UUID? = nil
  ) throws {
    guard Self.supportsUpstream(serverURL) else { throw LinkError.unsupportedServer }
    guard sharesAccount || nearbyID == nil, port != 0, key.count == 32, Self.isLANHost(host)
    else { throw LinkError.invalidLink }
    (self.sharesAccount, self.serverURL, self.host, self.port, self.nearbyID, self.key) = (
      sharesAccount, serverURL, host, port, nearbyID, key
    )
    let data = try JSONEncoder().encode(
      Payload(
        server: serverURL.absoluteString, host: host, port: port, key: key, nearbyID: nearbyID))
    let text = (sharesAccount ? Self.workspacePrefix : Self.qrPrefix) + data.base64EncodedString()
    guard text.utf8.count <= 2048 else { throw LinkError.invalidLink }
    qrText = text
  }
  /// Decodes and validates a scanned QR string.
  public init(scanned: String) throws {
    let shared = scanned.hasPrefix(Self.workspacePrefix)
    let prefix = shared ? Self.workspacePrefix : Self.qrPrefix
    guard scanned.utf8.count <= 2048, scanned.hasPrefix(prefix),
      let data = Data(base64Encoded: String(scanned.dropFirst(prefix.count)))
    else { throw LinkError.invalidLink }
    let payload: Payload
    do { payload = try JSONDecoder().decode(Payload.self, from: data) } catch {
      throw LinkError.invalidLink
    }
    guard let url = URL(string: payload.server, encodingInvalidCharacters: false) else {
      throw LinkError.invalidLink
    }
    try self.init(
      serverURL: url, host: payload.host, port: payload.port, key: payload.key,
      sharesAccount: shared, nearbyID: payload.nearbyID)
  }
  /// Compares endpoints, sharing mode, and session secret.
  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.serverURL == rhs.serverURL && lhs.host == rhs.host && lhs.port == rhs.port
      && lhs.key == rhs.key && lhs.sharesAccount == rhs.sharesAccount
      && lhs.nearbyID == rhs.nearbyID
  }
  /// Returns whether `url` is an eligible HTTPS FQDN upstream for Mac sharing.
  public static func supportsUpstream(_ url: URL) -> Bool {
    guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
      parts.scheme?.lowercased() == "https", let host = url.host()?.lowercased(),
      parts.user == nil, parts.password == nil, parts.fragment == nil,
      parts.port.map({ (1...65535).contains($0) }) ?? true
    else { return false }
    if let items = parts.queryItems {
      guard items.count == 1, items[0].name == "o", let id = items[0].value, !id.isEmpty,
        id.utf8.allSatisfy({ (48...57).contains($0) })
      else { return false }
    }
    let labels = dnsLabels(host)
    guard labels.count >= 2, let last = labels.last,
      !["local", "localhost", "localdomain"].contains(last),
      last.utf8.contains(where: { (97...122).contains($0) })
    else { return false }
    return !labels.allSatisfy {
      $0.hasPrefix("0x") ? $0.dropFirst(2).allSatisfy(\.isHexDigit) : $0.allSatisfy(\.isNumber)
    }
  }
  /// Canonical HTTPS origin shared by HTTPS and WSS requests to `url`.
  public static func origin(for url: URL) -> String? {
    guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
      let scheme = parts.scheme?.lowercased(), ["https", "wss"].contains(scheme),
      var name = parts.host?.lowercased(), !name.isEmpty,
      parts.user == nil, parts.password == nil
    else { return nil }
    if name.contains(":") && !name.hasPrefix("[") { name = "[\(name)]" }
    let port = parts.port ?? 443
    guard (1...65535).contains(port) else { return nil }
    return "https://\(name)\(port == 443 ? "" : ":\(port)")"
  }
  /// Generates a random 256-bit pre-shared pairing key.
  public static func generateKey() throws -> Data {
    unsafe SymmetricKey(size: .bits256).withUnsafeBytes { unsafe Data($0) }
  }
  /// Builds TLS 1.2 ECDHE-PSK options authenticating both peers with ``key``.
  public func tlsOptions() -> NWProtocolTLS.Options {
    let tls = NWProtocolTLS.Options()
    let options = tls.securityProtocolOptions
    sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
    sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
    sec_protocol_options_set_verify_block(options, { _, _, complete in complete(false) }, .global())
    guard
      let suite = tls_ciphersuite_t(rawValue: UInt16(TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256))
    else { return tls }
    sec_protocol_options_append_tls_ciphersuite(options, suite)
    let psk = unsafe key.withUnsafeBytes { unsafe DispatchData(bytes: $0) }
    let identity = unsafe Data((sharesAccount ? "omnigent-workspace-v1" : "omnigent-phone-v1").utf8)
      .withUnsafeBytes { unsafe DispatchData(bytes: $0) }
    sec_protocol_options_add_pre_shared_key(
      options, psk as __DispatchData, identity as __DispatchData)
    return tls
  }
  /// Selects the first private LAN address from `addresses`.
  public static func preferredLANAddress(in addresses: [String]) -> String? {
    addresses.first(where: isLANAddress)
  }
  private static func isLANAddress(_ host: String) -> Bool {
    if let address = IPv4Address(host) {
      let bytes = Array(address.rawValue)
      return bytes[0] == 10 || (bytes[0] == 172 && (16...31).contains(bytes[1]))
        || (bytes[0] == 192 && bytes[1] == 168) || (bytes[0] == 169 && bytes[1] == 254)
    }
    if let address = IPv6Address(host) {
      guard !host.contains("%"), let first = address.rawValue.first else { return false }
      return first & 0xfe == 0xfc
    }
    return false
  }
  private static func isLANHost(_ host: String) -> Bool {
    if isLANAddress(host) { return true }
    let labels = dnsLabels(host.lowercased())
    return labels.count >= 2 && labels.last == "local"
  }
  private static func dnsLabels(_ host: String) -> [Substring] {
    let labels = host.split(separator: ".", omittingEmptySubsequences: false)
    guard host.utf8.count <= 253,
      labels.allSatisfy({ label in
        !label.isEmpty && label.utf8.count <= 63 && label.first != "-" && label.last != "-"
          && label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
      })
    else { return [] }
    return labels
  }
}
