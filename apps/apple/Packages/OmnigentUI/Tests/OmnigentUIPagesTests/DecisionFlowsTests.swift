import enum OmnigentCoreFFI.DecisionKind
import enum OmnigentCoreFFI.DecisionResponse
import enum OmnigentCoreFFI.DeliveredVerdict
import enum OmnigentCoreFFI.EditKind
import enum OmnigentCoreFFI.ElicitationValue
import enum OmnigentCoreFFI.FieldKind
import enum OmnigentCoreFFI.NativeDeliveryState
import enum OmnigentCoreFFI.PermissionMode
import enum OmnigentCoreFFI.PersistMode
import enum OmnigentCoreFFI.TextFormat
import struct OmnigentCoreFFI.EditedFile
import struct OmnigentCoreFFI.FormField
import struct OmnigentCoreFFI.FormOption
import struct OmnigentCoreFFI.NativeDelivery
import struct OmnigentCoreFFI.PermissionOptions
import struct OmnigentCoreFFI.SessionHeader
import CoreGraphics
import Foundation
import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

#if os(macOS)
  import struct OmnigentCoreFFI.AntigravityPermission
  import struct OmnigentCoreFFI.CommandApproval
  import struct OmnigentCoreFFI.PermissionSuggestion
  import AppKit
  import Observation
  import OmnigentViewTesting
  import OmnigentViewTextReading
#endif

