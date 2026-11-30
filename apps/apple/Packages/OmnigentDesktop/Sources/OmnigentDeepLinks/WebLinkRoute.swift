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

  /// A shareable comment link under the owning session's web URL.
  public static func fileCommentURL(session: URL, path: String, commentID: String) -> URL? {
    guard isWorkspaceFile(path), !commentID.isEmpty,
      var url = URLComponents(url: session, resolvingAgainstBaseURL: false)
    else { return nil }
    var items = URLComponents()
    items.queryItems = [
      URLQueryItem(name: "file", value: path), URLQueryItem(name: "comment", value: commentID),
    ]
    // The web reads form parameters, where an unescaped plus means a space.
    guard let appended = items.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    else { return nil }
    url.percentEncodedQuery = [url.percentEncodedQuery, appended].compactMap { $0 }.filter {
      !$0.isEmpty
    }.joined(separator: "&")
    return url.url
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
