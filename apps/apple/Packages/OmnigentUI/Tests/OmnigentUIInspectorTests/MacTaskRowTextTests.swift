#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents

  @MainActor
  @Suite("Mac task inspector clocks and labels")
  struct MacTaskRowTextTests {
    @Test("Live labels use the shared task formatter and keep their native fields")
    func liveText() throws {
      let now = Date(timeIntervalSince1970: 1_795_080_500)
      let row = TaskRowState(
        id: "build", number: 1, name: "Build", state: .running,
        stateLabel: "Running", detail: .started(since: now, text: "Compiling"),
        runningSince: now)
      let view = MacTaskRowTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 55))
      view.show(row, emphasized: true, environment: NativeViewContext(), now: now)
      let field = try #require(
        view.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == "1s" })
      let height = view.textHeight(width: 300)
      view.refresh(at: now.addingTimeInterval(106))
      #expect(field.stringValue == "1m 46s")
      #expect(view.accessibilityLabel()?.contains("Started 1m ago · Compiling") == true)
      #expect(view.textHeight(width: 300) == height)
      #expect(view.hitTest(NSPoint(x: 5, y: 5)) == nil)
    }

    @Test("Only rows with live timestamps participate and the last removal stops the clock")
    func subscriptionChanges() {
      let now = Date.now
      var row = TaskRowState(
        id: "tests", number: 2, name: "Tests", state: .running,
        stateLabel: "Running", detail: .started(since: now, text: nil))
      let view = MacTaskRowTextView()
      let clock = TaskRowClock()
      func update() {
        view.show(row, emphasized: true, environment: NativeViewContext(), now: now)
        clock.set(view, active: true)
      }
      update()
      #expect(clock.cadence == .relative)
      row.runningSince = now
      update()
      #expect(clock.cadence == .elapsed)
      row.endedAt = now
      row.detail = .text("Passed")
      update()
      #expect(clock.cadence == nil)
      #expect(view.accessibilityLabel()?.contains("Passed") == true)
      row.endedAt = nil
      update()
      clock.set(view, active: false)
      #expect(clock.cadence == nil)
    }
  }
#endif