@Suite("Decision rules: presentation, dock surface, form drafts and session mentions")
@MainActor
struct DecisionPresentationAndFormLogicTests {
  @Test("Availability, native terminal delivery, widening confirmation, and feedback routing")
  func availabilityDeliveryAndRouting() {
    let plain = DecisionAvailability(PreviewData.card("a", detail: "Delete report.md?"))
    #expect(plain.approveTitle == "Approve" && plain.canReject && !plain.canTellAgent)
    let plan = DecisionAvailability(PreviewData.planReview)
    #expect(plan.approveTitle == "Approve plan" && plan.canTellAgent)
    #expect(plan.widening.map(\.response) == [.approveAllEdits])
    let edits = DecisionAvailability(PreviewData.approval)
    #expect(edits.widening.map(\.response) == [.approveDirectories])

    func delivery(_ state: NativeDelivery.State, _ verdict: NativeDelivery.Verdict?) -> DecisionCard {
      PreviewData.card(
        "kiro", detail: "Kiro wants approval",
        permissions: PermissionOptions(
          nativeDelivery: NativeDelivery(state: state, attempt: "a1", verdict: verdict)),
        acceptsFeedback: true)
    }
    let sending = DecisionAvailability(delivery(.sending, .accept))
    #expect(sending.approveTitle == nil && !sending.canReject && !sending.canTellAgent)
    #expect(DecisionAvailability(delivery(.unconfirmed, .accept)).approveTitle == "Retry sending approval")
    #expect(DecisionAvailability(delivery(.unconfirmed, .decline)).rejectTitle == "Retry sending rejection")

    for card in PreviewData.decisions {
      for choice in PermissionChoice.choices(for: card) {
        #expect(DecisionRoute(choice.response) == .confirm(choice.response))
      }
    }
    #expect(DecisionRoute(.approve) == .send(.approve))
    #expect(
      DecisionAvailability.feedbackResponse(for: PreviewData.claudeBash, text: "  Only auth  ")
        == .declineWithFeedback(feedback: "Only auth"))
    #expect(DecisionAvailability.feedbackResponse(for: PreviewData.claudeBash, text: " \n ") == nil)
    #expect(DecisionAvailability.feedbackResponse(for: PreviewData.codexCommand, text: "No") == nil)
  }

  @Test("Dock splits inline-visible cards from docked cards and arbitrates Command-Return")
  func dockAndSurfaceArbitration() {
    var state = PreviewData.conversation
    state.decisions = PreviewData.dockDecisions
    let command = PreviewData.codexCommand.id

    let compact = DecisionDockModel(
      state: state, selectedID: nil, isExpanded: false, layoutWidth: .regular)
    #expect(compact.headline == "6 requests need you" && compact.compactCards.count == 3)
    #expect(compact.shortcutTarget == DecisionShortcutTarget(cardID: command, surface: .dock))

    let inline = InlineDecisionVisibility(onScreen: [command], approvable: [command])
    let split = DecisionDockModel(
      state: state, selectedID: nil, isExpanded: false, layoutWidth: .regular, inline: inline)
    #expect(!split.dockCards.contains { $0.id == command } && split.aboveCount == 1)
    #expect(split.shortcutTarget == DecisionShortcutTarget(cardID: command, surface: .inline))

    let plan = DecisionDockModel(
      state: state, selectedID: PreviewData.planReview.id, isExpanded: true, layoutWidth: .regular)
    #expect(plan.shortcutCardID == nil, "plan reviews never take Command-Return")

    #expect(CommandReturnOwner.resolve(canSend: true, approvableCardID: command) == .send)
    #expect(CommandReturnOwner.resolve(canSend: false, approvableCardID: command) == .approve)

    let surfaces = DecisionSurfaces()
    surfaces.report("a", isOnScreen: true, showsApprove: true)
    #expect(surfaces.visibility.onScreen.isEmpty, "deferred until layout pass ends")
    surfaces.layoutEnded()
    #expect(surfaces.visibility.onScreen == ["a"] && surfaces.visibility.approvable == ["a"])
    surfaces.report("a", isOnScreen: false, showsApprove: true)
    surfaces.layoutEnded()
    #expect(surfaces.visibility.onScreen.isEmpty)

    // Visibility hysteresis and short viewport guard.
    let viewport = CGRect(x: 0, y: 100, width: 400, height: 400)
    func placement(minY: CGFloat, height: CGFloat, vp: CGRect = viewport) -> InlineDecisionPlacement {
      InlineDecisionPlacement(card: CGRect(x: 0, y: minY, width: 400, height: height), viewport: vp)
    }
    let third = placement(minY: 400, height: 300)
    #expect(!InlineDecisionVisibility.isOnScreen(third, wasOnScreen: false))
    #expect(InlineDecisionVisibility.isOnScreen(third, wasOnScreen: true))
    #expect(!InlineDecisionVisibility.isOnScreen(placement(minY: 470, height: 300), wasOnScreen: true))
    #expect(InlineDecisionVisibility.isOnScreen(placement(minY: 280, height: 1_200), wasOnScreen: false))
    let sliver = placement(minY: 90, height: 205, vp: CGRect(x: 0, y: 100, width: 400, height: 60))
    #expect(!InlineDecisionVisibility.isOnScreen(sliver, wasOnScreen: false))
  }

  @Test("Form defaults, exact text, dates, notes, problem attribution, and session mentions")
  func formDraftAndMentions() throws {
    let fields = [
      FormField(key: "topic", title: "Topic", kind: .text, defaultValue: .text(value: "Weekly sync")),
      FormField(key: "count", title: "Guests", kind: .integer, defaultValue: .integer(value: 3)),
      FormField(key: "invite", title: "Invite", kind: .boolean, defaultValue: .bool(value: true)),
      FormField(
        key: "editor", title: "Notes", kind: .text, exactText: true,
        defaultValue: .text(value: "Fixes\n")),
    ]
    var draft = FormDraft()
    #expect(draft.localProblem(for: fields) == nil)
    #expect(draft.values(for: fields)["topic"] == .text(value: "Weekly sync"))
    draft.text["topic"] = ""
    draft.text["editor"] = ""
    #expect(draft.problem(for: fields[0]) == .missing("Enter Topic."))
    #expect(draft.problem(for: fields[3]) == nil && draft.values(for: fields)["editor"] == .text(value: ""))

    let instant = Date(timeIntervalSince1970: 1_763_400_000)
    let stamp = FormDateText.string(from: instant, format: .dateTime)
    #expect(FormDateText.date(from: stamp, format: .dateTime) == instant)

    let noteField = FormField(
      key: "layout", title: "Layout", kind: .singleChoice,
      options: [FormOption(value: "Top bar")], acceptsNotes: true)
    var noteDraft = FormDraft()
    noteDraft.selected["layout"] = ["Top bar"]
    noteDraft.notes["layout"] = "  Keep it light. "
    #expect(
      noteDraft.response(for: [noteField])
        == .formWithNotes(
          values: ["layout": .text(value: "Top bar")], notes: ["layout": "Keep it light."]))

    let overlapping = [
      FormField(key: "title", title: "Title", kind: .text),
      FormField(key: "pr", title: "PR title", kind: .text),
    ]
    #expect(DecisionFormProblem(message: "PR title is taken.", fieldKey: "title").field(in: overlapping)?.key == "title")
    #expect(DecisionFormProblem(message: "Enter PR title.").field(in: overlapping)?.key == "pr")

    let parent = AnswerSession(id: "conv_111", title: "Agent")
    let child = AnswerSession(id: "conv_222", title: "Agent", isSubagent: true)
    let first = AnswerSessionTag(session: parent, existing: [])
    let second = AnswerSessionTag(session: child, existing: [first])
    let expanded = AnswerSessionTag.expand(
      "Ask @Agent, @Agent (conv_2), and @Agentish.", tags: [first, second])
    #expect(expanded.contains("\(parent.marker), \(child.marker), and @Agentish."))
    let source = "Ask @Design re today"
    let caret = source.index(source.startIndex, offsetBy: "Ask @Design re".count)
    #expect(
      AnswerSessionField.mention(in: source, at: caret, titles: ["Design review"]).map {
        String(source[$0])
      } == "@Design re")
  }
}

