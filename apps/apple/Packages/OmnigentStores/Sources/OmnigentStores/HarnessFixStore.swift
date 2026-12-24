import Foundation
public import Observation
public import OmnigentCoreFFI
import os

/// Where fixing a harness stands, as the web's `HarnessFixDialog` phases.
public enum HarnessFixPhase: Equatable, Sendable {
  case idle
  case confirmSwitch(account: String?)
  case working(String)
  case deviceCode(HarnessLoginStart)
  case waitingForOtherSignIn
  case runCommand(String, stillNotReady: Bool)
  case managedGateway(stillNotReady: Bool)
  case needsSetup(String)
  case failed(String)
  case done(String)
}

/// Fixes one harness on one host beyond first setup.
@Observable
public final class HarnessFixStore {
  /// The flow's phase.
  public private(set) var phase: HarnessFixPhase = .idle
  /// A Check Again is in flight.
  public private(set) var isChecking = false
  /// The harness's startup command on each `host/harness`.
  public private(set) var startup: [String: CreationLoad<HarnessStartupRead>] = [:]

  @ObservationIgnored private let core: ClientCore
  @ObservationIgnored private let setup: HarnessSetupStore
  @ObservationIgnored private let pollInterval: Duration
  @ObservationIgnored private var poll: Task<Void, Never>?
  @ObservationIgnored private var activeLogin: PendingLogin?
  @ObservationIgnored private var run = 0

  init(core: ClientCore, setup: HarnessSetupStore, pollInterval: Duration = .seconds(2)) {
    self.core = core
    self.setup = setup
    self.pollInterval = pollInterval
  }

  /// Starts fixing `harness` on `hostID` in `mode`.
  public func begin(_ mode: HarnessFixMode, detail: HarnessDetail, hostID: String) async {
    cancel()
    switch mode {
    case .switch:
      phase = .confirmSwitch(account: detail.account?.identity)
    case .update, .install:
      await install(detail: detail, hostID: hostID, updating: mode == .update)
    case .reconfigure:
      await beginSignIn(
        detail: detail, hostID: hostID, command: detail.personalLoginCommand,
        fallback: "Set up \(detail.name) on \(detail.hostName).")
    }
  }

  private func beginSignIn(
    detail: HarnessDetail, hostID: String, command: String?, fallback: String
  ) async {
    if detail.supportsDeviceLogin {
      await startDeviceLogin(detail: detail, hostID: hostID)
    } else if let command {
      phase = .runCommand(command, stillNotReady: false)
    } else {
      phase = .needsSetup(fallback)
    }
  }

  /// Shows the instructions for configuring a managed gateway on the host.
  public func beginManagedGateway() {
    cancel()
    phase = .managedGateway(stillNotReady: false)
  }

  /// Signs the host out, then signs in again.
  public func confirmSwitch(detail: HarnessDetail, hostID: String, email: String?) async {
    await runStep("Signing out of \(detail.name) on \(detail.hostName)\u{2026}") { id in
      let snapshot = try await core.signOutHarness(hostId: hostID, harness: detail.harness)
      guard id == run else { return }
      setup.apply(snapshot, hostID: hostID)
      let command = setup.catalog.value.flatMap {
        harnessPersonalLoginCommand(catalog: $0, harness: detail.harness, email: email)
      }
      await beginSignIn(
        detail: detail, hostID: hostID, command: command,
        fallback: "Sign in to \(detail.name) on \(detail.hostName).")
    }
  }

  /// Starts Codex's device sign-in and polls it until it finishes.
  public func startDeviceLogin(detail: HarnessDetail, hostID: String) async {
    await runStep("Starting sign-in on \(detail.hostName)\u{2026}") { id in
      let outcome = try await core.startHarnessLogin(hostId: hostID, harness: detail.harness)
      let loginID: String
      switch outcome {
      case .started(let login):
        loginID = login.loginId
        if id == run { phase = .deviceCode(login) }
      case .busy(let busyID):
        loginID = busyID
        if id == run { phase = .waitingForOtherSignIn }
      }
      guard id == run else {
        await cancelLogin(hostID: hostID, harness: detail.harness, loginID: loginID)
        return
      }
      activeLogin = PendingLogin(hostID: hostID, harness: detail.harness, id: loginID)
      poll = Task { [weak self] in
        await self?.pollLogin(loginID, detail: detail, hostID: hostID, run: id)
      }
    }
  }

  /// Asks the host to check the harness again after a command run there.
  public func checkAgain(detail: HarnessDetail, hostID: String) async {
    guard !isChecking else { return }
    isChecking = true
    defer { isChecking = false }
    await runStep { id in
      let snapshot = try await core.refreshHarnesses(hostId: hostID)
      guard id == run else { return }
      setup.apply(snapshot, hostID: hostID)
      if harnessSnapshotIsReady(snapshot: snapshot, harness: detail.harness) {
        phase = .done("\(detail.name) is ready on \(detail.hostName).")
      } else if case .runCommand(let command, _) = phase {
        phase = .runCommand(command, stillNotReady: true)
      } else if case .managedGateway = phase {
        phase = .managedGateway(stillNotReady: true)
      }
    }
  }

