import Synchronization

final class Rendezvous<Value: Sendable>: Sendable {
  private struct State {
    var values: [Value] = []
    var waiters: [CheckedContinuation<Value, Never>] = []
  }
  private let state = Mutex(State())
  func push(_ value: Value) {
    let waiter = state.withLock { state -> CheckedContinuation<Value, Never>? in
      if state.waiters.isEmpty {
        state.values.append(value)
        return nil
      }
      return state.waiters.removeFirst()
    }
    waiter?.resume(returning: value)
  }
  func next() async -> Value {
    await withCheckedContinuation { (cont: CheckedContinuation<Value, Never>) in
      let ready = state.withLock { state -> Value? in
        if state.values.isEmpty {
          state.waiters.append(cont)
          return nil
        }
        return state.values.removeFirst()
      }
      if let ready { cont.resume(returning: ready) }
    }
  }
}
