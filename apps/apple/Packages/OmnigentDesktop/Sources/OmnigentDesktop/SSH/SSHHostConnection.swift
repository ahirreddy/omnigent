public import Foundation
public import Observation
import OmnigentDeepLinks

/// An explicit, interactive SSH connection to register a host on one server.
public final class SSHHostConnection {
  /// A message suitable for the host manager.
  public struct Failure: LocalizedError {
    let message: String
    /// The action that could not be completed.
    public var errorDescription: String? { message }
  }

  /// OpenSSH accepts a config alias, hostname or user@host.
  public let destination: String
  /// The exact server being joined.
  public let server: URL
  private let directory: URL
  private let installer: URL?
  private var forwarding: UInt16?

  /// Validates the destination and server and creates a private operation directory.
  public init(destination: String, server: URL, installer: URL?) throws {
    let name = destination.trimmingCharacters(in: .whitespacesAndNewlines)
    guard
      name.range(
        of: #"^[A-Za-z0-9_][A-Za-z0-9._-]{0,252}(@[A-Za-z0-9_][A-Za-z0-9._-]{0,252})?$"#,
        options: .regularExpression) != nil,
      name.utf8.count <= 253
    else {
      throw Failure(message: "Enter an SSH config alias, hostname or user@host.")
    }
    let origin = try ServerOrigin(url: server)
    guard !origin.isLoopback, !origin.host.hasPrefix("127."), !origin.host.hasSuffix(".localhost"),
      server.user == nil, server.password == nil, server.fragment == nil,
      server.absoluteString.range(of: #"^[A-Za-z0-9._~:/?=&%\-]+$"#, options: .regularExpression)
        != nil
    else {
      throw Failure(message: "Choose a server URL this remote machine can reach.")
    }
    self.destination = name
    self.server = server
    self.installer = installer
    // OpenSSH's control socket path must fit sockaddr_un, including on Macs with a long TMPDIR.
    directory = URL(fileURLWithPath: "/tmp", isDirectory: true).appendingPathComponent(
      UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
  }

  /// Runs the bundled connect script in a terminal. The framing shell can still observe its exit.
  public func terminalCommand() throws -> String {
    guard let script = Bundle.module.url(forResource: "connect-ssh", withExtension: "sh") else {
      throw Failure(message: "The SSH connection helper is missing.")
    }
    return "exec "
      + RemoteHostLauncher.shellCommand([
        "/bin/sh", script.path, destination, server.absoluteString, directory.path,
        installer?.path ?? "",
      ])
  }

  /// Approves a sign-in link before opening it locally, forwarding only its allowed callback if needed.
  public func prepareSignIn(_ url: URL) async throws {
    guard let port = try Self.callbackPort(for: url, server: server) else { return }
    guard forwarding != port else { return }
    guard forwarding == nil else {
      throw Failure(message: "The sign-in callback changed. Reconnect to start again.")
    }
    let map = "127.0.0.1:\(port):127.0.0.1:\(port)"
    guard try await control(["-O", "forward", "-L", map]) == 0 else {
      throw Failure(
        message:
          "The sign-in callback port \(port) is already in use. Close the other sign-in and reconnect."
      )
    }
    forwarding = port
  }

  static func callbackPort(for url: URL, server: URL) throws -> UInt16? {
    let origin = try ServerOrigin(url: url)
    let expected = try ServerOrigin(url: server)
    let failure = Failure(message: "This sign-in link doesn’t match the selected server.")
    guard url.user == nil, url.password == nil, url.fragment == nil else { throw failure }
    guard url.path == "/oidc/v1/authorize" else {
      guard origin == expected else { throw failure }
      return nil
    }
    let workspaceDomains = ["databricks.com", "azuredatabricks.net"]
    let workspace =
      origin.scheme == .https && (url.port == nil || url.port == 443)
      && workspaceDomains.contains { origin.host.hasSuffix("." + $0) }
    guard origin == expected || workspace else { throw failure }
    let redirect = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first {
      $0.name == "redirect_uri"
    }?.value
    guard let redirect, let callback = URL(string: redirect),
      ["127.0.0.1", "localhost"].contains(callback.host), callback.scheme == "http",
      callback.user == nil, callback.password == nil, let port = callback.port,
      (8020...8040).contains(port)
    else { throw Failure(message: "The sign-in link doesn’t contain an allowed local callback.") }
    return UInt16(port)
  }

  /// A completed connection whose CLI status confirms this server and exactly one online daemon.
  public func confirmedHost() -> String? {
    let file = directory.appendingPathComponent("status.json")
    guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
      size <= 256 * 1024, let data = try? Data(contentsOf: file)
    else { return nil }
    return Self.confirmedHost(in: data, server: server)
  }

  static func confirmedHost(in data: Data, server: URL) -> String? {
    struct Daemon: Decodable {
      let mode: String
      let process: String
      let hostStatus: String
      let hostId: String
      let error: String?
      let target: String?
      let serverUrl: String?
      let sameWorkspaceAs: String?
    }
    struct Status: Decodable {
      let daemons: [Daemon]
    }
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    guard let start = data.firstIndex(of: UInt8(ascii: "{")),
      let status = try? decoder.decode(Status.self, from: data[start...]),
      status.daemons.count == 1,
      let daemon = status.daemons.first, daemon.mode == "server", daemon.process == "online",
      daemon.hostStatus == "online", daemon.error == nil,
      daemon.hostId.range(of: #"^[0-9a-fA-F]{32}$"#, options: .regularExpression) != nil,
      let expected = normalized(server, includeQuery: false)
    else { return nil }
    let target = daemon.target.flatMap(URL.init(string:))
    let requestedWorkspace = workspaceSelector(server)
    let remoteWorkspace = target.flatMap(workspaceSelector)
    let selectorMatches =
      requestedWorkspace == nil || remoteWorkspace == nil || requestedWorkspace == remoteWorkspace
    let targetMatches =
      selectorMatches && target.flatMap { normalized($0, includeQuery: false) } == expected
    let active = daemon.serverUrl.flatMap(URL.init(string:)).flatMap { normalized($0) }
    let sameWorkspace = daemon.sameWorkspaceAs.flatMap(URL.init(string:)).flatMap { normalized($0) }
    guard targetMatches && active == expected || sameWorkspace == expected else { return nil }
    return daemon.hostId.lowercased()
  }

  private static func workspaceSelector(_ url: URL) -> String? {
    URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "o" }?
      .value
  }

  static func normalized(_ url: URL, includeQuery: Bool = true) -> String? {
    guard let origin = try? ServerOrigin(url: url), url.user == nil, url.password == nil else {
      return nil
    }
    var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
    let ordered = components?.queryItems?.sorted { $0.name < $1.name }
    components?.queryItems = includeQuery ? ordered : nil
    let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    return origin.description + "/" + path
      + (components?.percentEncodedQuery.map { "?" + $0 } ?? "")
  }

  /// Stops any live control connection and discards this operation’s status and socket.
  public func finish() async {
    if FileManager.default.fileExists(atPath: directory.appendingPathComponent("master").path) {
      _ = try? await control(["-O", "exit"])
    }
    try? FileManager.default.removeItem(at: directory)
  }

  private func control(_ arguments: [String]) async throws -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
    process.arguments =
      ["-S", directory.appendingPathComponent("master").path] + arguments + ["--", destination]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    return try await withCheckedThrowingContinuation { continuation in
      process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
      do { try process.run() } catch { continuation.resume(throwing: error) }
    }
  }
}

/// A host’s verified server identity and the local SSH destination used to reach it.
nonisolated public struct SSHHostRecord: Codable, Hashable, Identifiable, Sendable {
  /// Server URL, including its mount.
  public let server: String
  /// The server’s host identifier.
  public let hostID: String
  /// The user’s verified SSH alias.
  public var destination: String
  /// The user explicitly allowed local forwarded previews for this host.
  public var trusted: Bool
  /// Identity within the local registry.
  public var id: String { server + "\n" + hostID }
}

/// User-owned grants for forwarded web previews, scoped to a verified server and host.
@Observable public final class TrustedSSHHosts {
  /// App-wide registry shared between windows.
  public static let shared = TrustedSSHHosts()
  /// The confirmed SSH hosts, including ones awaiting a grant.
  public private(set) var records: [SSHHostRecord]
  private let defaults: UserDefaults
  private static let key = "OmnigentVerifiedSSHHosts"

