public import Foundation

nonisolated extension DeepLinkRoute {
  /// The in-app route of a link to the web app on `server`
  /// (`http://127.0.0.1:6767/c/<id>?message=<id>`, `/settings/mcp`, `/usage`), so a clicked
  /// link to the connected server opens in the app instead of the browser. `nil` for another
  /// origin, a path outside the server's mount, invites, and paths the app does not route
  /// (`/v1/…`, `/docs`).
  /// - Parameters:
  ///   - webURL: The clicked link.
  ///   - server: The connected server, including any mount such as `/omnigent`.
  public init?(webURL: URL, server: URL) {
    guard let target = Self.origin(webURL), target == Self.origin(server),
      var components = URLComponents(url: webURL, resolvingAgainstBaseURL: false)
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
    guard let link = components.string,
      let route = try? OmnigentDeepLink(parsing: link).route
    else { return nil }
    if case .register = route { return nil }
    if case .file = route {
      let selector =
        URLComponents(url: server, resolvingAgainstBaseURL: false)?.queryItems?
        .filter { $0.name == "o" } ?? []
      guard (components.queryItems?.filter { $0.name == "o" } ?? []) == selector else { return nil }
    }
    self = route
  }

  /// The mobile QR destination for a canonical web session URL. Mobile links discover the
  /// server mount and carry only the conversation route and optional workspace file.
  /// - Parameters:
  ///   - session: The mounted web URL of the session.
  ///   - file: An optional workspace-relative file.
  /// - Returns: The mobile link, or nil for an invalid target.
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
    guard isWorkspaceFile(path), !commentID.isEmpty,
      var url = URLComponents(url: session, resolvingAgainstBaseURL: false)
    else { return nil }
    guard let appended = fileQuery(path, extra: URLQueryItem(name: "comment", value: commentID))
    else { return nil }
    url.percentEncodedQuery = [url.percentEncodedQuery, appended].compactMap { $0 }.filter {
      !$0.isEmpty
    }.joined(separator: "&")
    return url.url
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

  /// A link can only ask for a file inside the session workspace.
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
