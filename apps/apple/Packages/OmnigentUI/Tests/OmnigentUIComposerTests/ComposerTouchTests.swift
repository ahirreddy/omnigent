import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

#if os(macOS)
  import AppKit
#endif

/// The touch composer (iPhone and iPad): no Escape, Stop in reach, and a compact bar.
@Suite("Touch composer", .serialized)
struct ComposerTouchTests {
  private func rules(_ state: ComposerViewState, draft: String = "", layout: ComposerLayoutStyle)
    -> ComposerSendRules
  {
    ComposerSendRules(state: state, draft: draft, canQueue: true, layout: layout)
  }

  @Test("placeholders say what a send does, as the web's do; the Mac's also name the keys")
  func placeholders() {
    var running = ComposerSamples.running
    running.queue = []
    let touch = rules(running, layout: .touch)
    #expect(touch.placeholder == "Steer the agent\u{2026}")
    #expect(!touch.placeholder.contains("Esc"))
    #expect(
      rules(running, layout: .card).placeholder
        == "Steer the agent \u{2014} \u{21B5} to send now, \u{2325}\u{2318}\u{21B5} to queue for later, "
        + "Esc to stop")

    var queueing = ComposerSamples.running
    queueing.canSteer = false
    #expect(
      rules(queueing, layout: .touch).placeholder == "Send a follow-up (queued)\u{2026}")
    #expect(
      rules(queueing, layout: .card).placeholder
        == "Send a follow-up (queued) \u{2014} \u{21B5} to queue for later, Esc to stop")
    // Queued messages keep their order, so Return queues and the alternative steers.
    #expect(
      rules(ComposerSamples.running, layout: .card).placeholder
        == "Send a follow-up (queued) \u{2014} \u{21B5} to queue for later, "
        + "\u{2325}\u{2318}\u{21B5} to send now, Esc to stop")

    #expect(rules(ComposerSamples.idle, layout: .touch).placeholder == "Send a message\u{2026}")
    #expect(
      rules(ComposerSamples.idle, layout: .card).placeholder
        == "Send a message \u{2014} \u{21B5} to send, \u{21E7}\u{21B5} for a new line")
    var commandReturn = ComposerSamples.idle
    commandReturn.submitWithCommandReturn = true
    #expect(
      rules(commandReturn, layout: .card).placeholder
        == "Send a message \u{2014} \u{2318}\u{21B5} to send, \u{21B5} for a new line")
    // Why sending waits replaces the prompt.
    var loading = ComposerSamples.idle
    loading.availability = .unavailable(reason: "Waiting for the session to load\u{2026}")
    #expect(
      rules(loading, layout: .touch).placeholder == "Waiting for the session to load\u{2026}")
    // A new session keeps its own prompt.
    #expect(!rules(ComposerSamples.start, layout: .touch).placeholder.contains("Send a message"))
    #expect(
      rules(ComposerSamples.start, layout: .card).placeholder
        == "Describe a task to start a new session\u{2026}")
  }

  #if os(macOS)
    @Test("the Mac's pill is one 48 pt row; the controls row sits under it")
    func pillHeight() throws {
      // Running, with the task indicators in the row under the pill.
      var running = runningNoQueue
      running.tray?.indicators = ComposerTaskIndicators(
        backgroundTasks: 2,
        subagents: [
          SubagentChild(id: "a", sectionID: "child-a", title: "Tests", status: .needsYou),
          SubagentChild(id: "b", sectionID: "child-b", title: "Docs", status: .working),
        ],
        goal: ComposerGoal(objective: "Ship the token refresh fix", status: "active"))
      let states = [("idle", ComposerSamples.idle), ("running", running)]
      for (name, state) in states {
        for scheme in [InterfaceScheme.light, .dark] {
          let composer = ComposerView(
            draft: .constant(""), state: state, actions: ComposerActions(send: {}, interrupt: {})
          )
          let rendered = try RenderSupport.render(
            width: 760, scheme: scheme, layout: .regular
          ) { values in
            var context = values
            context.composerLayoutStyle = .card
            context.appearsActive = false
            context.omnigentTheme = .omni
            return composer.makeView(in: context)
          }
          try RenderSupport.write(rendered, name: "composer-pill-\(name)-\(scheme)")
          // Points: 12 pt margins, the 48 pt pill, the controls row, with rounding slack.
          let points = rendered.size.height / (NSScreen.main?.backingScaleFactor ?? 2)
          #expect(points <= 120, "\(name) composer is \(points) pt")
        }
      }
    }
  #endif

  #if os(macOS)
    @Test("the idle touch bar is about the competitors' height")
    func collapsedHeight() throws {
      for (name, state) in [("idle", ComposerSamples.idle), ("running", runningNoQueue)] {
        let bar = ComposerView(
          draft: .constant(""), state: state, actions: ComposerActions(send: {}, interrupt: {})
        )
        let rendered = try RenderSupport.render(
          width: 390, scheme: .light, layout: .compact
        ) { values in
          var context = values
          context.composerLayoutStyle = .touch
          context.omnigentTheme = .omni
          return bar.makeView(in: context)
        }
        try RenderSupport.write(rendered, name: "composer-touch-\(name)")
        // Points: one 44 pt row, 2 pt card padding and 6 pt margins, with rounding slack.
        let points = rendered.size.height / (NSScreen.main?.backingScaleFactor ?? 2)
        #expect(points <= 64, "\(name) bar is \(points) pt")
      }
    }
  #endif

  private var runningNoQueue: ComposerViewState {
    var state = ComposerSamples.running
    state.queue = []
    return state
  }
}

#if os(iOS)
  import UIKit

  /// Keeps the mounted control across model updates, as the conversation does.
  final class ComposerTouchHost: NativeSlot {
    private let observation = NativeObservation()

    init(_ render: @escaping @MainActor (UIView?, NativeViewContext) -> UIView) {
      super.init(frame: .zero)
      observation.observe { [weak self] in
        guard let self else { return }
        let updated = render(content, NativeViewContext(view: self))
        if content !== updated { content = updated }
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
  }
#endif
