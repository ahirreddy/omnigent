import OmnigentCoreFFI
import OmnigentStores
import OmnigentTerminalStores
import OmnigentTerminalUI
import SwiftUI

struct ShellCloseTarget {
  let store: TerminalStore
  let terminalID: String
  let name: String?

  var lastInput: ContinuousClock.Instant? {
    (store.controllers[terminalID]?.connection as? CoreTerminalConnection)?.lastInput
  }
}

struct ShellClosePrompt: ViewModifier {
  @Binding var pending: String?
  let targets: (String) -> [ShellCloseTarget?]
  let close: (String) -> Void

  struct Confirmation {
    let id: String
    let message: String
  }
  @State private var confirmation: Confirmation?

  func body(content: Content) -> some View {
    content
      .task(id: pending) {
        confirmation = nil
        guard let id = pending else { return }
        let targets = targets(id)
        let started = ContinuousClock.now
        let reader = Task {
          let readings = await Self.read(targets)
          guard !Task.isCancelled, pending == id, confirmation == nil else { return }
          let fresh =
            started.duration(to: .now) < .milliseconds(500)
            && targets.allSatisfy { $0?.lastInput.map { $0 < started } ?? true }
          let idle =
            !readings.isEmpty && readings.allSatisfy { if case .idle = $0 { true } else { false } }
          if fresh && idle {
            close(id)
          } else {
            let message = Self.message(targets, readings: fresh ? readings : [])
            confirmation = Confirmation(id: id, message: message)
          }
        }
        defer { reader.cancel() }
        do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
        if pending == id, confirmation == nil {
          confirmation = Confirmation(
            id: id, message: Self.message(targets, readings: []))
        }
      }
      .alert(
        "Close shell?",
        isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
        presenting: confirmation
      ) { item in
        Button("Cancel", role: .cancel) { if pending == item.id { pending = nil } }
        Button("Close Shell", role: .destructive) { if pending == item.id { close(item.id) } }
      } message: {
        Text($0.message)
      }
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
