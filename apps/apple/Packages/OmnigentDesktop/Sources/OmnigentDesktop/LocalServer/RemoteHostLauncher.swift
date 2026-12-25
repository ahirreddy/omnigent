public import Foundation

extension JSONDecoder {
  nonisolated static var snakeCase: JSONDecoder {
    let dec = JSONDecoder()
    dec.keyDecodingStrategy = .convertFromSnakeCase
    return dec
  }
}

private nonisolated func isSafeRelativePath(_ path: String) -> Bool {
  !path.isEmpty && !path.hasPrefix("/") && !path.split(separator: "/").contains("..")
}

/// A user-installed launcher for provisioning a host from the Connect a Host sheet.
nonisolated public struct RemoteHostLauncher: Decodable, Sendable {
  private struct HostCommand: Decodable, Sendable {
    let arguments: [String]
    init(from decoder: any Decoder) throws {
      arguments = try decoder.singleValueContainer().decode([String].self)
      guard !arguments.isEmpty, arguments.allSatisfy({ !$0.isEmpty }) else {
        throw LauncherError.invalidConfiguration
      }
    }
  }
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
  /// The provider name shown in the Connect a Host sheet.
  public let name: String
  /// The provider's instance types in picker order, with the default first.
  public let instanceTypes: [String]
  let executable: String
  private let startArguments: [String]
  let sshArguments: [String]
  private let hostCommand: HostCommand
  private let loopbackHostCommand: HostCommand?
  /// Optional lifecycle commands supported by this provider.
  public let management: Management?
  /// Optional naming and cached hostname conventions of the installed CLI.
  public let instanceNaming: InstanceNaming?
  /// Loads the optional user configuration each time the sheet opens.
  public static func load(home: URL = FileManager.default.homeDirectoryForCurrentUser) throws
    -> Self?
  {
    guard
      let data = try ignoringMissingFile({
        try Data(contentsOf: home.appending(path: ".omnigent/host-launcher.json"))
      })
    else { return nil }
    let lch = try JSONDecoder().decode(Self.self, from: data)
    guard lch.instanceNaming?.isValid != false, lch.management?.inventory?.isValid != false,
      lch.management.map({ $0.extendArguments.isEmpty == $0.extensionModes.isEmpty }) ?? true,
      !lch.name.isEmpty, !lch.instanceTypes.isEmpty, lch.instanceTypes.allSatisfy({ !$0.isEmpty }),
      Set(lch.instanceTypes).count == lch.instanceTypes.count, lch.executable.hasPrefix("/"),
      FileManager.default.isExecutableFile(atPath: lch.executable)
    else { throw LauncherError.invalidConfiguration }
    return lch
  }
  /// Builds a launch script, optionally stopping an existing machine before restarting it.
  public func terminalScript(
    instanceType: String?, server: URL, instanceName: String = "", restarting: Bool = false,
    connectOnly: Bool = false
  ) throws -> String {
    try validateInstanceType(instanceType)
    var cmds = [try scriptHeader(instanceName)]
    if restarting { cmds.append(Self.shellCommand([executable] + (try stopArgs()))) }
    let origin = try ServerOrigin(url: server)
    var host =
      (origin.isLoopback ? loopbackHostCommand ?? hostCommand : hostCommand).arguments
      + ["--no-open"]
    var (target, mapping, notice) = (
      server.absoluteString, nil as String?,
      "The host will run in the background after it registers with the server."
    )
    if origin.isLoopback {
      let port = origin.port ?? origin.scheme.defaultPort
      let remPort = port < 1024 ? port + 10_000 : port
      guard var comps = URLComponents(url: server, resolvingAgainstBaseURL: false) else {
        throw URLError(.badURL)
      }
      comps.port = remPort
      guard let fwd = comps.url else { throw URLError(.badURL) }
      (target, mapping) = (fwd.absoluteString, "\(origin.host):\(remPort):\(origin.host):\(port)")
      notice = "Keep Omni running to forward the remote host to the server on this Mac."
    } else {
      host.append("--background")
    }
    host += ["--server", target]
    let remCmd =
      #"printf '\033]2;omni-host:%s\007' "$(hostname)""# + "\nexec " + Self.shellCommand(host)
    cmds.append(Self.shellCommand(["echo", notice]))
    if !connectOnly {
      cmds.append(
        Self.shellCommand([executable] + startArguments + [instanceType].compactMap(\.self)))
    }
    cmds.append(
      mapping.map { forwarding("-R", mapping: $0, remoteCommand: remCmd) }
        ?? "exec "
        + Self.shellCommand(
          [executable] + sshArguments + ["-t", "-o", "ClearAllForwardings=yes", remCmd]))
    return cmds.joined(separator: "\n")
  }
  /// Starts an existing machine using its configured type.
  public func startScript(instanceName: String, instanceType: String? = nil) throws -> String {
    try validateInstanceType(instanceType)
    return try execScript(instanceName, startArguments + [instanceType].compactMap(\.self))
  }
  /// Runs the provider's graceful stop for this instance.
  public func stopScript(instanceName: String) throws -> String {
    try execScript(instanceName, try stopArgs())
  }
  /// Opens a loopback-only SSH forward for as long as its terminal is kept.
  public func forwardScript(instanceName: String, local: UInt16, remote: UInt16, reverse: Bool)
    throws -> String
  {
    guard local != 0, remote != 0 else { throw LauncherError.invalidPort }
    let map =
      reverse ? "127.0.0.1:\(remote):127.0.0.1:\(local)" : "127.0.0.1:\(local):127.0.0.1:\(remote)"
    return try scriptHeader(instanceName)
      + "\necho 'End this terminal to disconnect the forward.'\n"
      + forwarding(reverse ? "-R" : "-L", mapping: map, remoteCommand: nil)
  }
  /// Runs a configured tool against the selected instance.
  public func toolScript(instanceName: String, toolID: String) throws -> String {
    let tool = try requireConfig(management?.inventory?.tools.first { $0.id == toolID })
    return try execScript(instanceName, tool.arguments)
  }
  /// Extends the named instance without starting another host or opening SSH.
  public func extendScript(instanceName: String, mode: String) throws -> String {
    let mgmt = try requireConfig(management.flatMap { $0.extensionModes.contains(mode) ? $0 : nil })
    return try execScript(instanceName, mgmt.extendArguments + [mode])
  }
  private func stopArgs() throws -> [String] {
    try requireConfig((management?.stopArguments).flatMap { $0.isEmpty ? nil : $0 })
  }
  private func requireConfig<Value>(_ value: Value?) throws -> Value {
    guard let value else { throw LauncherError.invalidConfiguration }
    return value
  }
  private func validateInstanceType(_ type: String?) throws {
    guard type.map(instanceTypes.contains) ?? true else { throw LauncherError.invalidConfiguration }
  }
  private func execScript(_ name: String, _ arguments: [String]) throws -> String {
    try scriptHeader(name) + "\nexec " + Self.shellCommand([executable] + arguments)
  }
  private func forwarding(_ direction: String, mapping: String, remoteCommand: String?) -> String {
    let provider = Self.shellCommand([executable] + sshArguments)
    let chan =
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
      mux \(chan)
      """
  }
  private func scriptHeader(_ name: String) throws -> String {
    guard name.isEmpty || instanceNaming != nil, InstanceNaming.accepts(name) else {
      throw LauncherError.invalidName
    }
    let envLine =
      instanceNaming.map {
        name.isEmpty
          ? "\nunset \($0.environmentVariable)"
          : "\nexport \($0.environmentVariable)=\(Self.shellCommand([name]))"
      } ?? ""
    return "#!/bin/sh\nset -e" + envLine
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
    arguments.map { "'\($0.replacingOccurrences(of: "'", with: "'\\''"))'" }.joined(separator: " ")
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

private nonisolated struct MappingCache: Decodable {
  struct Entry: Decodable {
    let localPort: UInt16?
    let decidedAt: String?
  }
  let instances: [String: [String: Entry]]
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
      let vals = try decoder.container(keyedBy: InventoryKey.self)
      statusArguments = try vals.decode([String].self, forKey: .statusArguments)
      aliasDiscovery = try vals.decodeIfPresent(AliasDiscovery.self, forKey: .aliasDiscovery)
      preferences = try vals.decodeIfPresent(Preferences.self, forKey: .preferences)
      portHistory = try vals.decodeIfPresent(PortHistory.self, forKey: .portHistory)
      linuxResources = try vals.decodeIfPresent(Bool.self, forKey: .linuxResources) ?? false
      tools = try vals.decodeIfPresent([Tool].self, forKey: .tools) ?? []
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
      let dec = JSONDecoder.snakeCase
      for idx in output.indices
      where output[idx] == "{"
        && (idx == output.startIndex || output[output.index(before: idx)].isNewline)
      {
        if let end = output[idx...].lastIndex(of: "}"),
          let val = try? dec.decode(Self.self, from: Data(output[idx...end].utf8)),
          !val.status.isEmpty
        {
          return val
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
    let inv = try requireConfig(management?.inventory)
    return try await MachineStatus.decode(readOutput(instanceName, inv.statusArguments))
  }
  /// Reads a setting, or updates it and reads back the value accepted by the provider.
  public func preference(_ key: String, setting value: String? = nil) async throws -> String {
    let prefs = try requireConfig(
      management?.inventory?.preferences.flatMap { $0.fields[key] != nil ? $0 : nil })
    let args = prefs.arguments + [key]
    if let value {
      guard !value.isEmpty else { throw LauncherError.invalidConfiguration }
      _ = try await readOutput("", args + [value])
    }
    return try await readOutput("", args).trimmingCharacters(in: .whitespacesAndNewlines)
  }
  private func readOutput(_ name: String, _ arguments: [String]) async throws -> String {
    guard name.isEmpty || instanceNaming != nil, InstanceNaming.accepts(name) else {
      throw LauncherError.invalidName
    }
    var env = ProcessInfo.processInfo.environment
    if let key = instanceNaming?.environmentVariable { env[key] = name.isEmpty ? nil : name }
    let cmd = URL(filePath: executable)
    env["PATH"] =
      cmd.deletingLastPathComponent().path + ":" + (env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
    let res = try await LocalCommand.run(
      LocalProcessLaunch(
        executable: cmd, arguments: arguments, environment: env,
        workingDirectory: FileManager.default.homeDirectoryForCurrentUser),
      runner: PosixSpawnProcessRunner(), clock: SystemLocalServerClock(), timeout: .seconds(35),
      cancelOnDismiss: true)
    guard res.exit == .exited(0) else { throw StatusError.failed(res.exit.summary) }
    return res.standardOutput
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
      guard
        let src = try ignoringMissingFile({
          try String(contentsOf: home.appending(path: configPath), encoding: .utf8)
        })
      else { return [] }
      return Set(try parse(src).filter(accepts).map { $0 + ".ssh" })
    }
    /// Maps SSH configuration filenames to their modification dates without reading their contents.
    @concurrent public func sshAliases(
      home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) async throws -> [String: Date] {
      let files =
        try ignoringMissingFile {
          try FileManager.default.contentsOfDirectory(
            at: home.appending(path: sshDirectory), includingPropertiesForKeys: nil)
        } ?? []
      var res: [String: Date] = [:]
      for file in files
      where file.pathExtension == "ssh" && accepts(file.deletingPathExtension().lastPathComponent) {
        let mod: Date? = try ignoringMissingFile {
          let vals = try file.resolvingSymlinksInPath().resourceValues(forKeys: [
            .isRegularFileKey, .contentModificationDateKey,
          ])
          return vals.isRegularFile == true ? vals.contentModificationDate : nil
        }
        if let mod { res[file.lastPathComponent] = mod }
      }
      return res
    }
  }
  /// How the local CLI selects an instance and remembers its hostname.
  nonisolated public struct InstanceNaming: Decodable, Sendable {
    let environmentVariable: String
    let directoryPrefix: String
    let hostnameFile: String
    let instanceMarkerFile: String?
    var isValid: Bool {
      environmentVariable.wholeMatch(of: /^[A-Za-z_][A-Za-z0-9_]*$/) != nil
        && [directoryPrefix, hostnameFile, instanceMarkerFile].compactMap(\.self).allSatisfy {
          $0 != "." && $0 != ".." && $0.wholeMatch(of: /^[.A-Za-z0-9_-]+$/) != nil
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
      var res: [(name: String, hostname: String)] = []
      for dir in try manager.contentsOfDirectory(at: home, includingPropertiesForKeys: nil) {
        let comp = dir.lastPathComponent
        guard comp == directoryPrefix || comp.hasPrefix(directoryPrefix + "-") else { continue }
        let name = String(comp.dropFirst(directoryPrefix.count + 1))
        guard comp == directoryPrefix || !name.isEmpty, Self.accepts(name) else { continue }
        let vals = try dir.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard vals.isDirectory == true, vals.isSymbolicLink != true else { continue }
        let file = dir.appending(path: hostnameFile)
        let marked =
          instanceMarkerFile.map { manager.fileExists(atPath: dir.appending(path: $0).path) }
          == true
        do {
          let meta = try file.resourceValues(forKeys: [
            .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
          ])
          guard meta.isRegularFile == true, meta.isSymbolicLink != true,
            let size = meta.fileSize, size <= 1024
          else { continue }
          let host = try String(contentsOf: file, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
          if RemoteHostLauncher.hostname(fromTerminalTitle: "omni-host:" + host) != nil {
            res.append((name, host))
          }
        } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
          if marked { res.append((name, "")) }
        }
      }
      return res.sorted { $0.name < $1.name }
    }
  }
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
      guard
        let data = try ignoringMissingFile({
          try Data(contentsOf: home.appending(path: relativePath))
        })
      else { return [] }
      let cache = try JSONDecoder.snakeCase.decode(MappingCache.self, from: data)
      let ports = cache.instances[name.isEmpty ? defaultKey : namedPrefix + name] ?? [:]
      return ports.compactMap { key, entry in
        guard let rem = UInt16(key), rem > 0, let loc = entry.localPort, loc > 0 else { return nil }
        return PortMapping(local: loc, remote: rem, date: entry.decidedAt)
      }.sorted { $0.date == $1.date ? $0.remote < $1.remote : ($0.date ?? "") > ($1.date ?? "") }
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
    let cmd = Self.shellCommand(["python3", "-c", Self.resourceProbe])
    let args =
      sshArguments
      + [
        "-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8", "-o", "ClearAllForwardings=yes", cmd,
      ]
    let out = try await readOutput(instanceName, args)
    guard let line = out.split(whereSeparator: \.isNewline).last else {
      throw CocoaError(.fileReadCorruptFile)
    }
    return try JSONDecoder().decode([Resource].self, from: Data(line.utf8))
  }
  private static let resourceProbe = """
    import json, os, shutil, time
    from pathlib import Path
    def cpu():
        v = list(map(int, Path('/proc/stat').read_text().splitlines()[0].split()[1:9]))
        return sum(v), v[3] + v[4]
    b, i = cpu(); time.sleep(0.25); a, ni = cpu()
    mem = {l.split(':')[0]: int(l.split()[1]) * 1024
           for l in Path('/proc/meminfo').read_text().splitlines()}
    rows = [dict(name='CPU', used=100 * (1 - (ni - i) / max(a - b, 1)), total=100)] + [
        dict(name=n, used=mem[t] - mem[f], total=mem[t])
        for n, t, f in [('Memory', 'MemTotal', 'MemAvailable'), ('Swap', 'SwapTotal', 'SwapFree')]]
    devs = set()
    for p in ['/', os.path.expanduser('~'), '/persistent', '/home/ephemeral']:
        if os.path.isdir(p) and (d := os.stat(p).st_dev) not in devs:
            devs.add(d); u = shutil.disk_usage(p)
            rows.append(dict(name='Disk ' + p, used=u.used, total=u.total))
    print(json.dumps(rows))
    """
}
