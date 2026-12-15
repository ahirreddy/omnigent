import Foundation
import Observation
import OmnigentPlatform
import Testing

@MainActor
@Suite("Native control observation")
struct NativeObservationTests {
  @MainActor @Observable final class Model {
    var text: String?
    var selected = false
  }

  @Test("Defaults posted while the main thread is busy return before UI delivery")
  func backgroundDefaults() async throws {
    var callbacks = 0
    let observation = NativeDefaultsObservation(.standard) { callbacks += 1 }
    defer { withExtendedLifetime(observation) {} }
    NotificationCenter.default.post(
      name: UserDefaults.didChangeNotification, object: UserDefaults.standard)
    #expect(callbacks == 1)
    try postWhileMainThreadBusy()
    #expect(callbacks == 1)
    let deadline = ContinuousClock.now + .seconds(1)
    while callbacks == 1 && ContinuousClock.now < deadline { await Task.yield() }
    #expect(callbacks > 1)
  }

  private func postWhileMainThreadBusy() throws {
    let posted = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
      NotificationCenter.default.post(
        name: UserDefaults.didChangeNotification, object: UserDefaults.standard)
      posted.signal()
    }
    // Recreate the dependency between main-thread layout and a worker holding a text lock.
    try #require(posted.wait(timeout: .now() + 1) == .success)
  }

  @Test("The controls sharing a local edit observe the latest value and keep other fields")
  func localValue() async throws {
    struct Draft {
      var name = "Initial"
      var pinned = false
    }
    let draft = NativeValue.local(Draft())
    let name = draft.name
    var updates: [String] = []
    let observer = NativeObservation()
    observer.bind {
      name.value
    } update: {
      updates.append($0)
    }
    draft.pinned.value = true
    name.value = "Edited"
    try await Task.sleep(for: .milliseconds(20))
    #expect(draft.value.pinned)
    #expect(updates == ["Initial", "Edited"])
  }

  @Test("The first nil is delivered and burst edits publish only the final changed projection")
  func projections() async throws {
    let observation = NativeObservation()
    let model = Model()
    var values: [String?] = []
    var reads = 0
    observation.bind {
      reads += 1
      return model.text?.lowercased()
    } update: { value in
      values.append(value)
      _ = model.selected
    }
    #expect(values == [nil])
    model.selected = true
    try await Task.sleep(for: .milliseconds(20))
    #expect(reads == 1)
    model.text = "Draft"
    model.text = "Final"
    try await Task.sleep(for: .milliseconds(20))
    #expect(values == [nil, "final"])
    #expect(reads == 2)
    model.text = "FINAL"
    try await Task.sleep(for: .milliseconds(20))
    #expect(values == [nil, "final"])
    #expect(reads == 3)
    model.text = nil
    try await Task.sleep(for: .milliseconds(20))
    #expect(values == [nil, "final", nil])
  }

  @Test("A pass follows its current reads and a pending change cannot refresh a replacement")
  func replacement() async throws {
    let observation = NativeObservation()
    let model = Model()
    var values: [String] = []
    observation.observe {
      values.append(model.selected ? model.text ?? "empty" : "hidden")
    }
    model.text = "first"
    try await Task.sleep(for: .milliseconds(20))
    #expect(values == ["hidden"])
    model.selected = true
    try await Task.sleep(for: .milliseconds(20))
    #expect(values == ["hidden", "first"])
    model.text = "discard"
    observation.observe { values.append(model.selected ? "selected" : "inactive") }
    try await Task.sleep(for: .milliseconds(20))
    #expect(values == ["hidden", "first", "selected"])
    model.selected = false
    observation.cancel()
    try await Task.sleep(for: .milliseconds(20))
    #expect(values == ["hidden", "first", "selected"])
  }
}