  /// Restores the user’s confirmed hosts and grants.
  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    records =
      defaults.data(forKey: Self.key).flatMap {
        try? JSONDecoder().decode([SSHHostRecord].self, from: $0)
      } ?? []
  }

  /// The confirmed hosts on the selected server.
  public func records(for server: URL) -> [SSHHostRecord] {
    guard let target = SSHHostConnection.normalized(server) else { return [] }
    return records.filter { $0.server == target }
  }

  /// Records a successful server-specific identity check. Changing the SSH alias expires the original grant.
  public func record(server: URL, hostID: String, destination: String) {
    guard let target = SSHHostConnection.normalized(server),
      hostID.range(of: #"^[0-9a-fA-F]{32}$"#, options: .regularExpression) != nil
    else { return }
    let row = SSHHostRecord(
      server: target, hostID: hostID.lowercased(), destination: destination, trusted: false)
    if let index = records.firstIndex(where: { $0.id == row.id }) {
      guard records[index].destination != destination else { return }
      records[index] = row
    } else {
      records.append(row)
    }
    persist()
  }

  /// Grants or revokes trust for this particular destination.
  public func setTrusted(_ trusted: Bool, for record: SSHHostRecord) {
    guard
      let index = records.firstIndex(where: {
        $0.id == record.id && $0.destination == record.destination
      })
    else { return }
    records[index].trusted = trusted
    persist()
  }

  /// Removes the saved destination and its trust grant.
  public func forget(_ record: SSHHostRecord) {
    records.removeAll { $0.id == record.id && $0.destination == record.destination }
    persist()
  }

  /// Checks a human-selected, already forwarded local preview against the current grant.
  public func permits(_ url: URL, for record: SSHHostRecord) -> Bool {
    guard
      records.contains(where: {
        $0.id == record.id && $0.destination == record.destination && $0.trusted
      }),
      let origin = try? ServerOrigin(url: url), origin.isLoopback,
      url.user == nil, url.password == nil
    else { return false }
    return true
  }

  private func persist() {
    if let data = try? JSONEncoder().encode(records) { defaults.set(data, forKey: Self.key) }
  }
}
