public import Foundation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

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
    ) throws -> NativeView

  /// Creates a provider with its instance names mapped to the last known hostname.
  public init(
    name: String, instanceTypes: [String], knownInstances: [String: String] = [:],
    supportsNames: Bool = false, canRestart: Bool = false, extensionModes: [String] = [],
    live: RemoteHostInventory? = nil,
    run:
      @escaping @MainActor @Sendable (
        RemoteHostOperation, String, URL, @escaping @MainActor (RemoteHostEvent) -> Void
      ) throws -> NativeView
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

extension NativeViewContext {
  /// Local host management in an edition that supports it.
  public var remoteHostProviderSource: RemoteHostProviderSource? {
    get { self[RemoteHostProviderSourceOption.self] }
    set { self[RemoteHostProviderSourceOption.self] = newValue }
  }

  private enum RemoteHostProviderSourceOption: NativeContextKey {
    static let defaultValue: RemoteHostProviderSource? = nil
  }
}

struct RemoteHostSection {
  let provider: RemoteHostProvider
  let records: [RemoteHostRecord]
  let run: (RemoteHostOperation, String) -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    let instanceType = NativeValue.local(provider.instanceTypes.first ?? "")
    let name = NativeValue.local(
      provider.supportsNames ? "omni-" + UUID().uuidString.prefix(8).lowercased() : "")
    let stack = NativeStack(.vertical, spacing: Theme.Spacing.large)
    let list = RemoteHostList(
      provider: provider, defaultType: instanceType,
      records: records.filter { $0.provider == provider.name }, run: run
    ).makeView(in: context)
    if provider.live != nil { stack.append(list) }
    let create = context.formSection("Create or start · \(provider.name)")
    if provider.supportsNames {
      create.append(ContentField("Instance name", text: name, in: context))
    }
    if !provider.instanceTypes.isEmpty {
      create.append(
        context.formChoice(
          "Instance type", selection: instanceType,
          options: provider.instanceTypes.map { ($0, $0) }))
    }
    create.append(
      ContentAction("Launch Host", in: context) { run(.launch(instanceType.value), name.value) })
    stack.append(create)
    if provider.live == nil { stack.append(list) }
    if let preferences = provider.live?.preferences {
      stack.append(
        context.formSection(views: [RemoteHostPreferences(preferences).makeView(in: context)]))
    }
    return stack
  }
}
