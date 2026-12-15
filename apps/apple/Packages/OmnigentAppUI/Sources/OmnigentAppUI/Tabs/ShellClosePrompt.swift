import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentTerminalStores
import OmnigentTerminalUI

struct ShellCloseTarget {
  let store: TerminalStore
  let terminalID: String
  let name: String?

  var lastInput: ContinuousClock.Instant? {
    (store.controllers[terminalID]?.connection as? CoreTerminalConnection)?.lastInput
  }
}

struct ShellClosePrompt {
  let pending: NativeValue<String?>
  let targets: @MainActor (String) -> [ShellCloseTarget?]
  let close: @MainActor (String) -> Void

  /// An idle check never holds up a prompt for longer than half a second.
  func present(in context: NativeViewContext) async {
    guard let id = pending.value, !Task.isCancelled else { return }
    let targets = targets(id)
    let started = ContinuousClock.now
    var finished = false
    let reader = Task {
      let readings = await Self.read(targets)
      guard !Task.isCancelled, pending.value == id else { return }
      finished = true
      let fresh =
        started.duration(to: .now) < .milliseconds(500)
        && targets.allSatisfy { $0?.lastInput.map { $0 < started } ?? true }
      let idle =
        !readings.isEmpty && readings.allSatisfy { if case .idle = $0 { true } else { false } }
      if fresh && idle {
        close(id)
      } else {
        confirm(id, message: Self.message(targets, readings: fresh ? readings : []), in: context)
      }
    }
    await withTaskCancellationHandler {
      do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
      guard !finished, !reader.isCancelled, pending.value == id else { return }
      reader.cancel()
      confirm(id, message: Self.message(targets, readings: []), in: context)
    } onCancel: {
      reader.cancel()
    }
  }

  private func confirm(_ id: String, message: String, in context: NativeViewContext) {
    let asked = context.confirm(
      "Close shell?", message: message, accept: "Close Shell", destructive: true,
      onCancel: { if pending.value == id { pending.value = nil } },
      action: { if pending.value == id { close(id) } })
    if !asked, pending.value == id { pending.value = nil }
  }

  private static func read(_ targets: [ShellCloseTarget?]) async -> [ShellActivity] {
    var readings: [ShellActivity] = []
    let tasks = targets.map { target in
      Task { () -> ShellActivity in
        guard let target else { return .unknown }
        return await target.store.terminals.shellActivity(target.terminalID)
      }
    }
    await withTaskCancellationHandler {
      for task in tasks { readings.append(await task.value) }
    } onCancel: {
      for task in tasks { task.cancel() }
    }
    return readings
  }

  static func message(_ targets: [ShellCloseTarget?], readings: [ShellActivity]) -> String {
    if targets.count == 1 {
      return message(targets.first.flatMap { $0 }?.name, activity: readings.first ?? .unknown)
    }
    return "This terminates \(targets.count) shells and ends any processes running in them."
  }

  static func message(_ name: String?, activity: ShellActivity) -> String {
    let shell = name ?? "the shell"
    if case .busy(let command, let jobs) = activity {
      let background = jobs.flatMap { $0 == 0 ? nil : "\($0) background job\($0 == 1 ? "" : "s")" }
      let processes = [command, background].compactMap { $0 }.joined(separator: " and ")
      if !processes.isEmpty { return "Closing \(shell) will stop \(processes)." }
    }
    return "This terminates \(shell) and ends any process running in it. This can’t be undone."
  }
}
