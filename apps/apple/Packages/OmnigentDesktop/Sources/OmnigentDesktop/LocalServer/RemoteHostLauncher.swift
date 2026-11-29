import AppKit
public import Foundation

/// A user-installed launcher for provisioning a host from the Connect a Host sheet.
nonisolated public struct RemoteHostLauncher: Decodable, Sendable {
  /// The provider name shown in the Connect a Host sheet.
  public let name: String
  /// The provider's instance types in picker order, with the default first.
  public let instanceTypes: [String]
  private let executable: String
  private let startArguments: [String]
  private let sshArguments: [String]
  private let hostCommand: [String]

  /// Loads the optional user configuration each time the sheet opens.
  public static func load(home: URL = FileManager.default.homeDirectoryForCurrentUser) throws
    -> Self?
  {
    let file = home.appending(path: ".omnigent/host-launcher.json")
    let data: Data
    do {
      data = try Data(contentsOf: file)
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    }
    let launcher = try JSONDecoder().decode(Self.self, from: data)
    guard !launcher.name.isEmpty, !launcher.instanceTypes.isEmpty,
      launcher.instanceTypes.allSatisfy({ !$0.isEmpty }),
      Set(launcher.instanceTypes).count == launcher.instanceTypes.count,
      launcher.executable.hasPrefix("/"), !launcher.hostCommand.isEmpty,
      launcher.hostCommand.allSatisfy({ !$0.isEmpty }),
      FileManager.default.isExecutableFile(atPath: launcher.executable)
    else {
      throw LauncherError.invalidConfiguration
    }
    return launcher
  }

  /// Runs the provider in Terminal so it can prompt for setup and account sign-in.
  @MainActor public func open(instanceType: String, server: URL) async throws {
    let script = try terminalScript(instanceType: instanceType, server: server)
    guard
      let terminal = NSWorkspace.shared.urlForApplication(
        withBundleIdentifier: "com.apple.Terminal")
    else { throw LauncherError.terminalUnavailable }
    let file = FileManager.default.temporaryDirectory.appending(
      path: "Launch Host-\(UUID()).command")
    try Data(script.utf8).write(to: file, options: .withoutOverwriting)
    do {
      try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
      _ = try await NSWorkspace.shared.open(
        [file], withApplicationAt: terminal, configuration: .init())
    } catch {
      try FileManager.default.removeItem(at: file)
      throw error
    }
  }

  func terminalScript(instanceType: String, server: URL) throws -> String {
    guard instanceTypes.contains(instanceType) else { throw LauncherError.invalidConfiguration }
    let origin = try ServerOrigin(url: server)
    var ssh = [executable] + sshArguments + ["-t"]
    var host = hostCommand + ["--no-open"]
    var target = server.absoluteString
    let notice: String
    if origin.isLoopback {
      let port = origin.port ?? origin.scheme.defaultPort
      let remotePort = port < 1024 ? port + 10000 : port
      guard var components = URLComponents(url: server, resolvingAgainstBaseURL: false) else {
        throw URLError(.badURL)
      }
      components.port = remotePort
      guard let forwarded = components.url else { throw URLError(.badURL) }
      target = forwarded.absoluteString
      // Bind only loopback on the remote machine. Closing Terminal ends both host and tunnel.
      ssh += [
        "-o", "ExitOnForwardFailure=yes", "-o", "ServerAliveInterval=30",
        "-R", "\(origin.host):\(remotePort):\(origin.host):\(port)",
      ]
      notice =
        "Keep Terminal open to forward the instance’s loopback port to the server on this Mac."
    } else {
      ssh += ["-o", "ClearAllForwardings=yes"]
      host.append("--background")
      notice = "The host will run in the background after it registers with the server."
    }
    host += ["--server", target]
    // SSH passes the command to a second shell on the remote host.
    ssh.append(Self.shellCommand(host))
    return """
      #!/bin/sh
      set -e
      /bin/rm -f "$0"
      \(Self.shellCommand(["echo", notice]))
      \(Self.shellCommand([executable] + startArguments + [instanceType]))
      exec \(Self.shellCommand(ssh))

      """
  }

  private static func shellCommand(_ arguments: [String]) -> String {
    arguments.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }
      .joined(separator: " ")
  }

  private enum LauncherError: LocalizedError {
    case invalidConfiguration
    case terminalUnavailable

    var errorDescription: String? {
      switch self {
      case .invalidConfiguration:
        "Check the name, instance types, and executable path in ~/.omnigent/host-launcher.json."
      case .terminalUnavailable:
        "Terminal could not be found on this Mac."
      }
    }
  }
}
