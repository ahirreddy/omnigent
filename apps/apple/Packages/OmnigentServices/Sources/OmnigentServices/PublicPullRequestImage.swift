public import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Anonymous reads for the canonical attachment GitHub shows on a PR.
nonisolated public enum PublicPullRequestImage {
  private static let limit = 10 * 1_024 * 1_024
  private static let redirectStatuses: Set<Int> = [301, 302, 303, 307, 308]
  private static let imageTypes: Set<String> = [
    "image/png", "image/jpeg", "image/gif", "image/webp", "image/avif",
  ]

  struct Unavailable: LocalizedError {
    var errorDescription: String? { "The public attachment could not be loaded." }
  }

  /// Reads a provider asset anonymously, with bounded bytes and checked redirects.
  public static func read(_ asset: UUID) async throws -> Data {
    try await read(asset, configuration: .ephemeral)
  }

  static func read(_ asset: UUID, configuration: URLSessionConfiguration) async throws -> Data {
    let address = "https://github.com/user-attachments/assets/" + asset.uuidString.lowercased()
    guard let initial = URL(string: address) else { throw Unavailable() }
    configuration.httpCookieStorage = nil
    configuration.httpCookieAcceptPolicy = .never
    configuration.httpShouldSetCookies = false
    configuration.urlCredentialStorage = nil
    configuration.httpAdditionalHeaders = nil
    configuration.urlCache = nil
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.timeoutIntervalForRequest = 15
    configuration.timeoutIntervalForResource = 30
    let session = URLSession(
      configuration: configuration, delegate: PublicImageDelegate(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    do {
      return try await fetch(initial, session: session)
    } catch {
      try Task.checkCancellation()
      throw Unavailable()
    }
  }

  private static func fetch(_ initial: URL, session: URLSession) async throws -> Data {
    var current = initial
    let deadline = Date(timeIntervalSinceNow: 30)
    for hop in 0...3 {
      try Task.checkCancellation()
      let remaining = deadline.timeIntervalSinceNow
      guard remaining > 0 else { throw Unavailable() }
      var request = URLRequest(url: current, timeoutInterval: min(15, remaining))
      request.httpShouldHandleCookies = false
      request.setValue("image/*", forHTTPHeaderField: "Accept")
      request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
      let (bytes, reply) = try await session.bytes(for: request)
      defer { bytes.task.cancel() }
      guard let response = reply as? HTTPURLResponse else { throw Unavailable() }
      if redirectStatuses.contains(response.statusCode) {
        guard hop < 3, let location = response.value(forHTTPHeaderField: "Location"),
          let next = signedDestination(location, relativeTo: current)
        else { throw Unavailable() }
        current = next
        continue
      }
      return try await raster(from: bytes, response: response)
    }
    throw Unavailable()
  }

  private static func raster(from bytes: URLSession.AsyncBytes, response: HTTPURLResponse)
    async throws -> Data
  {
    if let declared = response.value(forHTTPHeaderField: "Content-Length") {
      guard let size = Int(declared), (0...limit).contains(size) else { throw Unavailable() }
    }
    let mime = response.value(forHTTPHeaderField: "Content-Type")?.split(separator: ";").first?
      .trimmingCharacters(in: .whitespaces).lowercased()
    guard response.statusCode == 200, let mime, imageTypes.contains(mime),
      response.expectedContentLength <= Int64(limit),
      (response.value(forHTTPHeaderField: "Content-Encoding") ?? "identity").lowercased()
        == "identity"
    else { throw Unavailable() }
    var data = Data()
    for try await byte in bytes {
      guard data.count < limit else { throw Unavailable() }
      data.append(byte)
    }
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let format = CGImageSourceGetType(source),
      UTType(format as String)?.preferredMIMEType == mime
    else { throw Unavailable() }
    return data
  }

  /// The runner accepts only the provider's signed image host, including relative locations on it.
  static func signedDestination(_ location: String, relativeTo current: URL) -> URL? {
    let reference = String(location.prefix { $0 != "#" })
    let path = reference.prefix { $0 != "?" }.lowercased()
    guard !reference.isEmpty,
      reference.utf8.allSatisfy({ $0 > 0x20 && $0 != 0x7f }), !reference.contains("\\"),
      !["%2e", "%2f", "%5c"].contains(where: path.contains),
      !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
      let result = URL(string: reference, relativeTo: current)?.absoluteURL,
      let parts = URLComponents(url: result, resolvingAgainstBaseURL: false),
      parts.scheme == "https",
      parts.percentEncodedHost == "private-user-images.githubusercontent.com",
      parts.user == nil, parts.password == nil, parts.port == nil
    else { return nil }
    return result
  }
}

nonisolated private final class PublicImageDelegate: NSObject, URLSessionTaskDelegate, Sendable {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
    completionHandler:
      @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) {
    let trust =
      challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
    completionHandler(trust ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
  }
}
