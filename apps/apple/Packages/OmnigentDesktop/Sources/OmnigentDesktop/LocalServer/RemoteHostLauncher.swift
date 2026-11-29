public import Foundation

/// A user-installed launcher for provisioning a host from the Connect a Host sheet.
nonisolated public struct RemoteHostLauncher: Decodable, Sendable {
  /// The provider name shown in the Connect a Host sheet.
  public let name: String
  /// The provider's instance types in picker order, with the default first.
  public let instanceTypes: [String]
  let executable: String
  private let startArguments: [String]
  let sshArguments: [String]
  private let hostCommand: [String]
  /// Optional lifecycle commands supported by this provider.
  public let management: Management?

  /// Commands that act on the selected instance without changing its identity.
  nonisolated public struct Management: Decodable, Sendable {
    /// A graceful stop followed by the provider's regular start restarts the host.
    public let stopArguments: [String]
    let extendArguments: [String]
    /// Supported lifetime extension periods.
    public let extensionModes: [String]
    /// Live status and optional host tools exposed by the CLI.
    public let inventory: Inventory?

  }
  /// Optional naming and cached hostname conventions of the installed CLI.
  public let instanceNaming: InstanceNaming?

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
    guard launcher.instanceNaming?.isValid != false,
      launcher.management?.inventory?.isValid != false,
      launcher.management.map({ $0.extendArguments.isEmpty == $0.extensionModes.isEmpty }) ?? true,
      !launcher.name.isEmpty,
      !launcher.instanceTypes.isEmpty,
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

  /// Builds a launch script, optionally stopping an existing machine before restarting it.
  public func terminalScript(
    instanceType: String?, server: URL, instanceName: String = "", restarting: Bool = false,
    connectOnly: Bool = false
  ) throws -> String {
    guard instanceType.map(instanceTypes.contains) ?? true else {
      throw LauncherError.invalidConfiguration
    }
    var commands = [try scriptHeader(instanceName)]
    if restarting {
      guard let stopArguments = management?.stopArguments, !stopArguments.isEmpty else {
        throw LauncherError.invalidConfiguration
      }
      commands.append(Self.shellCommand([executable] + stopArguments))
    }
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
      // Bind only loopback on the remote machine. The foreground host shares the SSH tunnel.
      ssh += [
        "-o", "ExitOnForwardFailure=yes", "-o", "ServerAliveInterval=30",
        "-R", "\(origin.host):\(remotePort):\(origin.host):\(port)",
      ]
      notice =
        "Keep Omni running to forward the remote host to the server on this Mac."
    } else {
      ssh += ["-o", "ClearAllForwardings=yes"]
      host.append("--background")
      notice = "The host will run in the background after it registers with the server."
    }
    host += ["--server", target]
    // SSH passes the command to a second shell on the remote host.
    let announce = #"printf '\033]2;omni-host:%s\007' "$(hostname)""#
    ssh.append(announce + "\nexec " + Self.shellCommand(host))
    commands.append(Self.shellCommand(["echo", notice]))
    if !connectOnly {
      commands.append(
        Self.shellCommand([executable] + startArguments + [instanceType].compactMap { $0 }))
    }
    commands.append("exec " + Self.shellCommand(ssh))
    return commands.joined(separator: "\n")
  }

  /// Starts an existing machine using its configured type.
  public func startScript(instanceName: String, instanceType: String? = nil) throws -> String {
    guard instanceType.map(instanceTypes.contains) ?? true else {
      throw LauncherError.invalidConfiguration
    }
    return try scriptHeader(instanceName) + "\nexec "
      + Self.shellCommand([executable] + startArguments + [instanceType].compactMap { $0 })
  }

  /// Runs the provider's graceful stop for this instance.
  public func stopScript(instanceName: String) throws -> String {
    guard let arguments = management?.stopArguments, !arguments.isEmpty else {
      throw LauncherError.invalidConfiguration
    }
    return try scriptHeader(instanceName) + "\nexec " + Self.shellCommand([executable] + arguments)
  }

  /// Opens a loopback-only SSH forward for as long as its terminal is kept.
  public func forwardScript(instanceName: String, local: UInt16, remote: UInt16, reverse: Bool)
    throws -> String
  {
    guard local != 0, remote != 0 else { throw LauncherError.invalidPort }
    let mapping =
      reverse ? "127.0.0.1:\(remote):127.0.0.1:\(local)" : "127.0.0.1:\(local):127.0.0.1:\(remote)"
    let arguments =
      [executable] + sshArguments + [
        "-N", "-o", "ExitOnForwardFailure=yes",
        "-o", "ServerAliveInterval=30", reverse ? "-R" : "-L", mapping,
      ]
    return try scriptHeader(instanceName)
      + "\necho 'End this terminal to disconnect the forward.'\nexec "
      + Self.shellCommand(arguments)
  }

  /// Runs a configured tool against the selected instance.
  public func toolScript(instanceName: String, toolID: String) throws -> String {
    guard let tool = management?.inventory?.tools.first(where: { $0.id == toolID }) else {
      throw LauncherError.invalidConfiguration
    }
    return try scriptHeader(instanceName) + "\nexec "
      + Self.shellCommand([executable] + tool.arguments)
  }

  /// Extends the named instance without starting another host or opening SSH.
  public func extendScript(instanceName: String, mode: String) throws -> String {
    guard let management, management.extensionModes.contains(mode) else {
      throw LauncherError.invalidConfiguration
    }
    return try scriptHeader(instanceName) + "\nexec "
      + Self.shellCommand([executable] + management.extendArguments + [mode])
  }

  func scriptHeader(_ instanceName: String) throws -> String {
    guard instanceName.isEmpty || instanceNaming != nil, InstanceNaming.accepts(instanceName)
    else { throw LauncherError.invalidName }
    var header = "#!/bin/sh\nset -e"
    if let variable = instanceNaming?.environmentVariable {
      header +=
        instanceName.isEmpty
        ? "\nunset " + variable
        : "\nexport " + variable + "=" + Self.shellCommand([instanceName])
    }
    return header
  }

  /// Reads a remote hostname announced by the launch script.
  public static func hostname(fromTerminalTitle title: String) -> String? {
    let prefix = "omni-host:"
    guard title.hasPrefix(prefix) else { return nil }
    let name = title.dropFirst(prefix.count)
    guard !name.isEmpty, name.count <= 253,
      name.allSatisfy({
        $0.isASCII && ($0.isLetter || $0.isNumber || ".-_".contains($0))
      })
    else { return nil }
    return String(name)
  }

  static func shellCommand(_ arguments: [String]) -> String {
    arguments.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }
      .joined(separator: " ")
  }

  enum LauncherError: LocalizedError {
    case invalidConfiguration
    case invalidName
    case invalidPort

    var errorDescription: String? {
      switch self {
      case .invalidPort: "Choose ports between 1 and 65535."
      case .invalidName: "Use letters, numbers, hyphens or underscores for the instance name."
      case .invalidConfiguration:
        "Check the name, instance types, and executable path in ~/.omnigent/host-launcher.json."
      }
    }
  }
}
