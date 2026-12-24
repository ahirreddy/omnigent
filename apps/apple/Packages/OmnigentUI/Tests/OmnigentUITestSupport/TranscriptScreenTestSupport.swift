#if os(macOS) || os(iOS)
  import enum OmnigentCoreFFI.ActivityKind
  import enum OmnigentCoreFFI.ApprovalRisk
  import enum OmnigentCoreFFI.AttachmentKind
  import enum OmnigentCoreFFI.HarnessReadiness
  import enum OmnigentCoreFFI.ReportedValue
  import enum OmnigentCoreFFI.RowRole
  import enum OmnigentCoreFFI.TurnStatus
  import struct OmnigentCoreFFI.Activity
  import struct OmnigentCoreFFI.ApprovalModeOption
  import struct OmnigentCoreFFI.Attachment
  import struct OmnigentCoreFFI.CreationAgent
  import struct OmnigentCoreFFI.CreationCatalog
  import struct OmnigentCoreFFI.CreationHost
  import struct OmnigentCoreFFI.CreationSelection
  import struct OmnigentCoreFFI.CreationWorkspace
  import struct OmnigentCoreFFI.DetailSection
  import struct OmnigentCoreFFI.EventSection
  import struct OmnigentCoreFFI.HostDirectoryListing
  import struct OmnigentCoreFFI.HostWorktree
  import struct OmnigentCoreFFI.ReplyQuote
  import struct OmnigentCoreFFI.SessionHeader
  import struct OmnigentCoreFFI.SessionSettings
  import struct OmnigentCoreFFI.ShellInput
  import struct OmnigentCoreFFI.SlashCommand
  import Foundation

  @testable import OmnigentUIComponents
#endif

#if os(macOS)
  import AppKit
  import Observation
  import OmnigentPlatform
  import OmnigentViewTesting
#endif

