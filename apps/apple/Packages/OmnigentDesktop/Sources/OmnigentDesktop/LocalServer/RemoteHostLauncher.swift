public import Foundation

extension JSONDecoder {
  nonisolated static var snakeCase: JSONDecoder {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    return decoder
  }
}

private nonisolated func isSafeRelativePath(_ path: String) -> Bool {
  !path.isEmpty && !path.hasPrefix("/") && !path.split(separator: "/").contains("..")
}

private nonisolated func ignoringMissing<Value>(
  _ body: () throws -> Value?
) throws -> Value? {
  do { return try body() } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
    return nil
  }
}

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
    let data = try ignoringMissing {
      try Data(contentsOf: home.appending(path: ".omnigent/host-launcher.json"))
    }
    guard let data else { return nil }
    let launcher = try JSONDecoder().decode(Self.self, from: data)
    guard launcher.instanceNaming?.isValid != false,
      launcher.management?.inventory?.isValid != false,
      launcher.management.map({ $0.extendArguments.isEmpty == $0.extensionModes.isEmpty }) ?? true,
      !launcher.name.isEmpty, !launcher.instanceTypes.isEmpty,
      launcher.instanceTypes.allSatisfy({ !$0.isEmpty }),
      Set(launcher.instanceTypes).count == launcher.instanceTypes.count,
      launcher.executable.hasPrefix("/"),
      FileManager.default.isExecutableFile(atPath: launcher.executable)
    else { throw LauncherError.invalidConfiguration }
    return launcher
  }

  /// Builds a launch script, optionally stopping an existing machine before restarting it.
  public func terminalScript(
    instanceType: String?, server: URL, instanceName: String = "", restarting: Bool = false,
    connectOnly: Bool = false
  ) throws -> String {
    try validateInstanceType(instanceType)
    var commands = [try scriptHeader(instanceName)]
    if restarting {
      guard let stopArguments = management?.stopArguments, !stopArguments.isEmpty else {
        throw LauncherError.invalidConfiguration
      }
      commands.append(Self.shellCommand([executable] + stopArguments))
    }
    let origin = try ServerOrigin(url: server)
    let baseHost = origin.isLoopback ? loopbackHostCommand ?? hostCommand : hostCommand
    var host = baseHost.arguments + ["--no-open"]
    var target = server.absoluteString
    var mapping: String?
    let notice: String
    if origin.isLoopback {
      let port = origin.port ?? origin.scheme.defaultPort
      let remotePort = port < 1024 ? port + 10_000 : port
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
    let remoteCommand =
      #"printf '\033]2;omni-host:%s\007' "$(hostname)""# + "\nexec " + Self.shellCommand(host)
    commands.append(Self.shellCommand(["echo", notice]))
    if !connectOnly {
      commands.append(
        Self.shellCommand([executable] + startArguments + [instanceType].compactMap(\.self)))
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
    try validateInstanceType(instanceType)
    return try execScript(
      instanceName, arguments: startArguments + [instanceType].compactMap(\.self))
  }

  /// Runs the provider's graceful stop for this instance.
  public func stopScript(instanceName: String) throws -> String {
    guard let arguments = management?.stopArguments, !arguments.isEmpty else {
      throw LauncherError.invalidConfiguration
    }
    return try execScript(instanceName, arguments: arguments)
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

  /// Runs a configured tool against the selected instance.
  public func toolScript(instanceName: String, toolID: String) throws -> String {
    guard let tool = management?.inventory?.tools.first(where: { $0.id == toolID }) else {
      throw LauncherError.invalidConfiguration
    }
    return try execScript(instanceName, arguments: tool.arguments)
  }

  /// Extends the named instance without starting another host or opening SSH.
  public func extendScript(instanceName: String, mode: String) throws -> String {
    guard let management, management.extensionModes.contains(mode) else {
      throw LauncherError.invalidConfiguration
    }
    return try execScript(instanceName, arguments: management.extendArguments + [mode])
  }

  private func validateInstanceType(_ instanceType: String?) throws {
    guard instanceType.map(instanceTypes.contains) ?? true else {
      throw LauncherError.invalidConfiguration
    }
  }

  private func execScript(_ instanceName: String, arguments: [String]) throws -> String {
    try scriptHeader(instanceName) + "\nexec " + Self.shellCommand([executable] + arguments)
  }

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

  private func scriptHeader(_ instanceName: String) throws -> String {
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
      name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ".-_".contains($0)) })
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

private nonisolated enum InventoryKey: CodingKey {
  case statusArguments
  case preferences
  case portHistory
  case linuxResources
  case tools
  case aliasDiscovery
}

extension RemoteHostLauncher {
  /// Local commands used by the live host manager.
  nonisolated public struct Inventory: Decodable, Sendable {
    let statusArguments: [String]
    /// Optional provider-wide preferences exposed by its CLI.
    public let preferences: Preferences?
    /// Optional config and SSH sources that describe aliases, independently of power selectors.
    public let aliasDiscovery: AliasDiscovery?
    /// Where this provider remembers earlier port mappings.
    public let portHistory: PortHistory?
    /// Enables live CPU, RAM, swap and filesystem readings for Linux instances.
    public let linuxResources: Bool
    /// Tools offered in each instance's action menu.
    public let tools: [Tool]

    /// Reads optional capabilities from the local profile.
    public init(from decoder: any Decoder) throws {
      let values = try decoder.container(keyedBy: InventoryKey.self)
      statusArguments = try values.decode([String].self, forKey: .statusArguments)
      aliasDiscovery = try values.decodeIfPresent(AliasDiscovery.self, forKey: .aliasDiscovery)
      preferences = try values.decodeIfPresent(Preferences.self, forKey: .preferences)
      portHistory = try values.decodeIfPresent(PortHistory.self, forKey: .portHistory)
      linuxResources = try values.decodeIfPresent(Bool.self, forKey: .linuxResources) ?? false
      tools = try values.decodeIfPresent([Tool].self, forKey: .tools) ?? []
    }

    var isValid: Bool {
      !statusArguments.isEmpty
        && tools.allSatisfy { !$0.id.isEmpty && !$0.title.isEmpty && !$0.arguments.isEmpty }
        && Set(tools.map(\.id)).count == tools.count && preferences?.isValid != false
        && portHistory?.isValid != false && aliasDiscovery?.isValid != false
    }
  }

  /// The provider's report for a single local instance selector.
  nonisolated public struct MachineStatus: Decodable, Sendable {
    /// The state as reported, including unfamiliar or transitional states.
    public let status: String
    /// The region in which the instance is located.
    public let region: String?
    /// The SSH hostname, which is also available on some stopped machines.
    public let sshHostName: String?
    /// Details returned when the provider has allocated a machine.
    public let instance: Instance?

    static func decode(_ output: String) throws -> Self {
      // The CLI can print progress lines before the JSON document.
      let decoder = JSONDecoder.snakeCase
      for line in output.indices
      where output[line] == "{"
        && (line == output.startIndex || output[output.index(before: line)].isNewline)
      {
        if let end = output[line...].lastIndex(of: "}") {
          do {
            let value = try decoder.decode(Self.self, from: Data(output[line...end].utf8))
            if !value.status.isEmpty { return value }
          } catch { continue }
        }
      }
      throw StatusError.unreadable
    }
  }

  /// Maps display labels to the provider command that reads and updates settings.
  nonisolated public struct Preferences: Decodable, Sendable {
    let arguments: [String]
    /// Titles indexed by the provider's setting key.
    public let fields: [String: String]
    var isValid: Bool {
      !arguments.isEmpty && !fields.isEmpty
        && fields.allSatisfy { !$0.key.isEmpty && !$0.value.isEmpty }
    }
  }

  /// One provider command which inherits the selected instance's environment.
  nonisolated public struct Tool: Decodable, Sendable {
    /// Stable identifier used by activity history.
    public let id: String
    /// User-facing menu title.
    public let title: String
    let arguments: [String]
    /// Description shown before performing a consequential action.
    public let confirmation: String?
  }

  /// Compute allocation details.
  nonisolated public struct Instance: Decodable, Sendable {
    /// The actual hardware type.
    public let instanceType: String?
    /// Provider timestamp for this boot.
    public let launchTime: String?
    /// Provider timestamp for automatic shutdown.
    public let shutdownTime: String?
  }

  /// Queries the provider without launching or connecting to the instance.
  public func status(instanceName: String) async throws -> MachineStatus {
    guard let inventory = management?.inventory else { throw LauncherError.invalidConfiguration }
    return try await MachineStatus.decode(
      readOutput(instanceName: instanceName, arguments: inventory.statusArguments))
  }

  /// Reads a setting, or updates it and reads back the value accepted by the provider.
  public func preference(_ key: String, setting value: String? = nil) async throws -> String {
    guard let preferences = management?.inventory?.preferences,
      preferences.fields[key] != nil
    else { throw LauncherError.invalidConfiguration }
    let arguments = preferences.arguments + [key]
    if let value {
      guard !value.isEmpty else { throw LauncherError.invalidConfiguration }
      _ = try await readOutput(instanceName: "", arguments: arguments + [value])
    }
    return try await readOutput(instanceName: "", arguments: arguments)
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func readOutput(instanceName: String, arguments: [String]) async throws -> String {
    guard instanceName.isEmpty || instanceNaming != nil,
      InstanceNaming.accepts(instanceName)
    else { throw LauncherError.invalidName }
    var environment = ProcessInfo.processInfo.environment
    if let key = instanceNaming?.environmentVariable {
      environment[key] = instanceName.isEmpty ? nil : instanceName
    }
    let command = URL(filePath: executable)
    let path = environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
    environment["PATH"] = command.deletingLastPathComponent().path + ":" + path
    let result = try await LocalCommand.run(
      LocalProcessLaunch(
        executable: command, arguments: arguments, environment: environment,
        workingDirectory: FileManager.default.homeDirectoryForCurrentUser),
      runner: PosixSpawnProcessRunner(), clock: SystemLocalServerClock(), timeout: .seconds(35),
      cancelOnDismiss: true)
    guard result.exit == .exited(0) else { throw StatusError.failed(result.exit.summary) }
    return result.standardOutput
  }

  private enum StatusError: LocalizedError {
    case unreadable
    case failed(String)
    var errorDescription: String? {
      switch self {
      case .unreadable: "The provider returned an unreadable status."
      case .failed(let detail): "Provider command failed (\(detail))."
      }
    }
  }

  /// Home-relative sources for a provider's configured hosts and SSH aliases.
  nonisolated public struct AliasDiscovery: Decodable, Sendable {
    let configPath: String
    let sshDirectory: String
    let prefix: String

    var isValid: Bool {
      isSafeRelativePath(configPath) && isSafeRelativePath(sshDirectory)
        && prefix.wholeMatch(of: /^[A-Za-z0-9][A-Za-z0-9_-]*$/) != nil
    }

    private func accepts(_ stem: String) -> Bool {
      (stem == prefix || stem.hasPrefix(prefix + "-") || stem.hasPrefix(prefix + "_"))
        && stem.wholeMatch(of: /^[A-Za-z0-9_.-]+$/) != nil
    }

    /// Reads exact SSH destinations for the configured instances, ignoring other namespaces.
    @concurrent public func configuredAliases(
      home: URL = FileManager.default.homeDirectoryForCurrentUser,
      parse: @Sendable (String) throws -> [String]
    ) async throws -> Set<String> {
      let source = try ignoringMissing {
        try String(contentsOf: home.appending(path: configPath), encoding: .utf8)
      }
      guard let source else { return [] }
      return Set(try parse(source).filter(accepts).map { $0 + ".ssh" })
    }

    /// Maps SSH configuration filenames to their modification dates without reading their contents.
    @concurrent public func sshAliases(
      home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) async throws -> [String: Date] {
      let files =
        try ignoringMissing {
          try FileManager.default.contentsOfDirectory(
            at: home.appending(path: sshDirectory), includingPropertiesForKeys: nil)
        } ?? []
      var result: [String: Date] = [:]
      for file in files
      where file.pathExtension == "ssh" && accepts(file.deletingPathExtension().lastPathComponent) {
        let modified: Date? = try ignoringMissing {
          let values = try file.resolvingSymlinksInPath().resourceValues(forKeys: [
            .isRegularFileKey, .contentModificationDateKey,
          ])
          return values.isRegularFile == true ? values.contentModificationDate : nil
        }
        if let modified { result[file.lastPathComponent] = modified }
      }
      return result
    }
  }

  /// How the local CLI selects an instance and remembers its hostname.
  nonisolated public struct InstanceNaming: Decodable, Sendable {
    let environmentVariable: String
    let directoryPrefix: String
    let hostnameFile: String
    let instanceMarkerFile: String?

    var isValid: Bool {
      let identifier = /^[A-Za-z_][A-Za-z0-9_]*$/
      let component = /^[.A-Za-z0-9_-]+$/
      return environmentVariable.wholeMatch(of: identifier) != nil
        && [directoryPrefix, hostnameFile, instanceMarkerFile].compactMap(\.self).allSatisfy {
          $0 != "." && $0 != ".." && $0.wholeMatch(of: component) != nil
        }
    }

    static func accepts(_ name: String) -> Bool {
      name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_".contains($0)) }
    }

    /// Known CLI instances on this Mac, including the unnamed default.
    public func knownInstances(home: URL = FileManager.default.homeDirectoryForCurrentUser) throws
      -> [(name: String, hostname: String)]
    {
      let manager = FileManager.default
      let entries = try manager.contentsOfDirectory(at: home, includingPropertiesForKeys: nil)
      var result: [(name: String, hostname: String)] = []
      for directory in entries {
        let component = directory.lastPathComponent
        guard component == directoryPrefix || component.hasPrefix(directoryPrefix + "-") else {
          continue
        }
        let name = String(component.dropFirst(directoryPrefix.count + 1))
        guard component == directoryPrefix || !name.isEmpty, Self.accepts(name) else { continue }
        let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { continue }
        let file = directory.appending(path: hostnameFile)
        let remembered =
          instanceMarkerFile.map { manager.fileExists(atPath: directory.appending(path: $0).path) }
          == true
        do {
          let metadata = try file.resourceValues(forKeys: [
            .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
          ])
          guard metadata.isRegularFile == true, metadata.isSymbolicLink != true,
            let size = metadata.fileSize, size <= 1024
          else { continue }
          let host = try String(contentsOf: file, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
          if RemoteHostLauncher.hostname(fromTerminalTitle: "omni-host:" + host) != nil {
            result.append((name, host))
          }
        } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
          if remembered { result.append((name, "")) }
        }
      }
      return result.sorted { $0.name < $1.name }
    }
  }
}

private nonisolated struct MappingCache: Decodable {
  let instances: [String: [String: Entry]]
  struct Entry: Decodable {
    let localPort: UInt16?
    let decidedAt: String?
  }
}

extension RemoteHostLauncher {
  /// A previous port assignment for a remote service.
  nonisolated public struct PortMapping: Sendable {
    /// Port on this Mac.
    public let local: UInt16
    /// Port on the host.
    public let remote: UInt16
    fileprivate let date: String?
  }

  /// A provider's on-disk record of earlier port mappings.
  nonisolated public struct PortHistory: Decodable, Sendable {
    let relativePath: String
    let defaultKey: String
    let namedPrefix: String

    var isValid: Bool {
      isSafeRelativePath(relativePath) && !defaultKey.isEmpty && !namedPrefix.isEmpty
    }

    /// Returns the selected instance's saved mappings, newest first.
    @concurrent public func mappings(
      for name: String, home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) async throws -> [PortMapping] {
      let data = try ignoringMissing {
        try Data(contentsOf: home.appending(path: relativePath))
      }
      guard let data else { return [] }
      let cache = try JSONDecoder.snakeCase.decode(MappingCache.self, from: data)
      let ports = cache.instances[name.isEmpty ? defaultKey : namedPrefix + name] ?? [:]
      return ports.compactMap { (key, entry) -> PortMapping? in
        guard let remote = UInt16(key), remote > 0, let local = entry.localPort, local > 0 else {
          return nil
        }
        return PortMapping(local: local, remote: remote, date: entry.decidedAt)
      }.sorted {
        $0.date == $1.date ? $0.remote < $1.remote : ($0.date ?? "") > ($1.date ?? "")
      }
    }
  }

  /// A utilization reading reported by a Linux instance. Memory and disks are measured in bytes.
  nonisolated public struct Resource: Decodable, Sendable {
    /// Resource label, including the mount point for disks.
    public let name: String
    /// Used amount.
    public let used: Double
    /// Available capacity, including the used amount.
    public let total: Double
  }

  /// Reads resource counters over the selected instance's SSH connection.
  public func resources(instanceName: String) async throws -> [Resource] {
    guard management?.inventory?.linuxResources == true else {
      throw LauncherError.invalidConfiguration
    }
    let command = Self.shellCommand(["python3", "-c", Self.resourceProbe])
    let args =
      sshArguments + [
        "-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8",
        "-o", "ClearAllForwardings=yes", command,
      ]
    let output = try await readOutput(instanceName: instanceName, arguments: args)
    guard let line = output.split(whereSeparator: \.isNewline).last else {
      throw CocoaError(.fileReadCorruptFile)
    }
    return try JSONDecoder().decode([Resource].self, from: Data(line.utf8))
  }

  private static let resourceProbe = """
    import json, os, shutil, time
    from pathlib import Path
    def cpu():
        values = list(map(int, Path('/proc/stat').read_text().splitlines()[0].split()[1:9]))
        return sum(values), values[3] + values[4]
    before, idle = cpu()
    time.sleep(0.25)
    after, now_idle = cpu()
    ticks = max(after - before, 1)
    rows = [dict(name='CPU', used=100 * (1 - (now_idle - idle) / ticks), total=100)]
    mem = {line.split(':')[0]: int(line.split()[1]) * 1024
           for line in Path('/proc/meminfo').read_text().splitlines()}
    for label, total, free in [('Memory', 'MemTotal', 'MemAvailable'), ('Swap', 'SwapTotal', 'SwapFree')]:
        rows.append(dict(name=label, used=mem[total] - mem[free], total=mem[total]))
    devices = set()
    for mount in ['/', os.path.expanduser('~'), '/persistent', '/home/ephemeral']:
        if not os.path.isdir(mount):
            continue
        device = os.stat(mount).st_dev
        if device in devices:
            continue
        devices.add(device)
        usage = shutil.disk_usage(mount)
        rows.append(dict(name='Disk ' + mount, used=usage.used, total=usage.total))
    print(json.dumps(rows))
    """
}
