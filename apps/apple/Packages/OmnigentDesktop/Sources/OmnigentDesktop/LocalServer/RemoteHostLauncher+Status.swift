public import Foundation

private nonisolated enum InventoryKey: CodingKey {
  case statusArguments, preferences, portHistory, linuxResources, tools, aliasDiscovery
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
      let decoder = JSONDecoder()
      decoder.keyDecodingStrategy = .convertFromSnakeCase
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
    guard let preferences = management?.inventory?.preferences, preferences.fields[key] != nil
    else {
      throw LauncherError.invalidConfiguration
    }
    let arguments = preferences.arguments + [key]
    if let value {
      guard !value.isEmpty else { throw LauncherError.invalidConfiguration }
      _ = try await readOutput(instanceName: "", arguments: arguments + [value])
    }
    return try await readOutput(instanceName: "", arguments: arguments)
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  func readOutput(instanceName: String, arguments: [String]) async throws -> String {
    guard instanceName.isEmpty || instanceNaming != nil, InstanceNaming.accepts(instanceName) else {
      throw LauncherError.invalidName
    }
    var environment = ProcessInfo.processInfo.environment
    if let key = instanceNaming?.environmentVariable {
      environment[key] = instanceName.isEmpty ? nil : instanceName
    }
    let command = URL(filePath: executable)
    let directory = command.deletingLastPathComponent().path
    let path = environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
    environment["PATH"] = directory + ":" + path
    let result = try await LocalCommand.run(
      LocalProcessLaunch(
        executable: command, arguments: arguments,
        environment: environment, workingDirectory: FileManager.default.homeDirectoryForCurrentUser),
      runner: PosixSpawnProcessRunner(), clock: SystemLocalServerClock(), timeout: .seconds(35),
      cancelOnDismiss: true)
    guard result.exit == .exited(0) else {
      throw StatusError.failed(result.exit.summary)
    }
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
}
