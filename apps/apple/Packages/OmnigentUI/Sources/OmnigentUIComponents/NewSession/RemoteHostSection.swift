public import Foundation
public import SwiftUI

/// The CLI's available instances, capabilities and interactive runner.
public struct RemoteHostProvider: Sendable {
  let name: String
  let instanceTypes: [String]
  let knownInstances: [String: String]
  let supportsNames: Bool
  let canRestart: Bool
  let extensionModes: [String]
  let run:
    @MainActor @Sendable (
      RemoteHostOperation, String, URL, @escaping @MainActor (RemoteHostEvent) -> Void
    ) throws -> AnyView

  /// Creates a provider with its instance names mapped to the last known hostname.
  public init(
    name: String, instanceTypes: [String], knownInstances: [String: String] = [:],
    supportsNames: Bool = false, canRestart: Bool = false, extensionModes: [String] = [],
    run:
      @escaping @MainActor @Sendable (
        RemoteHostOperation, String, URL, @escaping @MainActor (RemoteHostEvent) -> Void
      ) throws -> AnyView
  ) {
    self.name = name
    self.instanceTypes = instanceTypes
    self.knownInstances = knownInstances
    self.supportsNames = supportsNames
    self.canRestart = canRestart
    self.extensionModes = extensionModes
    self.run = run
  }
}

/// Access to the installed provider and the history shared across sheets.
public struct RemoteHostProviderSource: Sendable {
  let load: @MainActor @Sendable () throws -> RemoteHostProvider?
  let history: RemoteHostLaunchHistory

  /// Supplies the provider lookup to run when the manager opens.
  public init(
    history: RemoteHostLaunchHistory = .shared,
    load: @escaping @MainActor @Sendable () throws -> RemoteHostProvider?
  ) {
    self.history = history
    self.load = load
  }
}

extension EnvironmentValues {
  /// Local host management in an edition that supports it.
  @Entry public var remoteHostProviderSource: RemoteHostProviderSource?
}

struct RemoteHostSection: View {
  let provider: RemoteHostProvider
  let records: [RemoteHostRecord]
  let run: (RemoteHostOperation, String) -> Void
  @State private var instanceType: String
  @State private var instanceName: String
  @State private var restart: String?

  init(
    provider: RemoteHostProvider, records: [RemoteHostRecord],
    run: @escaping (RemoteHostOperation, String) -> Void
  ) {
    self.provider = provider
    self.records = records.filter { $0.provider == provider.name }
    self.run = run
    _instanceType = State(initialValue: provider.instanceTypes.first ?? "")
    _instanceName = State(initialValue: provider.supportsNames ? Self.freshName() : "")
  }

  var body: some View {
    Section("Create or start · \(provider.name)") {
      if provider.supportsNames { TextField("Instance name", text: $instanceName) }
      Picker("Instance type", selection: $instanceType) {
        ForEach(provider.instanceTypes, id: \.self) { Text($0).tag($0) }
      }
      Button("Launch Host") {
        run(.launch(instanceType), instanceName)
      }
    }
    if !names.isEmpty {
      Section("Known hosts") {
        ForEach(names, id: \.self) { name in
          LabeledContent {
            Menu("Actions") {
              Button("Start and connect") {
                run(.launch(lastType(name) ?? instanceType), name)
              }
              if !provider.extensionModes.isEmpty {
                Menu("Extend") {
                  ForEach(provider.extensionModes, id: \.self) { mode in
                    Button(mode.capitalized) { run(.extend(mode), name) }
                  }
                }
              }
              if provider.canRestart { Button("Restart…") { restart = name } }
            }
            .fixedSize()
          } label: {
            VStack(alignment: .leading) {
              Text(name.isEmpty ? "Default instance" : name)
              if let hostname = provider.knownInstances[name]
                ?? records.first(where: { $0.name == name && $0.hostname != nil })?.hostname
              {
                Text(hostname).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
              }
            }
          }
        }
      }
      .alert(
        "Restart \(restart?.isEmpty == true ? "the default instance" : restart ?? "")?",
        isPresented: Binding(get: { restart != nil }, set: { if !$0 { restart = nil } }),
        presenting: restart
      ) { target in
        Button("Restart", role: .destructive) { run(.restart(lastType(target)), target) }
        Button("Cancel", role: .cancel) {}
      } message: { _ in
        Text(
          "Running work on this host will be interrupted. Omni will reconnect it to this server after it starts."
        )
      }
    }
  }

  private var names: [String] {
    Set(provider.knownInstances.keys).union(
      records.compactMap {
        $0.hostname != nil || $0.exitCode == 0 ? $0.name : nil
      }
    ).sorted()
  }

  private func lastType(_ name: String) -> String? {
    for record in records
    where record.name == name && (record.hostname != nil || record.exitCode == 0) {
      switch record.operation {
      case .launch(let type): return type
      case .restart(let type): if let type { return type }
      case .extend: continue
      }
    }
    return nil
  }

  private static func freshName() -> String {
    "omni-" + UUID().uuidString.prefix(8).lowercased()
  }
}