#if os(macOS)
  @MainActor
  private final class DecisionTestSurface: NativeSlot {
    private let updates = NativeObservation()

    init<Input>(
      _ input: @escaping @MainActor () -> Input,
      show: @escaping @MainActor (Input, DecisionTestSurface) -> Void
    ) {
      super.init(frame: .zero)
      updates.start(input) { [weak self] input in
        if let self { show(input, self) }
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
  }

  @MainActor
  private final class DecisionResponseLog {
    var responses: [DecisionResponse] = []
    var openedURLs: [URL] = []
    var validator: (([String: ElicitationValue]) -> DecisionFormProblem?)?

    var respond: (DecisionResponse) -> Void {
      { [self] in responses.append($0) }
    }
  }

  @MainActor @Observable
  private final class DecisionCardModel {
    var phase: DecisionPhase
    var isReadOnly: Bool
    init(phase: DecisionPhase = .pending, isReadOnly: Bool = false) {
      self.phase = phase
      self.isReadOnly = isReadOnly
    }
  }

  private struct DecisionCardScreen {
    let card: DecisionCard
    let model: DecisionCardModel
    let log: DecisionResponseLog
    var style = DecisionCardStyle.full
    var context: String?
    var layoutWidth = LayoutWidth.regular
    var responds = true

    func makeView(in parent: NativeViewContext = .init()) -> NSView {
      var values = parent
      values.layoutWidth = layoutWidth
      values.openURL = { [log] url in log.openedURLs.append(url) }
      let slot = DecisionTestSurface {
        DecisionCardView(
          card: card, phase: model.phase, isReadOnly: model.isReadOnly, style: style,
          context: context, respond: responds ? log.respond : nil, validate: log.validator
        )
      } show: { input, root in
        if let content = root.content {
          input.update(content, in: values)
        } else {
          root.content = input.makeView(in: values)
        }
      }
      let stack = NativeStack(insets: .init(16), views: [slot])
      stack.appendSpace()
      return stack
    }
  }

  @MainActor @Observable
  private final class DecisionDockModelHost {
    var state: ConversationViewState
    init(_ state: ConversationViewState) { self.state = state }
  }

  @MainActor
  private final class DecisionDockLog {
    var responses: [String] = []
    var openedURLs: [URL] = []
    var actions: ConversationActions {
      ConversationActions(
        openURL: { [self] in openedURLs.append($0) },
        respond: { [self] card, response in responses.append("\(card.id):\(response.summary)") })
    }
  }

  private struct DecisionDockScreen {
    let host: DecisionDockModelHost
    let actions: ConversationActions
    var layoutWidth = LayoutWidth.regular
    var startsExpanded = false
    var surfaces: DecisionSurfaces?
    var drafts: DecisionDrafts?
    var owner: CommandReturnOwner?

    func makeView() -> NSView {
      var values = NativeViewContext()
      values.layoutWidth = layoutWidth
      values.decisionDockStartsExpanded = startsExpanded
      values.commandReturnOwner = owner
      values.decisionSurfaces = surfaces
      values.decisionDrafts = drafts
      values.conversationActions = actions
      let slot = DecisionTestSurface {
        DecisionDock(state: host.state, actions: actions)
      } show: { dock, root in
        if let content = root.content {
          dock.update(content, in: values)
        } else {
          root.content = dock.makeView(in: values)
        }
      }
      let stack = NativeStack(views: [slot])
      stack.appendSpace()
      return stack
    }
  }

  private extension DecisionCard {
    static func sample(
      id: String = "card", title: String = "Approval requested", detail: String = "",
      kind: DecisionKind = .approval, permissions: PermissionOptions = PermissionOptions(),
      policyName: String? = nil, acceptsFeedback: Bool = false, answered: Bool = false,
      message: String? = nil, toolInput: String? = nil, targetSessionId: String? = nil
    ) -> DecisionCard {
      DecisionCard(
        id: id, carryingSessionId: "session", targetSessionId: targetSessionId, title: title,
        detail: detail, kind: kind, permissions: permissions, policyName: policyName,
        acceptsFeedback: acceptsFeedback, answered: answered, message: message,
        toolInput: toolInput)
    }

    static func command(
      _ line: String = "cargo test", id: String = "card", permissions: PermissionOptions? = nil,
      acceptsFeedback: Bool = false
    ) -> DecisionCard {
      var options = permissions ?? PermissionOptions()
      options.command = options.command ?? CommandApproval(command: line)
      return sample(id: id, detail: line, permissions: options, acceptsFeedback: acceptsFeedback)
    }
  }

  private extension ConversationViewState {
    static func requests(
      _ cards: [DecisionCard], phases: [String: DecisionPhase] = [:], readOnly: Bool = false
    ) -> ConversationViewState {
      ConversationViewState(
        header: SessionHeader(id: "session", title: "Session", readOnly: readOnly),
        decisions: cards, decisionPhases: phases)
    }
  }

  @Suite("Decision cards: approvals, choices, plans, payloads and review", .serialized)
  @MainActor
  struct DecisionCardFlowsTests {
    private let log = DecisionResponseLog()

    private func open(
      _ card: DecisionCard, model: DecisionCardModel = DecisionCardModel(),
      style: DecisionCardStyle = .full, layoutWidth: LayoutWidth = .regular,
      context: NativeViewContext = .init()
    ) -> OffscreenWindow<NSView> {
      let screen = OffscreenWindow(
        DecisionCardScreen(
          card: card, model: model, log: log, style: style, layoutWidth: layoutWidth
        ).makeView(in: context))
      screen.settle()
      return screen
    }

    @Test("Approval card sends approve/reject, trimmed feedback, confirmed widening, and honors phases/read-only")
    func approvalCardFlows() throws {
      let card = DecisionCard.sample(detail: "Do the thing", acceptsFeedback: true)
      let screen = open(card)
      defer { screen.close() }
      try screen.tapButton(0)
      try screen.tapButton(1)
      #expect(log.responses == [.approve, .decline])

      try screen.tapButton(2)  // Tell the agent
      let disabledCount = screen.buttons.count
      try screen.type("  use rg  ", intoField: 0)
      screen.settle(0.05)
      #expect(screen.buttons.count == disabledCount + 1)
      try screen.tapButton(fromEnd: 0)  // Cancel preserves draft
      try screen.tapButton(2)
      #expect(screen.fields.first?.stringValue == "  use rg  ")
      try screen.tapButton(fromEnd: 1)  // Reject and send
      #expect(log.responses.last == .declineWithFeedback(feedback: "use rg"))

      SystemSideEffects.reset()
      SystemSideEffects.answer(alert: .alertSecondButtonReturn)  // Cancel confirmation
      let wideCard = DecisionCard.sample(
        detail: "Do the thing",
        permissions: PermissionOptions(
          allowAllEdits: true, allowAutoMode: true,
          execPolicyAmendment: ["git", "log"],
          suggestions: [PermissionSuggestion(label: "Allow Read", persists: true)]))
      let canceled = open(wideCard)
      defer { canceled.close() }
      let countBefore = log.responses.count
      try canceled.choose("Approve and use auto mode for this session", in: try canceled.menu(at: 0))
      canceled.settle(0.2)
      #expect(log.responses.count == countBefore)

      SystemSideEffects.reset()
      try canceled.choose(
        "Approve and don\u{2019}t ask again for commands starting with git log",
        in: try canceled.menu(at: 0))
      #expect(
        MainLoop.settle(until: {
          log.responses.last == .approveCommandPolicy(policy: ["git", "log"])
        }))

      let model = DecisionCardModel(phase: .resolving)
      let phased = open(card, model: model)
      defer { phased.close() }
      #expect(try phased.buttons.isEmpty && phased.shows("Sending your response"))
      model.phase = .failed(message: "No network")
      phased.settle()
      #expect(try phased.shows("No network"))
      try phased.tapButton(0)
      #expect(log.responses.last == .approve)

      let readOnly = open(card, model: DecisionCardModel(isReadOnly: true))
      defer { readOnly.close() }
      let prior = log.responses.count
      try readOnly.clickEveryButton()
      #expect(log.responses.count == prior)
    }

    @Test("Choice, plan, unsupported cards, and Command-Return ownership")
    func choicePlanUnsupportedAndShortcut() throws {
      let question = DecisionCard.sample(
        title: "Response requested", detail: "Which focus?",
        kind: .choice(answerKey: "focus", options: ["Speed", "Memory"]))
      let qScreen = open(question)
      defer { qScreen.close() }
      try qScreen.tapButton(1)
      try qScreen.tapButton(fromEnd: 0)  // Cancel declines
      #expect(log.responses == [.answer(value: "Memory"), .decline])

      var planCard = DecisionCard.sample(
        title: "Review the plan",
        permissions: PermissionOptions(allowAutoMode: true, plan: "# Steps\n\nFirst do this."),
        acceptsFeedback: true)
      let planScreen = open(planCard)
      defer { planScreen.close() }
      try planScreen.tapButton(0)
      #expect(log.responses.last == .approve)
      try planScreen.tapButton(2)
      try planScreen.type("Fewer steps", intoField: 0)
      planScreen.settle(0.05)
      try planScreen.tapButton(fromEnd: 1)
      #expect(log.responses.last == .declineWithFeedback(feedback: "Fewer steps"))

      planCard = DecisionCard.sample(
        title: "Sign in",
        kind: .unsupported(reason: "Finish in browser", externalUrl: "https://a.test/ok"))
      let unsup = open(planCard)
      defer { unsup.close() }
      #expect(log.openedURLs.isEmpty)
      try unsup.tapButton(0)
      #expect(log.openedURLs == [URL(string: "https://a.test/ok")])

      let unsafeCard = DecisionCard.sample(
        title: "Sign in",
        kind: .unsupported(reason: "Blocked", externalUrl: "javascript:alert(1)"))
      let unsafeScreen = open(unsafeCard)
      defer { unsafeScreen.close() }
      #expect(unsafeScreen.buttons.isEmpty)

      let shortcutCard = DecisionCard.sample(detail: "Do it", acceptsFeedback: true)
      let ownerScreen = open(
        shortcutCard, context: NativeViewContext().decisionApproveShortcut("card", isLive: true))
      defer { ownerScreen.close() }
      let countBefore = log.responses.count
      _ = try ownerScreen.pressShortcut(keyCode: ComposerKey.returnKey, characters: "\r", modifiers: [])
      #expect(log.responses.count == countBefore, "plain Return does not approve")
      #expect(
        try ownerScreen.pressShortcut(
          keyCode: ComposerKey.returnKey, characters: "\r", modifiers: .command))
      #expect(log.responses.last == .approve)
      try ownerScreen.tapButton(2)  // Opening reply yields Command-Return
      _ = try ownerScreen.pressShortcut(
        keyCode: ComposerKey.returnKey, characters: "\r", modifiers: .command)
      #expect(log.responses.count == countBefore + 1)
    }

    @Test("Compact rows, full-screen review sheet, payloads, diff folding, and requester links")
    func compactReviewAndPayloads() throws {
      SystemSideEffects.reset()
      let compactCmd = open(.command(), style: .compact)
      defer { compactCmd.close() }
      try compactCmd.tapButton(1)
      try compactCmd.tapButton(2)
      #expect(log.responses == [.decline, .approve])

      let longInput = (1...14).map { "line \($0)" }.joined(separator: "\n")
      let largeCard = DecisionCard.sample(detail: "Do it", message: "Do it", toolInput: longInput)
      let phoneCard = open(largeCard, layoutWidth: .compact)
      defer { phoneCard.close() }
      #expect(try phoneCard.shows("Show all \u{00B7} 8 more lines") && !phoneCard.shows("line 14"))
      try phoneCard.tapButton(0)  // Opens review sheet
      #expect(
        try MainLoop.settle(until: {
          try phoneCard.window.attachedSheet != nil && phoneCard.shows("line 14")
        }))
      let approve = try #require(phoneCard.buttons.first { $0.minY > 60 })
      try phoneCard.click(phoneCard.clickPoint(approve))
      #expect(MainLoop.settle(until: { phoneCard.window.attachedSheet == nil }))
      #expect(log.responses.last == .approve)

      let cmdCard = DecisionCard.sample(
        detail: "cargo test",
        permissions: PermissionOptions(
          command: CommandApproval(command: "cargo test", cwd: "/src", reason: "Check")))
      let cmdScreen = open(cmdCard)
      defer { cmdScreen.close() }
      try cmdScreen.tapButton(0)  // Copy command
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == "cargo test")

      let added = (1...20).map { "added \($0)" }.joined(separator: "\\n")
      let diffInput =
        #"Edit({"file_path": "/a.swift", "old_string": "one", "new_string": ""# + added + #""})"#
      let diffScreen = open(.sample(message: "Edit", toolInput: diffInput))
      defer { diffScreen.close() }
      #expect(try diffScreen.shows("added 1") && !diffScreen.shows("added 20"))
      let showAll = try diffScreen.withAccessibilityTree {
        try diffScreen.accessibilityFrame("preview-show-all")
      }
      try diffScreen.click(showAll.center)
      #expect(try diffScreen.shows("added 20"))

      let openedChildren = EditedValue([String]())
      var actions = ConversationActions()
      actions.openChild = { openedChildren.value.append($0) }
      var childCard = DecisionCard.sample(targetSessionId: "grandchild")
      childCard.requesterName = "Review changes"
      let receipt = OffscreenWindow(
        DecisionCardView(card: childCard, phase: .answered(summary: "Approved"), respond: nil)
          .makeView(in: NativeViewContext().setting(\.conversationActions, actions)))
      defer { receipt.close() }
      receipt.settle()
      try receipt.tapButton(0)
      #expect(openedChildren.value == ["grandchild"])
    }
  }

  @Suite("Decision forms, validators, dock and phone sheet", .serialized)
  @MainActor
  struct DecisionFormAndDockFlowsTests {
    private let log = DecisionResponseLog()

    private func openForm(_ fields: [FormField]) -> OffscreenWindow<NSView> {
      let card = DecisionCard.sample(title: "Response requested", kind: .form(fields: fields))
      let screen = OffscreenWindow(
        DecisionCardScreen(card: card, model: DecisionCardModel(), log: log).makeView())
      screen.settle()
      return screen
    }

    @Test("Form card validates and submits text, secret, numbers, booleans, choices, custom other, date, and external page")
    func formFieldsAndMCPShapes() async throws {
      let textScreen = openForm([
        FormField(key: "name", title: "Name", kind: .text),
        FormField(key: "token", title: "Token", kind: .text, isSecret: true),
        FormField(key: "count", title: "Count", kind: .integer),
        FormField(key: "opt", title: "Optional", kind: .text, required: false),
      ])
      defer { textScreen.close() }
      try textScreen.type("Ada", intoField: 0)
      try textScreen.type("hunter2", intoField: 1)
      try textScreen.type("1.5", intoField: 2)
      textScreen.settle(0.05)
      #expect(try textScreen.shows("Count must be a whole number."))
      #expect(try !textScreen.shows("hunter2"))
      textScreen.fields[2].stringValue = ""
      textScreen.fields[2].currentEditor()?.string = ""
      try textScreen.type("42", intoField: 2)
      textScreen.settle(0.05)
      try textScreen.tapButton(fromEnd: 1)
      #expect(
        log.responses.last == .form(values: [
          "name": .text(value: "Ada"), "token": .text(value: "hunter2"),
          "count": .integer(value: 42),
        ]))

      let boolScreen = openForm([FormField(key: "ok", title: "Proceed", kind: .boolean)])
      defer { boolScreen.close() }
      let segments = try #require(
        boolScreen.allViews.lazy.compactMap { $0 as? NSSegmentedControl }.first)
      let segFrame = segments.convert(segments.bounds, to: boolScreen.activeWindow.contentView)
      try boolScreen.click(CGPoint(x: segFrame.minX + segFrame.width * 0.25, y: segFrame.midY))
      try boolScreen.tapButton(fromEnd: 1)
      #expect(log.responses.last == .form(values: ["ok": .bool(value: true)]))

      let opts = [FormOption(value: "s", label: "Speed"), FormOption(value: "m")]
      let multiScreen = openForm([
        FormField(key: "pick", title: "Pick", kind: .multipleChoice, options: opts, allowsCustom: true)
      ])
      defer { multiScreen.close() }
      try multiScreen.tapButton(0)
      let otherInput = try #require(
        multiScreen.allViews.first {
          $0.accessibilityIdentifier() == "request-field-other-card-pick-input"
        })
      try multiScreen.click(otherInput)
      try multiScreen.type("Mine")
      await multiScreen.settleTasks()
      try multiScreen.tapButton(fromEnd: 1)
      #expect(log.responses.last == .form(values: ["pick": .textList(values: ["s", "Mine"])]))

      let dateScreen = openForm([FormField(key: "day", title: "Day", kind: .text, format: .date)])
      defer { dateScreen.close() }
      try dateScreen.tapButton(1)  // Today
      dateScreen.settle(0.05)
      let today = FormDateText.string(from: Date(), format: .date)
      try dateScreen.tapButton(fromEnd: 1)
      #expect(log.responses.last == .form(values: ["day": .text(value: today)]))

      let extCard = DecisionCard.sample(
        title: "Action required", kind: .externalPage(url: "https://a.test/pay"))
      let extScreen = OffscreenWindow(
        DecisionCardScreen(card: extCard, model: DecisionCardModel(), log: log).makeView())
      defer { extScreen.close() }
      extScreen.settle()
      try extScreen.tapButton(0)
      try extScreen.tapButton(1)
      #expect(log.openedURLs.last == URL(string: "https://a.test/pay"))
      #expect(log.responses.last == .approve)

      // Secret custom choice masks text while sending its value.
      let secretScreen = openForm([
        FormField(
          key: "token", title: "Token", kind: .singleChoice,
          options: [FormOption(value: "Use saved")], allowsCustom: true, isSecret: true)
      ])
      defer { secretScreen.close() }
      #expect(secretScreen.allViews.contains { $0 is NSSecureTextField })
      try secretScreen.tapButton(1)
      try secretScreen.type("hunter2")
      await secretScreen.settleTasks()
      #expect(try !secretScreen.shows("hunter2"))
      try secretScreen.tapButton(fromEnd: 1)
      #expect(log.responses.last == .form(values: ["token": .text(value: "hunter2")]))

      // Single-choice option preview updates live and submits notes alongside selection.
      let qKey = "Which layout?"
      let noteScreen = openForm([
        FormField(
          key: qKey, title: qKey, detail: "Layout", kind: .singleChoice,
          options: [
            FormOption(value: "Sidebar", detail: "Left rail.", preview: "[nav] | [body]"),
            FormOption(value: "Top bar", detail: "Tabs.", preview: "[nav] / [body]"),
          ], allowsCustom: true, acceptsNotes: true)
      ])
      defer { noteScreen.close() }
      #expect(try noteScreen.shows("Preview: Sidebar") && noteScreen.shows("[nav] | [body]"))
      try noteScreen.tapButton(1)
      await noteScreen.settleTasks()
      #expect(try noteScreen.shows("Preview: Top bar") && noteScreen.shows("[nav] / [body]"))
      let notes = try #require(
        noteScreen.allViews.first { $0.accessibilityIdentifier() == "request-field-notes-card-\(qKey)" })
      try noteScreen.click(notes)
      try noteScreen.type("Keep tabs short.")
      await noteScreen.settleTasks()
      try noteScreen.tapButton(fromEnd: 1)
      #expect(
        log.responses.last == .formWithNotes(
          values: [qKey: .text(value: "Top bar")], notes: [qKey: "Keep tabs short."]))

      // Harness- and workflow-scoped question titles.
      let claudeQ = DecisionCard(
        id: "q", carryingSessionId: "s", title: "Response requested", detail: "Which?",
        kind: .form(fields: [FormField(key: "x", title: "Which?", kind: .text)]),
        phase: "pre_tool_use", policyName: "claude_native_permission")
      #expect(DecisionQuestionTitle.title(for: claudeQ) == "Claude has questions")
      let mcpQ = DecisionCard(
        id: "m", carryingSessionId: "s", title: "Response requested", detail: "Which?",
        kind: .form(fields: [FormField(key: "x", title: "Which?", kind: .text)]),
        phase: "claude_mcp_elicitation", policyName: "claude_native_mcp_elicitation")
      #expect(DecisionQuestionTitle.title(for: mcpQ) == "Questions")
      let wfQ = DecisionCard(
        id: "w", carryingSessionId: "s", title: "Response requested",
        detail: "Waiting for you on Pick cache",
        kind: .form(fields: [FormField(key: "x", title: "Which?", kind: .text)]),
        phase: "workflow_request_input", message: "Waiting for you on Pick cache")
      #expect(DecisionQuestionTitle.title(for: wfQ) == "Waiting for you on Pick cache")
    }

    @Test("Host form validator blocks Submit on both inline and dock forms until answers pass")
    func formValidatorsInlineAndDock() throws {
      let card = DecisionCard.sample(
        id: "form",
        kind: .form(fields: [FormField(key: "name", title: "Name", kind: .text, required: false)]))
      let responses = EditedValue([DecisionResponse]())
      var actions = ConversationActions()
      actions.respond = { _, response in responses.value.append(response) }
      actions.validateForm = { _, values in
        values["name"] == .text(value: "Ada")
          ? nil : DecisionFormProblem(message: "Must be Ada", fieldKey: "name")
      }

      for isDock in [false, true] {
        responses.value = []
        let screen: OffscreenWindow<NSView>
        if isDock {
          screen = OffscreenWindow(
            DecisionDockScreen(
              host: DecisionDockModelHost(.requests([card])), actions: actions, startsExpanded: true
            ).makeView())
        } else {
          screen = OffscreenWindow(
            NativeScrollPane(
              content: InlineDecisions(state: .requests([card]), actions: actions).makeView(
                in: .init())), width: 800, height: 600)
        }
        defer { screen.close() }
        screen.settle()
        #expect(try screen.shows("Must be Ada"))
        let blockedCount = screen.buttons.count
        try screen.type("Ada", intoField: 0)
        screen.settle(0.05)
        #expect(screen.buttons.count == blockedCount + 1)
        try screen.tapButton(fromEnd: 1)
        #expect(responses.value == [.form(values: ["name": .text(value: "Ada")])])
      }
    }

    @Test("Dock handles multiple requests, Show all selection, drafts, inline handoff, Command-Return, and phone sheet")
    func dockAndPhoneSheetFlows() async throws {
      let dockLog = DecisionDockLog()
      func req(_ id: String, answered: Bool = false) -> DecisionCard {
        .sample(id: id, detail: "Do \(id)", acceptsFeedback: true, answered: answered)
      }

      let drafts = DecisionDrafts()
      var kept = FormDraft()
      kept.feedback = "kept"
      drafts.drafts = ["one": kept, "two": kept]
      let host = DecisionDockModelHost(.requests([req("one"), req("two")]))
      let screen = OffscreenWindow(
        DecisionDockScreen(host: host, actions: dockLog.actions, drafts: drafts).makeView())
      defer { screen.close() }
      screen.settle()
      #expect(try screen.shows("2 requests need you"))
      try screen.tapButton(0)  // Show all
      #expect(try screen.shows("Collapse"))
      try screen.tapButton(2)  // Select second request
      try screen.tapButton(3)  // Approve selected
      #expect(dockLog.responses == ["two:Approved"])

      host.state = .requests([req("one")])
      screen.settle()
      #expect(drafts.drafts == ["one": kept], "removed request drops its draft")

      // Inline card scrolled into view hands off to transcript and leaves summary in dock.
      let surfaces = DecisionSurfaces()
      let inlineState = ConversationViewState.requests([req("one")])
      var values = NativeViewContext()
      values.conversationActions = dockLog.actions
      values.decisionSurfaces = surfaces
      let footer = TranscriptTableFooterView(footer: TranscriptTableFooter(decisions: inlineState))
      let root = NativeStack()
      root.append(NativeScrollPane(content: footer.makeView(in: values)), share: 1)
      root.append(DecisionDock(state: inlineState, actions: dockLog.actions).makeView(in: values))
      let inlineScreen = OffscreenWindow(root)
      defer { inlineScreen.close() }
      await inlineScreen.settleTasks()
      #expect(surfaces.visibility.onScreen == ["one"])
      #expect(try inlineScreen.shows("Answer it above"))

      // Command-Return approves docked row unless send owns it.
      let sendOwned = OffscreenWindow(
        DecisionDockScreen(
          host: DecisionDockModelHost(.requests([req("one")])), actions: dockLog.actions,
          owner: .send
        ).makeView())
      defer { sendOwned.close() }
      sendOwned.settle()
      let countBefore = dockLog.responses.count
      _ = try sendOwned.pressShortcut(
        keyCode: ComposerKey.returnKey, characters: "\r", modifiers: .command)
      #expect(dockLog.responses.count == countBefore)

      // Compact phone dock opens list sheet and auto-closes when all requests are answered.
      let phoneHost = DecisionDockModelHost(.requests([req("one"), req("two")]))
      let phone = OffscreenWindow(
        DecisionDockScreen(host: phoneHost, actions: dockLog.actions, layoutWidth: .compact)
          .makeView())
      defer { phone.close() }
      phone.settle()
      #expect(try phone.shows("Do one") && !phone.shows("Do two"))
      try phone.tapButton(0)
      #expect(try MainLoop.settle(until: { try phone.shows("Do two") }))
      phoneHost.state = .requests([req("one", answered: true), req("two", answered: true)])
      await phone.settleTasks()
      #expect(MainLoop.settle(until: { phone.window.attachedSheet == nil }))
    }
  }
#endif
