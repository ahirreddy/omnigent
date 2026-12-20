public import Foundation
import OmnigentPlatform

/// Changes the machine underneath a session. Its immutable launch profile stays on the server.
nonisolated public struct SandboxRuntime: Sendable {
  /// The only change available for the current machine state.
  public enum Action: Sendable {
    case keepAwake, longRunning, standard
  }

  /// The identity and state that the user sees before confirming a change.
  public struct Status: Decodable, Equatable, Sendable {
    /// Server-assigned host name.
    public let name: String
    /// Current lifecycle state.
    public let state: String
    /// Active compute size.
    public let flavor: String
    private let executionProfile: String
    fileprivate let environmentId: UUID

    /// The CLI calls the long-running compute size "small".
    public var action: Action? {
      guard ["standard", "small", "xl"].contains(flavor) else { return nil }
      switch state {
      case "ACTIVE": return flavor == "small" ? nil : .keepAwake
      case "STOPPED" where executionProfile.hasSuffix("-x86"):
        return flavor == "small" ? .standard : .longRunning
      default: return nil
      }
    }
  }

  /// A stale selection, failed command or unexpected provider response.
  public enum Failure: LocalizedError, Equatable {
    case changed, unconfirmed
    case command(String)
    case malformed(String)

    /// Message suitable for the runtime sheet.
    public var errorDescription: String? {
      switch self {
      case .changed: "The sandbox changed. Check its runtime again before making changes."
      case .unconfirmed:
        "The sandbox accepted the change but has not confirmed its new size. Check its runtime again."
      case .command(let problem): "The sandbox command failed. \(problem)"
      case .malformed(let problem): "Couldn’t read the sandbox status. \(problem)"
      }
    }
  }

  /// Only this provider can manage the selected host.
  public var provider: String { executable.lastPathComponent }
  private let executable: URL
  private let runner: any LocalProcessRunning

  /// Uses the same installed executable as the sandbox browser transport.
  public init(executable: URL, runner: any LocalProcessRunning = PosixSpawnProcessRunner()) {
    self.executable = executable
    self.runner = runner
  }

  /// Read-only. The core has already resolved a managed host owned by this account.
  public func status(of name: String) async throws -> Status {
    guard !name.isEmpty, !name.hasPrefix("-"), !name.utf8.contains(0) else { throw Failure.changed }
    return try await readStatus(["status", name], expected: name)
  }

  /// Revalidate the confirmed environment, even when a name has been reused. Never stop or wake it.
  public func apply(_ confirmed: Status) async throws {
    guard let action = confirmed.action, try await status(of: confirmed.name) == confirmed else {
      throw Failure.changed
    }
    try Task.checkCancellation()
    switch action {
    case .keepAwake:
      try await command(["extend", confirmed.name, "--for", "24h", "--quiet"])
    case .longRunning, .standard:
      let id = confirmed.environmentId.uuidString.lowercased()
      let size = action == .longRunning ? "small" : "standard"
      try await command(["set-flavor", "--env-id", id, "--flavor", size, "--json", "--quiet"])
      let updated = try await readStatus(["status", "--env-id", id], expected: confirmed.name)
      guard updated.environmentId == confirmed.environmentId, updated.flavor == size else {
        throw Failure.unconfirmed
      }
    }
  }

  private func readStatus(_ arguments: [String], expected name: String) async throws -> Status {
    let output = try await command(arguments + ["--json", "--quiet"])
    let status: Status
    do {
      status = try MacSandboxCLI.decodeStatus(
        Status.self, from: Data(output.utf8), executable: executable)
    } catch {
      throw Failure.malformed(error.localizedDescription)
    }
    guard status.name == name else { throw Failure.changed }
    return status
  }

  @discardableResult
  private func command(_ arguments: [String]) async throws -> String {
    let launch = LocalProcessLaunch(
      executable: executable, arguments: arguments, environment: ProcessInfo.processInfo.environment
    )
    let result: LocalCommandResult
    do throws(LocalServerError) {
      result = try await LocalCommand.run(
        launch, runner: runner, clock: SystemLocalServerClock(), timeout: .seconds(25),
        cancelOnDismiss: arguments.first == "status")
    } catch {
      throw Failure.command(error.message)
    }
    guard result.exit.isSuccess else {
      let detail = result.standardError.trimmingCharacters(in: .whitespacesAndNewlines)
      throw Failure.command(detail.isEmpty ? result.exit.summary : String(detail.prefix(600)))
    }
    return result.standardOutput
  }
}
