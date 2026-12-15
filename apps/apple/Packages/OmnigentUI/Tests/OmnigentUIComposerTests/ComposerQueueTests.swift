import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  @testable import OmnigentUITestSupport

  /// The queue over the composer. Each row's buttons, left to right: Edit, Send now or Retry,
  /// Remove, while a message can take them.
  @Suite("Composer: queue", .serialized)
  @MainActor
  struct ComposerQueueTests {
    private let log = ComposerActionLog()
    private static let two = [
      QueuedMessage(id: "one", text: "first"), QueuedMessage(id: "two", text: "second"),
    ]

    private func open(
      _ queue: [QueuedMessage], running: Bool = true, canSteer: Bool = true
    ) -> OffscreenWindow<NSView> {
      let state = ComposerViewState(isRunning: running, queue: queue, canSteer: canSteer)
      return openComposer(ComposerScreenModel(state: state), log.actions)
    }

    @Test(
      "Admitted messages show their native state and advance at split widths",
      arguments: [143, 220, 520, 900])
    func nativeQueueStatus(width: Int) throws {
      var state = ComposerViewState()
      state.activePrompt = "original request"
      state.harnessQueueScope = "all"
      state.harnessQueue = [
        .init(
          id: "one", text: "Check the failing tests before updating the release notes.",
          action: "receipt"),
        .init(id: "two", text: "last request", action: nil),
      ]
      var invoked: [String] = []
      var actions = ComposerExtraActions()
      actions.startHarnessQueue = { invoked.append($0) }
      let screen = OffscreenWindow(
        HarnessInputStatus(state: state, actions: actions).makeView(in: .init()),
        width: CGFloat(width), height: 230)
      defer { screen.close() }
      let nativeRows = screen.allViews.compactMap { $0 as? HarnessInputRowView }
      #expect(nativeRows.map(\.title.stringValue) == ["Active", "Queued", "Queued"])
      #expect(nativeRows.filter { !$0.button.isHidden }.map(\.button.title) == ["Submit all now"])
      try screen.withAccessibilityTree {
        let button = try screen.accessibilityFrame("harness-queue-start")
        let preview = try screen.accessibilityFrame("harness-queue-prompt-one")
        #expect(button.minX >= 0 && button.maxX <= CGFloat(width))
        if width >= 520 {
          #expect(abs(button.midY - preview.midY) <= 4)
          #expect(button.minX >= preview.maxX)
        } else {
          #expect(preview.width >= CGFloat(width - 45))
          #expect(preview.height > button.height)
        }
      }
      try screen.clickElement("harness-queue-start")
      #expect(invoked == ["receipt"])
    }

    @Test("Send now and Remove act on their own row")
    func rowButtons() throws {
      let screen = open(Self.two)
      defer { screen.close() }
      #expect(try screen.shows("2 messages"))
      try screen.tapButton(4)
      try screen.tapButton(5)
      try screen.tapButton(1)
      #expect(log.events == ["sendNow:two", "remove:two", "sendNow:one"])
    }

    @Test(
      "Failed browser design requests stay readable in split chats", arguments: [220, 320, 520])
    func splitDesignRequest(width: Int) throws {
      let row = DesignRequestRow(
        id: UUID(), tool: .annotate, label: "Annotate the heading on the checkout page",
        state: .failed("The request could not be sent. Try again.", canRetry: true))
      var retried: UUID?
      var removed: UUID?
      let screen = OffscreenWindow(
        DesignRequestStrip(
          rows: [row], actions: .init(retry: { retried = $0 }, remove: { removed = $0 })
        ).makeView(in: .init()),
        width: CGFloat(width), height: 300)
      defer { screen.close() }
      try screen.withAccessibilityTree {
        let text = try screen.accessibilityFrame("design-request-label-\(row.id.uuidString)")
        #expect(text.width >= 120)
        for name in ["design-request-retry", "design-request-remove"] {
          let button = try screen.accessibilityFrame(name)
          #expect(button.width > 0 && button.minX >= -1 && button.maxX <= CGFloat(width + 1))
        }
      }
      try screen.clickElement("design-request-retry")
      try screen.clickElement("design-request-remove")
      #expect(retried == row.id && removed == row.id)
    }

    @Test(
      "A failed queued message keeps its text and actions usable in a split",
      arguments: [220, 320, 520])
    func splitQueue(width: Int) throws {
      let message = QueuedMessage(
        id: "bad", text: "Check the release notes before sending the update.",
        state: .failed(message: "Host unavailable"))
      let screen = OffscreenWindow(
        QueueStrip(queue: [message], isRunning: true, canSteer: true, actions: log.actions.extras)
          .makeView(in: .init()),
        width: CGFloat(width), height: 320)
      defer { screen.close() }
      try screen.withAccessibilityTree {
        let text = try screen.accessibilityFrame("queued-text-bad")
        #expect(text.width >= 120)
        for name in ["edit", "send-now", "remove"] {
          let frame = try screen.accessibilityFrame("queued-\(name)-bad")
          #expect(frame.minX >= -1 && frame.maxX <= CGFloat(width + 1))
        }
      }
      try screen.clickElement("queued-send-now-bad")
      #expect(log.events == ["sendNow:bad"])
    }

    @Test("one message is counted in the singular")
    func oneMessage() throws {
      let screen = open([QueuedMessage(id: "one", text: "first")])
      defer { screen.close() }
      #expect(try screen.shows("1 message"))
    }

    @Test("a failed message offers Retry; one waiting for its host offers no send")
    func retryAndWaiting() throws {
      let screen = open([
        QueuedMessage(id: "bad", text: "b", state: .failed(message: "Offline")),
        QueuedMessage(id: "wait", text: "w", state: .waitingForHost),
      ])
      defer { screen.close() }
      #expect(try screen.shows("Retry"))
      #expect(try screen.shows("Send failed"))
      #expect(try screen.shows("Waiting for host"))
      #expect(try !screen.shows("Send now"))
      try screen.tapButton(1)
      #expect(log.events == ["sendNow:bad"])
    }

    @Test("a message being sent offers nothing and can't be reordered")
    func sending() throws {
      let screen = open([QueuedMessage(id: "going", text: "g", state: .sending)])
      defer { screen.close() }
      #expect(try screen.shows("Sending"))
      // Exact, as the editor's hidden Expand Editor shortcut contains "Edit".
      #expect(try !screen.shownText().contains("Edit"))
      #expect(try !screen.shownText().contains("Remove"))
    }

    @Test("a turn that can't take input keeps Send now back; idle offers it")
    func sendNowDependsOnSteering() throws {
      let blocked = open(Self.two, canSteer: false)
      defer { blocked.close() }
      #expect(try blocked.shows("Remove"))
      #expect(try !blocked.shows("Send now"))
      let idle = open(Self.two, running: false, canSteer: false)
      defer { idle.close() }
      #expect(try idle.shows("Send now"))
    }

    @Test("Edit opens the text in place, and Save stores what was typed, trimmed")
    func editAndSave() throws {
      let screen = open([QueuedMessage(id: "one", text: "first")])
      defer { screen.close() }
      try screen.clickElement("queued-edit-one")
      try screen.type("  more ", intoField: 0)
      try screen.clickElement("queued-edit-save-one")
      #expect(log.events.count == 1)
      #expect(log.events.first?.hasPrefix("edit:one:") == true)
      #expect(log.events.first?.hasSuffix(" ") == false)
      #expect(try screen.shows("Edit"), "back to the row")
    }

    @Test("Return in the field saves; Esc and Cancel drop the edit, not the draft below")
    func editKeys() throws {
      let queue = [QueuedMessage(id: "one", text: "first")]
      let saved = open(queue)
      defer { saved.close() }
      try saved.tapButton(0)
      try saved.pressReturn()
      #expect(log.events == ["edit:one:first"])

      log.events = []
      var state = ComposerViewState()
      state.queue = queue
      let model = ComposerScreenModel(draft: "draft", state: state)
      let screen = openComposer(model, log.actions)
      defer { screen.close() }
      try screen.tapButton(0)
      try screen.pressEscape()
      #expect(log.events.isEmpty)
      #expect(try screen.shows("Remove"), "back to the row")
      try screen.tapButton(0)
      try screen.tapButton(0)
      #expect(log.events.isEmpty)
      #expect(model.draft == "draft")
    }

    @Test("emptied text can't be saved unless files or paths are the message")
    func blankSave() throws {
      let blank = open([QueuedMessage(id: "one", text: "")])
      defer { blank.close() }
      try blank.tapButton(0)
      try blank.pressReturn()
      #expect(log.events.isEmpty)

      let files = open([
        QueuedMessage(
          id: "two", text: "",
          files: [
            QueuedMessage.File(name: "a.png", isImage: true), QueuedMessage.File(name: "b.txt"),
          ], mentions: ["src/", "main.swift"])
      ])
      defer { files.close() }
      #expect(try files.shows("a.png"))
      #expect(try files.shows("+1"))
      #expect(try files.shows("main.swift"))
      try files.tapButton(0)
      try files.pressReturn()
      #expect(log.events == ["edit:two:"])
    }

    @Test("the context menu repeats the actions and moves within the order")
    func contextMenu() throws {
      let screen = open(Self.two)
      defer { screen.close() }
      let frames = screen.buttons
      let first = try #require(try screen.contextMenu(at: center(frames[0])))
      let titles = menuTitles(first)
      #expect(titles.contains("Move Up"))
      #expect(titles.contains("Move Down"))
      #expect(first.items.first { $0.title == "Move Up" }?.isEnabled == false)
      try screen.choose("Move Down", in: first)
      let second = try #require(try screen.contextMenu(at: center(frames[3])))
      #expect(second.items.first { $0.title == "Move Down" }?.isEnabled == false)
      try screen.choose("Move Up", in: second)
      #expect(log.events == ["move:[0]:2", "move:[1]:0"])
    }

    @Test("without a host's move action or a second message there's no moving")
    func noMove() throws {
      var actions = log.actions
      actions.extras.moveQueued = nil
      let state = ComposerViewState(queue: Self.two)
      let screen = openComposer(ComposerScreenModel(state: state), actions)
      defer { screen.close() }
      let menu = try #require(try screen.contextMenu(at: center(screen.buttons[0])))
      #expect(!menuTitles(menu).contains("Move Up"))
      #expect(menuTitles(menu).contains("Remove"))
    }

    private func center(_ frame: CGRect) -> CGPoint { CGPoint(x: frame.midX, y: frame.midY) }
  }