  /// Reads `harness`'s startup command on `hostID` once.
  public func loadStartup(harness: String, hostID: String, hostName: String) async {
    let key = "\(hostID)/\(harness)"
    guard startup[key] == nil else { return }
    await loadEntry(on: self, \.startup, for: key) {
      try await core.harnessStartup(hostId: hostID, harness: harness, hostName: hostName)
    }
  }

  /// Stops the flow: stops polling and cancels a pending sign-in on the host.
  public func cancel() {
    run += 1
    poll?.cancel()
    poll = nil
    if let login = activeLogin {
      activeLogin = nil
      Task { await cancelLogin(hostID: login.hostID, harness: login.harness, loginID: login.id) }
    }
    if phase != .idle { phase = .idle }
  }

  private func install(detail: HarnessDetail, hostID: String, updating: Bool) async {
    let working =
      updating
      ? "Updating \(detail.name) to the latest version on \(detail.hostName)\u{2026}"
      : "Installing \(detail.name) on \(detail.hostName)\u{2026}"
    await runStep(working) { id in
      let outcome = try await core.installHarnessReporting(hostId: hostID, harness: detail.harness)
      guard id == run else { return }
      setup.apply(outcome.snapshot, hostID: hostID)
      if harnessSnapshotIsReady(snapshot: outcome.snapshot, harness: detail.harness) {
        let version = outcome.version.map { " \($0)" } ?? ""
        phase = .done("\(detail.name)\(version) is ready on \(detail.hostName).")
      } else {
        phase = .needsSetup(
          "\(detail.name) was \(updating ? "updated" : "installed") but still needs to be set up on \(detail.hostName)."
        )
      }
    }
  }

  private func runStep(_ message: String? = nil, _ body: (Int) async throws -> Void) async {
    let id = message == nil ? run : nextRun()
    if let message { phase = .working(message) }
    do { try await body(id) } catch { fail(error, run: id) }
  }

  private func pollLogin(_ loginID: String, detail: HarnessDetail, hostID: String, run id: Int)
    async
  {
    while !Task.isCancelled, id == run {
      do {
        try await Task.sleep(for: pollInterval)
        let status = try await core.harnessLoginStatus(
          hostId: hostID, harness: detail.harness, loginId: loginID)
        guard id == run else { return }
        switch status.state {
        case .pending:
          continue
        case .succeeded:
          activeLogin = nil
          await finishLogin(status.snapshot, detail: detail, hostID: hostID, run: id)
        case .failed, .cancelled, .expired:
          activeLogin = nil
          phase = .failed(status.error ?? "The sign-in did not complete.")
        }
        return
      } catch is CancellationError {
        return
      } catch {
        activeLogin = nil
        fail(error, run: id)
        return
      }
    }
  }

  private func finishLogin(
    _ reported: HarnessHostSnapshot, detail: HarnessDetail, hostID: String, run id: Int
  ) async {
    var snapshot = reported
    if snapshot.harnesses == nil {
      do {
        snapshot = try await core.refreshHarnesses(hostId: hostID)
      } catch {
        fail(error, run: id)
        return
      }
    }
    guard id == run else { return }
    setup.apply(snapshot, hostID: hostID)
    let identity = setup.detail(harness: detail.harness, name: detail.name, hostID: hostID)?
      .account?.identity
    phase = .done(
      "\(detail.name) is ready on \(detail.hostName)."
        + (identity.map { " Signed in as \($0)." } ?? ""))
  }

  private func cancelLogin(hostID: String, harness: String, loginID: String) async {
    do {
      try await core.cancelHarnessLogin(hostId: hostID, harness: harness, loginId: loginID)
    } catch {
      // The sign-in may already have finished on the host; nothing is waiting on it.
      Self.logger.error("Cancelling sign-in \(loginID) failed: \(coreError(error).message)")
    }
  }

  private func nextRun() -> Int {
    poll?.cancel()
    poll = nil
    run += 1
    return run
  }

  private func fail(_ error: any Error, run id: Int) {
    guard id == run else { return }
    phase = .failed(coreError(error).message)
  }

  private static let logger = Logger(subsystem: "ai.omnigent", category: "harness-fix")
}

private struct PendingLogin {
  let hostID: String
  let harness: String
  let id: String
}

extension ConnectionStore {
  /// Fixes for harnesses beyond setup, over `setup`'s catalog.
  public func harnessFix(setup: HarnessSetupStore) -> HarnessFixStore? {
    core.map { HarnessFixStore(core: $0, setup: setup) }
  }
}
