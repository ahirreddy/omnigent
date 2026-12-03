#if os(macOS) || os(iOS)
  import SwiftUI

  @testable import OmnigentUIComponents
#endif

#if os(macOS)
  import AppKit
  import OmnigentViewTesting

  /// Hosts a piece of the transcript off screen, with animations off so a click's result is there
  /// when the click returns.
  @MainActor
  func transcriptScreen(
    _ view: some View, actions: ConversationActions = ConversationActions(), width: CGFloat = 700,
    height: CGFloat = 500, layout: LayoutWidth = .regular
  ) -> OffscreenWindow<AnyView> {
    OffscreenWindow(
      AnyView(
        view
          .environment(\.conversationActions, actions)
          .environment(\.layoutWidth, layout)
          .environment(\.flattensGlass, true)
          .transaction { transaction in
            transaction.disablesAnimations = true
            transaction.animation = nil
          }
          .frame(width: width, height: height, alignment: .topLeading)),
      width: width, height: height)
  }

  /// Takes the keyboard from the window's views. With the system's keyboard navigation on (a CI
  /// image's setting) a window gives the keyboard to its first control as it opens, and a row
  /// then shows at rest what it reveals on focus.
  @MainActor
  func restKeyboard(_ screen: OffscreenWindow<AnyView>) {
    screen.window.makeFirstResponder(nil)
    screen.settle()
  }

  /// Lets what a click or a view's `task` started finish: a run loop spun inside the test's job
  /// would hold those tasks back on the main queue, so this suspends instead. It returns once the
  /// window is at rest, within `milliseconds`; a task's later `Task.sleep` is not waited for.
  @MainActor
  func letTasksRun(_ screen: OffscreenWindow<AnyView>, milliseconds: Int = 60) async throws {
    await screen.settleTasks(limit: .milliseconds(milliseconds))
  }

  /// Lets a transcript's opening end: its wait for the framing scroll to land, which takes as
  /// long as this machine's timers and main thread make it, and then what follows that wait.
  @MainActor
  func letOpeningEnd(_ screen: OffscreenWindow<AnyView>) async throws {
    try await TranscriptFollow.waitForFrameLanding()
    await screen.settleTasks(limit: .milliseconds(300))
  }

  /// Whether `condition` comes true within ten seconds, for what takes however long the machine
  /// and the suites running beside this one let it. The limit is in time, whatever a check costs.
  @MainActor
  func waitUntil(
    _ screen: OffscreenWindow<AnyView>, _ condition: @MainActor () throws -> Bool
  ) async throws -> Bool {
    try await screen.waitUntil(timeout: .seconds(10), condition)
  }

  /// The selection popup reads the selection when its event monitor sees an event, which only
  /// `NSApp.sendEvent` delivers; a key up reaches nothing else here.
  @MainActor
  func announceSelection(_ screen: OffscreenWindow<AnyView>) async throws {
    let event = NSEvent.keyEvent(
      with: .keyUp, location: .zero, modifierFlags: [],
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: screen.window.windowNumber,
      context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 0)
    guard let event else { throw OffscreenWindowError.notFound("key up event") }
    NSApp.sendEvent(event)
    try await letTasksRun(screen)
  }

  /// Where named pieces of a view landed, from the top left of the screen.
  @MainActor
  final class FrameLog {
    fileprivate(set) var frames: [String: CGRect] = [:]
  }

  extension View {
    /// Records this view's frame under `name`, in window coordinates.
    func recordingFrame(_ name: String, in log: FrameLog) -> some View {
      onGeometryChange(for: CGRect.self) { proxy in
        proxy.frame(in: .global)
      } action: { frame in
        log.frames[name] = frame
      }
    }
  }

  extension OffscreenWindow {
    /// The first context menu found on a grid of points: a menu only answers over drawn content.
    func firstContextMenu(step: CGFloat = 12) throws -> NSMenu? {
      for row in stride(from: step / 2, to: host.bounds.height, by: step) {
        for column in stride(from: step / 2, to: host.bounds.width, by: step) {
          if let menu = try contextMenu(at: CGPoint(x: column, y: row)) { return menu }
        }
      }
      return nil
    }

    /// The context menu that offers `title`, looked for down three columns of the window.
    func contextMenu(offering title: String) throws -> NSMenu? {
      for row in stride(from: CGFloat(2), to: host.bounds.height, by: 4) {
        for column in [CGFloat(20), 100, 300] where column < host.bounds.width {
          if let menu = try contextMenu(at: CGPoint(x: column, y: row)),
            menu.item(withTitle: title) != nil
          {
            return menu
          }
        }
      }
      return nil
    }
  }

  /// What the test's private pasteboard holds.
  @MainActor
  func copiedText() -> String? {
    SystemSideEffects.pasteboard.string(forType: .string)
  }

  /// A menu's item titles, without the empty one a button-style menu starts with.
  @MainActor
  func titles(of menu: NSMenu) -> [String] {
    menu.items.map(\.title).filter { !$0.isEmpty }
  }
