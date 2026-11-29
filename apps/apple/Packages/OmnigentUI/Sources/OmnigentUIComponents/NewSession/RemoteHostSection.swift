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
  let live: RemoteHostInventory?
  let run:
    @MainActor @Sendable (
      RemoteHostOperation, String, URL, @escaping @MainActor (RemoteHostEvent) -> Void
    ) throws -> AnyView

  /// Creates a provider with its instance names mapped to the last known hostname.
  public init(
    name: String, instanceTypes: [String], knownInstances: [String: String] = [:],
    supportsNames: Bool = false, canRestart: Bool = false, extensionModes: [String] = [],
    live: RemoteHostInventory? = nil,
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
    self.live = live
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
    if provider.live != nil {
      RemoteHostList(provider: provider, defaultType: instanceType, records: records, run: run)
    }
    Section("Create or start · \(provider.name)") {
      if provider.supportsNames { TextField("Instance name", text: $instanceName) }
      Picker("Instance type", selection: $instanceType) {
        ForEach(provider.instanceTypes, id: \.self) { Text($0).tag($0) }
      }
      Button("Launch Host") {
        run(.launch(instanceType), instanceName)
      }
    }
    if provider.live == nil {
      RemoteHostList(provider: provider, defaultType: instanceType, records: records, run: run)
    }
    if let preferences = provider.live?.preferences { RemoteHostPreferences(preferences) }
  }

  private static func freshName() -> String {
    "omni-" + UUID().uuidString.prefix(8).lowercased()
  }
}