#else
  import UIKit
#endif

@Suite("Harness input status")
@MainActor
struct HarnessInputStatusTests {
  @Test("Receipt order, membership, promotion scope and editing gates")
  func nativeReceiptActions() {
    var state = ComposerViewState()
    state.activePrompt = ""
    let first = HarnessQueuedPrompt(id: "first", text: "One", action: "advance")
    let second = HarnessQueuedPrompt(id: "second", text: "Two", action: nil, isQueued: false)
    state.harnessQueue = [first, second]
    state.harnessQueueScope = "first"
    func rows(_ hasStart: Bool = true) -> HarnessInputRows {
      HarnessInputRows(state, hasStart: hasStart)
    }
    #expect(rows().active?.status == .active)
    #expect(rows().queue.map(\.id) == ["first", "second"])
    #expect(
      rows().row(for: first).promotion
        == .init(token: "advance", startsAll: false, interrupts: true, enabled: true))
    #expect(rows().row(for: second).status == .submitted)
    #expect(rows().row(for: second).promotion == nil)
    state.harnessQueueScope = "all"
    #expect(rows().row(for: first).promotion?.startsAll == true)
    state.harnessQueue = [first]
    #expect(rows().row(for: first).promotion?.startsAll == false)
    state.startingHarnessQueue = true
    #expect(rows().row(for: first).promotion?.enabled == false)
    state.startingHarnessQueue = false
    state.availability = .unavailable(reason: "Reconnecting")
    #expect(rows().row(for: first).promotion?.enabled == false)
    #expect(rows(false).row(for: first).promotion == nil)
    state.isReadOnly = true
    #expect(rows().row(for: first).promotion == nil)
    state.harnessQueue.append(contentsOf: [
      second, .init(id: "third", text: "Three", action: nil),
    ])
    #expect(!rows().scrollsQueue)
    state.harnessQueue.append(.init(id: "fourth", text: "Four", action: nil))
    #expect(rows().scrollsQueue)
  }

  @Test("The action fits split widths and mirrors with the prompt")
  func receiptRowGeometry() {
    func layout(_ width: CGFloat, rtl: Bool = false) -> HarnessInputLayout {
      HarnessInputLayout(
        width: width, symbolSize: 12, titleSize: CGSize(width: 40, height: 15), previewHeight: 30,
        buttonSize: CGSize(width: 70, height: 18), rtl: rtl)
    }
    let narrow = layout(110)
    #expect(narrow.button.minY >= narrow.title.maxY)
    #expect(narrow.preview.minY > narrow.button.maxY)
    #expect(narrow.preview.width == 110)
    let med = layout(160)
    #expect(med.button.minX > med.title.maxX)
    #expect(med.preview.minY > med.button.maxY)
    let wide = layout(480)
    let mirrored = layout(480, rtl: true)
    #expect(wide.button.minX > wide.preview.maxX)
    #expect(wide.preview.midY == wide.button.midY)
    #expect(mirrored.button.minX == 0)
    #expect(mirrored.preview.minX == 480 - wide.preview.maxX)
  }

  @Test("A retained native button uses the latest callback and receipt")
  func reusedReceiptAction() {
    var state = ComposerViewState()
    let first = HarnessQueuedPrompt(id: "first", text: "One", action: "advance")
    state.harnessQueue = [first]
    let content = HarnessInputQueueContent()
    let native = HarnessInputRowView(frame: .zero)
    let style = HarnessInputStyle(NativeViewContext())
    var calls: [String] = []
    func press() {
      #if os(macOS)
        native.button.performClick(nil)
      #else
        native.button.sendActions(for: .primaryActionTriggered)
      #endif
    }
    func update(_ handler: @escaping @MainActor (String) -> Void) -> CollectionDifference<String>? {
      content.update(HarnessInputRows(state, hasStart: true), style: style, start: handler)
    }
    #expect(update { _ in calls.append("previous") } != nil)
    content.configure(native, at: 0)
    state.activePrompt = "Another running prompt"
    #expect(update { calls.append($0) } == nil)
    #expect(!content.heightsChanged)
    press()
    #expect(calls == ["advance"])
    state.harnessQueue = [.init(id: "first", text: "Edited", action: "new-token")]
    #expect(update { calls.append($0) }?.isEmpty == true)
    #expect(content.heightsChanged)
    content.configure(native, at: 0)
    press()
    #expect(calls.last == "new-token")
    #if os(macOS)
      #expect(native.preview.stringValue == "Edited")
    #else
      #expect(native.preview.text == "Edited")
    #endif
    state.startingHarnessQueue = true
    #expect(update { calls.append($0) }?.isEmpty == true)
    #expect(!content.heightsChanged)
    content.configure(native, at: 0)
    press()
    #expect(calls == ["advance", "new-token"])
  }
  @Test("The overflow table mounts, appends and removes receipts in order")
  func receiptOverflowUpdates() {
    let view = HarnessInputQueueView(frame: CGRect(x: 0, y: 0, width: 240, height: 100))
    let style = HarnessInputStyle(NativeViewContext())
    var state = ComposerViewState()
    state.harnessQueue = (0..<4).map {
      .init(id: String($0), text: "Message " + String($0), action: nil)
    }
    func updateCount() -> Int {
      view.apply(HarnessInputRows(state, hasStart: false), style: style, start: nil)
      #if os(macOS)
        return view.table.numberOfRows
      #else
        return view.numberOfRows(inSection: 0)
      #endif
    }
    #expect(updateCount() == 4)
    state.harnessQueue.append(.init(id: "new", text: "Next message", action: nil))
    #expect(updateCount() == 5)
    state.harnessQueue.removeFirst()
    #expect(updateCount() == 4)
  }
}
