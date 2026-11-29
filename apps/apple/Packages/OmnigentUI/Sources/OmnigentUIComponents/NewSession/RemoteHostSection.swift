public import Foundation
public import SwiftUI

/// The installed provider's picker choices and action for opening its interactive launch.
public struct RemoteHostProvider: Sendable {
  let name: String
  let instanceTypes: [String]
  let launch: @MainActor @Sendable (String, URL) async throws -> Void

  /// Creates a picker whose launch action receives the selected type and server URL.
  public init(
    name: String, instanceTypes: [String],
    launch: @escaping @MainActor @Sendable (String, URL) async throws -> Void
  ) {
    self.name = name
    self.instanceTypes = instanceTypes
    self.launch = launch
  }
}

/// Access to the provider installed on this Mac.
public struct RemoteHostProviderSource: Sendable {
  let load: @MainActor @Sendable () throws -> RemoteHostProvider?

  /// Supplies the provider lookup to run when the sheet opens.
  public init(_ load: @escaping @MainActor @Sendable () throws -> RemoteHostProvider?) {
    self.load = load
  }
}

extension EnvironmentValues {
  /// Reads the local provider when the user opens Connect a Host.
  @Entry public var remoteHostProviderSource: RemoteHostProviderSource?
}

struct RemoteHostSection: View {
  let serverURL: String
  let provider: RemoteHostProvider
  @State private var instanceType: String
  @State private var status: String?
  @State private var isOpening = false

  init(serverURL: String, provider: RemoteHostProvider) {
    self.serverURL = serverURL
    self.provider = provider
    _instanceType = State(initialValue: provider.instanceTypes.first ?? "")
  }

  var body: some View {
    Section(provider.name) {
      Picker("Instance type", selection: $instanceType) {
        ForEach(provider.instanceTypes, id: \.self) { Text($0).tag($0) }
      }
      Button("Launch Host") {
        isOpening = true
        Task {
          defer { isOpening = false }
          do {
            guard let url = URL(string: serverURL) else { throw URLError(.badURL) }
            try await provider.launch(instanceType, url)
            status =
              "Follow the launch in the Omni terminal. When the host connects, choose Done to refresh the Host menu."
          } catch {
            status = error.localizedDescription
          }
        }
      }
      .disabled(isOpening)
      if let status { Text(status).font(.callout) }
    }
  }
}