#if os(macOS)
  /// What a screen's view modes, panel and composer would be in the app.
  @MainActor
  @Observable
  final class ConversationTestModel {
    var state: ConversationViewState
    var composer = ComposerViewState()
    @ObservationIgnored @NativeValue var mode: SessionViewMode
    @ObservationIgnored @NativeValue var showsInspector: Bool
    @ObservationIgnored @NativeValue var draft: String
    /// The screen is a tab kept built while another shows.
    var isHiddenTab = false
    /// The window's titlebar holds the tabs.
    var tabsInTitlebar = false
    /// The chat's tab in the strip carries the Chat / Terminal switch, as on a Mac.
    var tabCarriesViewSwitch = false
    /// The commands the menus would run.
    @ObservationIgnored var commands: SessionCommandActions?
    /// The trailing toolbar widths the screen reports to the tab strip.
    @ObservationIgnored var trailingItems: Int?

    init(_ state: ConversationViewState) {
      _mode = .local(SessionViewMode.chat)
      _showsInspector = .local(false)
      _draft = .local("")
      self.state = state
    }
  }

  /// Keeps the native screen mounted while the host changes session state or tab focus.
  struct ConversationTestHost {
    let model: ConversationTestModel
    var actions = ConversationActions()
    var composerActions = ComposerActions(send: {})
    var extras = ConversationExtras()

    func makeView(in context: NativeViewContext) -> NSView {
      let host = Screen(frame: .zero)
      host.observation.start {
        var values = context
        values.isTabContentHidden = model.isHiddenTab
        values.tabsInTitlebar = model.tabsInTitlebar
        values.tabCarriesViewSwitch = model.tabCarriesViewSwitch
        values.workspaceCommands = { [weak model = model] in model?.commands = $0?.sessionCommands }
        values.titlebarTrailingItems = { [weak model = model] in model?.trailingItems = $0 }
        let screen = ConversationScreen(
          state: model.state, composer: model.composer, draft: ComposerDraft(model.$draft),
          showsInspector: model.$showsInspector, mode: model.$mode, actions: actions,
          composerActions: composerActions, extras: extras
        ) { _ in NSTextField(labelWithString: "the terminal surface") }
        return (screen, values)
      } deliver: { [weak host] screen, values in
        guard let host else { return }
        if let view = host.content {
          screen.update(view, in: values)
        } else {
          host.content = screen.makeView(in: values)
        }
      }
      return host
    }

    private final class Screen: NativeSlot {
      let observation = NativeObservation()
    }
  }

  /// Anchors actions and sheets to the same window as the transcript under test.
  @MainActor
  func transcriptScreen(
    _ content: (NativeViewContext) -> NSView, actions: ConversationActions = ConversationActions(),
    width: CGFloat = 700, height: CGFloat = 500, layout: LayoutWidth = .regular
  ) -> OffscreenWindow<NSView> {
    let root = NativeLayoutView(frame: CGRect(x: 0, y: 0, width: width, height: height))
    var context = NativeViewContext(view: root)
    context.conversationActions = actions
    context.layoutWidth = layout
    context.flattensGlass = true
    root.addSubview(content(context))
    return transcriptScreen(root, width: width, height: height)
  }

  @MainActor
  func transcriptScreen(
    _ view: NSView, width: CGFloat = 700, height: CGFloat = 500
  ) -> OffscreenWindow<NSView> {
    OffscreenWindow(view, width: width, height: height)
  }

  @MainActor
  func transcriptScreen(
    _ content: () -> NSView, width: CGFloat = 700, height: CGFloat = 500
  ) -> OffscreenWindow<NSView> {
    transcriptScreen(content(), width: width, height: height)
  }

  @MainActor
  func selectionHost(
    insets: ContentInsets, reply: @escaping @MainActor (String) -> Void,
    ask: (@MainActor (String) -> Void)?, in context: NativeViewContext, text: NSView
  ) -> NSView {
    let content = NativeStack(
      .vertical,
      insets: insets, views: [text])
    let host = NativeLayoutView(frame: .zero)
    host.addSubview(NativeScrollPane(content: content))
    let popup = TranscriptSelectionPopup(frame: .zero)
    var values = context
    values.conversationActions.replyWithSelection = reply
    values.conversationActions.askInSideChat = ask
    popup.apply(values, feed: TranscriptScrollFeed())
    host.addSubview(popup)
    return host
  }

  /// Takes the keyboard from the window's views. With the system's keyboard navigation on (a CI
  /// image's setting) a window gives the keyboard to its first control as it opens, and a row
  /// then shows at rest what it reveals on focus.
  @MainActor
  func restKeyboard(_ screen: OffscreenWindow<NSView>) {
    screen.window.makeFirstResponder(nil)
    screen.settle()
  }

  /// Lets what a click or a view's `task` started finish: a run loop spun inside the test's job
  /// would hold those tasks back on the main queue, so this suspends instead. It returns once the
  /// window is at rest, within `milliseconds`; a task's later `Task.sleep` is not waited for.
  @MainActor
  func letTasksRun(_ screen: OffscreenWindow<NSView>, milliseconds: Int = 60) async throws {
    await screen.settleTasks(limit: .milliseconds(milliseconds))
  }

  /// Lets a transcript's opening end: its wait for the framing scroll to land, which takes as
  /// long as this machine's timers and main thread make it, and then what follows that wait.
  @MainActor
  func letOpeningEnd(_ screen: OffscreenWindow<NSView>) async throws {
    try await TranscriptFollow.waitForFrameLanding()
    await screen.settleTasks(limit: .milliseconds(300))
  }

  /// Whether `condition` comes true within ten seconds, for what takes however long the machine
  /// and the suites running beside this one let it. The limit is in time, whatever a check costs.
  @MainActor
  func waitUntil(
    _ screen: OffscreenWindow<NSView>, _ condition: @MainActor () throws -> Bool
  ) async throws -> Bool {
    try await screen.waitUntil(timeout: .seconds(10), condition)
  }

  /// The selection popup reads the selection when its event monitor sees an event, which only
  /// `NSApp.sendEvent` delivers; a key up reaches nothing else here.
  @MainActor
  func announceSelection(_ screen: OffscreenWindow<NSView>) async throws {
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
    fileprivate var items: [String: () -> CGRect?] = [:]

    var frames: [String: CGRect] { items.compactMapValues { $0() } }
  }

  extension NSView {
    /// Reads the current frame without replacing the control or changing its layout.
    func recordingFrame(_ name: String, in log: FrameLog) -> Self {
      log.items[name] = { [weak self] in
        guard let self, let root = unsafe window?.contentView else { return nil }
        return convert(bounds, to: root)
      }
      return self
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

#if os(macOS)
  /// The width of the pane a transcript sits in, which a test changes as a resize does.
  @MainActor
  @Observable
  final class PaneWidth {
    var value: CGFloat {
      didSet { resize?(value) }
    }
    @ObservationIgnored fileprivate var resize: ((CGFloat) -> Void)?

    init(_ value: CGFloat) {
      self.value = value
    }
  }

  /// The transcript in a pane whose width changes under it.
  @MainActor
  struct ResizedTranscriptHost {
    let conversation: LiveConversation
    let width: PaneWidth
    var actions = ConversationActions()
    var duringResize: @MainActor () -> Void = {}

    func makeView(in context: NativeViewContext = .init()) -> NSView {
      let pane = VariableWidthTranscript(frame: .zero)
      pane.addSubview(
        LiveTranscriptHost(conversation: conversation, actions: actions).makeView(in: context))
      pane.duringResize = duringResize
      // A native split view can lay out multiple widths before the run loop commits a frame.
      pane.targetWidth = width.value
      width.resize = { [weak pane] changedWidth in
        pane?.targetWidth = changedWidth
        pane?.requestLayout()
      }
      return pane
    }
  }

  private final class VariableWidthTranscript: NativeLayoutView {
    var targetWidth: CGFloat = 0
    var duringResize: @MainActor () -> Void = {}

    override func arrange(in rect: CGRect) {
      guard let transcript = subviews.first else { return }
      let resized = transcript.frame.width != targetWidth && !transcript.frame.isEmpty
      transcript.place(
        in: CGRect(
          x: rect.minX, y: rect.minY, width: targetWidth, height: max(0, rect.height - 68)))
      if resized { duringResize() }
    }
  }

  /// What the transcript's scroll view held when a frame was committed.
  struct CommittedFrame: Equatable {
    /// A selectable text in view and its frame in the scrolled content.
    struct Line: Equatable {
      var text: String
      var frame: CGRect
    }

    /// The part of the content in view.
    var viewport: CGRect
    /// The viewport's bottom that the content keeps clear, as under a dock.
    var bottomInset: CGFloat
    var lines: [Line]
    /// The scroll view clips what it scrolls to its own bounds, the pane's.
    var clips: Bool

    /// Points scrolled below the top of the content.
    var offset: CGFloat { viewport.minY }

    /// The middle of what the reader sees, where the reading anchor is taken.
    var middle: CGFloat { viewport.minY + (viewport.height - bottomInset) / 2 }

    /// From the leading edge of the answers' text to the trailing edge of the questions': the
    /// rows' width less their own padding. `nil` with no text in view.
    var textSpan: CGFloat? {
      guard let leading = lines.map(\.frame.minX).min(), let trailing = trailingEdge else {
        return nil
      }
      return trailing - leading
    }

    /// The trailing edge of the text furthest that way, in the viewport's own coordinates.
    var trailingEdge: CGFloat? { lines.map(\.frame.maxX).max() }

    /// The text nearest the reader's middle.
    var lineAtMiddle: Line? {
      lines.min { abs($0.frame.midY - middle) < abs($1.frame.midY - middle) }
    }

    /// How far below the reader's middle the text `text` is; `nil` when it is not in view.
    func distanceBelowMiddle(of text: String) -> CGFloat? {
      lines.first { $0.text == text }.map { $0.frame.midY - middle }
    }
  }

  /// Records the transcript at each frame Core Animation commits. It commits its transaction
  /// from a main run loop observer of order 2 000 000, before the loop waits or exits, with
  /// the window layout inside it; an observer after that one reads what the
  /// frame went out with, whatever a layout pass passed through on the way.
  @MainActor
  final class CommittedFrames {
    /// After Core Animation's own observer.
    private static let order: CFIndex = 2_500_000

    private let scrollView: NSScrollView
    /// The frame before anything recorded.
    let settled: CommittedFrame
    private var frames: [CommittedFrame] = []
    private var initial: CommittedFrame?

    /// Reads `transcript` where the window has more than one conversation, and the window's
    /// tallest scroll view otherwise.
    init(_ screen: OffscreenWindow<NSView>, transcript: NSScrollView? = nil) throws {
      guard let scrollView = transcript ?? TranscriptScrollDriver(screen: screen).scrollView else {
        throw OffscreenWindowError.notFound("transcript scroll view")
      }
      self.scrollView = scrollView
      settled = Self.read(scrollView)
    }

    /// The frames committed while `drive` runs, each once however many loops it stayed for.
    func recording(_ drive: () throws -> Void) rethrows -> [CommittedFrame] {
      let observer = startRecording()
      defer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
      try drive()
      return frames
    }

    /// Also lets changes observed on the main actor reach the next display pass.
    func recordingAsync(_ drive: @MainActor () async throws -> Void) async rethrows
      -> [CommittedFrame]
    {
      let observer = startRecording()
      defer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
      try await drive()
      return frames
    }

    private func startRecording() -> CFRunLoopObserver? {
      frames = []
      initial = Self.read(scrollView)
      // A loop that `RunLoop.run(until:)` ends after one source exits without waiting.
      let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue
      let observer = CFRunLoopObserverCreateWithHandler(
        nil, activities, true, Self.order
      ) { [weak self] _, _ in
        MainActor.assumeIsolated { self?.committed() }
      }
      CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
      return observer
    }

    private func committed() {
      let frame = Self.read(scrollView)
      if frame != frames.last ?? initial { frames.append(frame) }
    }

    /// The scroll view as it is now. Rows that left the viewport can keep their views, so only
    /// texts within it count.
    private static func read(_ scrollView: NSScrollView) -> CommittedFrame {
      let viewport = scrollView.contentView.bounds
      var lines: [CommittedFrame.Line] = []
      var unvisited = scrollView.documentView.map { [$0] } ?? []
      while let view = unvisited.popLast() {
        unvisited.append(contentsOf: view.subviews)
        if let text = view as? MessageTextKitView {
          lines += paragraphs(of: text, in: scrollView.documentView).filter {
            $0.frame.intersects(viewport)
          }
          continue
        }
        if let drawn = view as? MessageTextRasterView {
          // A drawing shows its text unless a live view lies over it, which reads itself.
          if drawn.drawnText != nil {
            lines += paragraphs(of: drawn, in: scrollView.documentView).filter {
              $0.frame.intersects(viewport)
            }
          }
          continue
        }
        guard let field = view as? NSTextField else { continue }
        let frame = field.convert(field.bounds, to: scrollView.documentView)
        if frame.intersects(viewport) {
          lines.append(CommittedFrame.Line(text: field.stringValue, frame: frame))
        }
      }
      lines.sort { ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX) }
      return CommittedFrame(
        viewport: viewport, bottomInset: scrollView.contentInsets.bottom, lines: lines,
        clips: scrollView.contentView.clipsToBounds)
    }
  }

  extension CommittedFrames {
    /// A TextKit message's paragraphs as the renderer draws them, one text each: its
    /// plain text and the bounds of its lines, in `container`'s coordinates.
    static func paragraphs(of text: MessageTextKitView, in container: NSView?)
      -> [CommittedFrame.Line]
    {
      guard let layout = text.textLayoutManager,
        let string = layout.textContentManager.flatMap({ $0 as? NSTextContentStorage })?
          .attributedString
      else { return [] }
      return paragraphs(laidOutBy: layout, string: string, ensuresLayout: false).map {
        CommittedFrame.Line(text: $0.text, frame: text.convert($0.frame, to: container))
      }
    }

    /// A drawn run's paragraphs, laid out again as its drawing was: its document's text on a
    /// TextKit stack the drawing's width wide, below the run's top inset.
    static func paragraphs(of drawn: MessageTextRasterView, in container: NSView?)
      -> [CommittedFrame.Line]
    {
      let storage = NSTextContentStorage()
      let layout = NSTextLayoutManager()
      storage.addTextLayoutManager(layout)
      let textContainer = NSTextContainer(
        size: CGSize(width: drawn.raster.width, height: 10_000_000))
      textContainer.lineFragmentPadding = 0
      layout.textContainer = textContainer
      storage.textStorage?.setAttributedString(drawn.document.text)
      return paragraphs(laidOutBy: layout, string: drawn.document.text, ensuresLayout: true).map {
        let frame = $0.frame.offsetBy(dx: 0, dy: drawn.raster.topInset)
        return CommittedFrame.Line(text: $0.text, frame: drawn.convert(frame, to: container))
      }
    }

    /// Each paragraph `layout` lays out: its copied text, and the bounds of its lines in the
    /// layout's coordinates. A live view's layout is read as it is, not laid out further.
    private static func paragraphs(
      laidOutBy layout: NSTextLayoutManager, string: NSAttributedString, ensuresLayout: Bool
    ) -> [CommittedFrame.Line] {
      guard let content = layout.textContentManager else { return [] }
      var lines: [CommittedFrame.Line] = []
      _ = layout.enumerateTextLayoutFragments(
        from: layout.documentRange.location, options: ensuresLayout ? [.ensuresLayout] : []
      ) { fragment in
        guard let range = fragment.textElement?.elementRange else { return true }
        let start = content.offset(from: content.documentRange.location, to: range.location)
        let length = content.offset(from: range.location, to: range.endLocation)
        let text = string.messageCopyText(in: NSRange(location: start, length: length))
          .trimmingCharacters(in: .whitespacesAndNewlines)
        let bounds = fragment.textLineFragments.map(\.typographicBounds).reduce(CGRect?.none) {
          $0?.union($1) ?? $1
        }
        guard !text.isEmpty, let bounds else { return true }
        let frame = bounds.offsetBy(
          dx: fragment.layoutFragmentFrame.minX, dy: fragment.layoutFragmentFrame.minY)
        lines.append(CommittedFrame.Line(text: text, frame: frame))
        return true
      }
      return lines
    }
  }

  // An expectation on a frame would otherwise print every text in view.
  extension CommittedFrame: CustomReflectable {
    var customMirror: Mirror { Mirror(reflecting: "frame at \(offset), \(viewport.width) wide") }
  }

  /// Lets the main run loop commit frames for `seconds`, with no layout forced from outside: a
  /// width set before it is laid out in the display cycle, as the app's is.
  @MainActor
  func commitFrames(for seconds: TimeInterval) {
    RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
  }
#endif
