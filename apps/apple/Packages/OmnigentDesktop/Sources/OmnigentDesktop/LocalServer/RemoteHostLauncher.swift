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
  private let hostCommand: HostCommand
  private let loopbackHostCommand: HostCommand?

  private struct HostCommand: Decodable, Sendable {
    let arguments: [String]

    init(from decoder: any Decoder) throws {
      arguments = try decoder.singleValueContainer().decode([String].self)
      guard !arguments.isEmpty, arguments.allSatisfy({ !$0.isEmpty }) else {
        throw LauncherError.invalidConfiguration
      }
    }
  }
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
      launcher.executable.hasPrefix("/"),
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
    let command = origin.isLoopback ? loopbackHostCommand ?? hostCommand : hostCommand
    var host = command.arguments + ["--no-open"]
    var target = server.absoluteString
    var mapping: String?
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
      mapping = "\(origin.host):\(remotePort):\(origin.host):\(port)"
      notice = "Keep Omni running to forward the remote host to the server on this Mac."
    } else {
      host.append("--background")
      notice = "The host will run in the background after it registers with the server."
    }
    host += ["--server", target]
    let announce = #"printf '\033]2;omni-host:%s\007' "$(hostname)""#
    let remoteCommand = announce + "\nexec " + Self.shellCommand(host)
    commands.append(Self.shellCommand(["echo", notice]))
    if !connectOnly {
      commands.append(
        Self.shellCommand([executable] + startArguments + [instanceType].compactMap { $0 }))
    }
    if let mapping {
      commands.append(forwarding("-R", mapping: mapping, remoteCommand: remoteCommand))
    } else {
      commands.append(
        "exec "
          + Self.shellCommand(
            [executable] + sshArguments + ["-t", "-o", "ClearAllForwardings=yes", remoteCommand]))
    }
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
    return try scriptHeader(instanceName)
      + "\necho 'End this terminal to disconnect the forward.'\n"
      + forwarding(reverse ? "-R" : "-L", mapping: mapping, remoteCommand: nil)
  }

  /// Opens the requested forward on a private master, independently of the provider's defaults.
  private func forwarding(_ direction: String, mapping: String, remoteCommand: String?) -> String {
    let provider = Self.shellCommand([executable] + sshArguments)
    let channel =
      remoteCommand.map { Self.shellCommand(["-t", "localhost", $0]) }
      ?? "-T localhost cat >/dev/null"
    return """
      directory=$(mktemp -d /tmp/omni-ssh.XXXXXXXX) || exit 1
      control="$directory/master"
      mux() { ssh -F /dev/null -S "$control" -o BatchMode=yes -o ProxyCommand=false "$@"; }
      cleanup() {
        mux -O exit localhost </dev/null >/dev/null 2>&1 || :
        rm -f "$control"
        rmdir "$directory"
      }
      trap cleanup EXIT
      trap 'exit 130' HUP INT TERM
      \(provider) -MNf -S "$control" -o ClearAllForwardings=yes -o ControlPersist=30 -o ServerAliveInterval=30
      mux -O forward \(Self.shellCommand([direction, mapping])) localhost
      mux \(channel)
      """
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