#endif

#if os(macOS) || os(iOS)
  /// What the views under test asked the host to do, in order.
  @MainActor
  final class HostLog {
    private(set) var entries: [String] = []

    func add(_ entry: String) {
      entries.append(entry)
    }

    func clear() {
      entries.removeAll()
    }
  }

  /// Rows of each kind, with only what a test cares about spelled out.
  nonisolated enum TranscriptFixture {
    /// A 96x60 PNG: a blue field with a lighter band.
    static let samplePNG = Data(
      base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAGAAAAA8CAIAAAAWtijjAAAAcUlEQVR42u3XMREAIAwAsWpCE2JRUhvgoBtLm7tXkO1j7aOiQ"
        + "AAIECBAgAABAiRAgAABAgQIECABAgQIECBALYAyr4oAAQIECBAgQIAACRCgH0B21M0DAgQIECBAgAQIECBAgAABAiR"
        + "AgAABAgQI0IAeBoIvrGrehNsAAAAASUVORK5CYII=")

    static let header = SessionHeader(id: "session-1", title: "A session")

    static func activityRow(
      _ kind: ActivityKind, id: String = "row", title: String = "Title", summary: String = "",
      status: String? = nil, details: [DetailSection] = [], isFailure: Bool = false,
      recovery: FailureRecovery? = nil, isStreaming: Bool = false,
      attachments: [Attachment] = []
    ) -> Row {
      Row(
        id: id, role: .tool, isStreaming: isStreaming,
        activity: Activity(
          kind: kind, title: title, summary: summary, status: status, details: details,
          isFailure: isFailure, recovery: recovery),
        attachments: attachments)
    }

    static func toolCall(
      _ id: String, title: String = "Bash", summary: String = "ls -la",
      status: String? = "completed",
      details: [DetailSection] = [], isFailure: Bool = false, attachments: [Attachment] = []
    ) -> Row {
      Row(
        id: id, role: .tool,
        activity: Activity(
          kind: .toolCall, title: title, summary: summary, status: status, details: details,
          isFailure: isFailure),
        attachments: attachments, callId: id, responseId: "resp-1")
    }

    static func toolResult(
      _ id: String, callID: String, output: String = "total 0", isFailure: Bool = false
    ) -> Row {
      Row(
        id: id, role: .tool,
        activity: Activity(
          kind: .toolResult, title: "Result", status: isFailure ? "failed" : "completed",
          details: [DetailSection(id: "output", title: "Output", text: output, isCode: true)],
          isFailure: isFailure),
        callId: callID, responseId: "resp-1")
    }

    static func user(_ id: String, _ text: String = "A question") -> Row {
      Row(id: id, role: .user, text: text)
    }

    /// A reply to two Codex async questions, the second unnamed, as the core shows it.
    static func questionReply(_ id: String) -> Row {
      Row(
        id: id, role: .user, text: "\u{21AA} Re: Color?\nBlue\n\nLarge",
        questionReplies: [
          QuestionReply(question: "Color?", answer: "Blue"), QuestionReply(answer: "Large"),
        ])
    }

    static func answer(_ id: String, _ text: String = "An answer", responseID: String = "resp-1")
      -> Row
    {
      Row(id: id, role: .assistant, text: text, responseId: responseID)
    }
  }
#endif
