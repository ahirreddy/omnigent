#if os(macOS)
  import OmnigentCoreFFI
  import AppKit
  import Observation
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  @testable import OmnigentUIComponents

  /// Records what the Pull Requests tab asks of the app, and answers links and comments.
  @MainActor
  final class PullRequestSpy {
    var calls: [String] = []
    var opened: [URL] = []
    var linkFinished: (@MainActor (Bool) -> Void)?
    var commentFinished: (@MainActor (Bool) -> Void)?

    var open: @MainActor (URL) -> Void { { [self] in opened.append($0) } }

    var actions: PullRequestPanelActions {
      var actions = PullRequestPanelActions()
      actions.select = { [self] in calls.append("select \($0)") }
      actions.showList = { [self] in calls.append("show list") }
      actions.link = { [self] address, finished in
        calls.append("link \(address)")
        linkFinished = finished
      }
      actions.unlink = { [self] in calls.append("unlink \($0)") }
      actions.refresh = { [self] in calls.append("refresh") }
      actions.loadLabels = { [self] in calls.append("load labels") }
      actions.setLabel = { [self] in calls.append("label \($0) \($1)") }
      actions.loadReviewers = { [self] in calls.append("load reviewers") }
      actions.setReviewer = { [self] in calls.append("reviewer \($0) \($1)") }
      actions.loadMergeMethods = { [self] in calls.append("load methods") }
      actions.merge = { [self] in calls.append("merge \($0)") }
      actions.disableAutoMerge = { [self] in calls.append("disable auto-merge") }
      actions.comment = { [self] text, finished in
        calls.append("comment \(text)")
        commentFinished = finished
      }
      actions.dismissError = { [self] in calls.append("dismiss error") }
      return actions
    }

    var extras: PullRequestPanelExtras {
      var extras = PullRequestPanelExtras()
      extras.actions = actions
      return extras
    }
  }

  enum PullRequestFixture {
    static let url = "https://example.test/acme/app/pull/7"
    static let otherURL = "https://example.test/acme/app/pull/8"

    /// Two linked PRs, so the list shows rather than the one PR's detail.
    static var two: [PullRequestSummary] {
      [summary(), summary(id: "8", number: 8, url: otherURL)]
    }

    static func summary(
      id: String = "7", number: Int = 7, status: PullRequestSummary.Status = .open,
      url: String = Self.url, detail: String? = nil
    ) -> PullRequestSummary {
      PullRequestSummary(
        id: id, number: number, title: "Add the sidebar", repo: "acme/app", url: url,
        status: status, detail: detail)
    }

    static var detail: PullRequestDetailViewState {
      PullRequestDetailViewState(
        url: url, title: "Add the sidebar", numberLabel: "#7", status: .ready,
        context: "acme/app: sidebar to main", providerName: "GitHub")
    }
  }

  extension OffscreenWindow {
    /// The first text field in the window.
    var firstTextField: NSTextField? {
      allViews.lazy.compactMap { $0 as? NSTextField }.first { $0.isEditable }
    }

    /// Clicks into a field, then types.
    func typeIntoField(_ text: String) throws {
      try click(#require(firstTextField))
      try type(text)
    }
  }

  /// Sandbox states as the app's adapter hands them over.
  @MainActor
  enum SandboxFixture {
    static let wake = SandboxStatusState.Operation(
      id: "wake", title: "Wake", help: "Brings the sandbox and its agent back.")
    static let stop = SandboxStatusState.Operation(
      id: "stop", title: "Stop Agent", help: "Ends the agent\u{2019}s process.",
      isDestructive: true)

    /// A sandbox showing `mark` and `summary`, with Wake and Stop both applying.
    static func state(
      _ mark: SandboxStatusState.Mark, _ summary: String,
      operations: [SandboxStatusState.Operation] = [wake, stop]
    ) -> SandboxStatusState {
      SandboxStatusState(
        mark: mark, title: "Modal Sandbox", summary: summary, operations: operations)
    }

    static var running: SandboxStatusState {
      var state = state(.running, "Running")
      state.host = .online
      state.runner = .online
      return state
    }

    /// Actions that record each operation asked for and answer with `refusal`.
    static func actions(_ log: HostLog, refusal: String? = nil) -> SandboxStatusActions {
      SandboxStatusActions { id in
        log.add(id)
        return refusal
      }
    }
  }

  extension OffscreenWindow {
    /// The middle of the accessibility element with `identifier`, as a click point.
    func center(of identifier: String) throws -> CGPoint {
      let frame = try withAccessibilityTree { try accessibilityFrame(identifier) }
      return CGPoint(x: frame.midX, y: frame.midY)
    }

    /// Whether the accessibility tree has an element with `identifier`.
    func hasElement(_ identifier: String) throws -> Bool {
      try withAccessibilityTree {
        do {
          _ = try accessibilityElement(identifier)
          return true
        } catch OffscreenWindowError.notFound {
          return false
        }
      }
    }

    /// The words the element with `identifier` gives assistive technology: its label, title
    /// and value, whichever it has.
    func words(of identifier: String) throws -> [String] {
      try withAccessibilityTree {
        let element = try accessibilityElement(identifier)
        let names = ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"]
        return names.compactMap { name in
          guard element.responds(to: NSSelectorFromString(name)) else { return nil }
          return element.value(forKey: name) as? String
        }
      }
    }
  }

  /// Records what a view's closures were called with, in order.
  @MainActor
  final class ActionLog {
    private(set) var entries: [String] = []

    func record(_ entry: String) {
      entries.append(entry)
    }
  }

  /// Holds a value a view edits through a binding, so a test can read what the controls wrote.
  @MainActor
  @Observable
  final class EditedValue<Value> {
    var value: Value

    init(_ value: Value) {
      self.value = value
    }

    var binding: NativeValue<Value> {
      NativeValue(get: { self.value }, set: { self.value = $0 })
    }
  }

  /// A failure to find an AppKit control in the window.
  struct MissingControl: Error, CustomStringConvertible {
    let description: String
  }

  extension OffscreenWindow {
    /// Every switch in layout order.
    var switches: [NSControl] {
      allViews.compactMap { $0 as? NSSwitch }
    }

    /// Editable plain-text fields in layout order.
    var textFields: [NSTextField] {
      allViews.compactMap { $0 as? NSTextField }
        .filter { $0.isEditable && !($0 is NSSecureTextField || $0 is NSSearchField) }
    }

    /// Every `SecureField`, in layout order.
    var secureFields: [NSSecureTextField] {
      allViews.compactMap { $0 as? NSSecureTextField }
    }

    /// Every system search field (`SearchField`), in layout order.
    var searchFields: [NSSearchField] {
      allViews.compactMap { $0 as? NSSearchField }
    }

    /// Every `Picker` and `Menu` drawn as a pop-up button, in layout order.
    var popUps: [NSButton] {
      allViews.compactMap { $0 as? NSPopUpButton }
    }

    /// Every segmented `Picker`, in layout order.
    var segmentedControls: [NSSegmentedControl] {
      allViews.compactMap { $0 as? NSSegmentedControl }
    }

    /// The frames of the plain buttons, in reading order: every control that isn't a field, picker,
    /// switch or stepper. A disabled button isn't a control, so check what clicking one did.
    var buttonFrames: [CGRect] { buttonFrames(including: { _ in false }) }

    /// Includes native controls in a pane alongside the form's standard buttons.
    func buttonFrames(including matches: (NSView) -> Bool) -> [CGRect] {
      let root = activeWindow.contentView
      let others: [NSView] =
        switches + textFields + secureFields + searchFields + popUps + segmentedControls
        + allViews.filter { $0 is NSStepper || $0 is NSDatePicker }
      let controls = controlFrames(including: matches)
      let disabled = allViews.compactMap { $0 as? NSButton }.filter { !$0.isEnabled }
      let otherFrames = (others + disabled).map { $0.convert($0.bounds, to: root) }
      return controls.filter { frame in
        !otherFrames.contains { $0.contains(CGPoint(x: frame.midX, y: frame.midY)) }
      }
    }

    /// Clicks a plain button by its position in `buttonFrames`.
    func clickButton(at index: Int) throws {
      let frames = buttonFrames
      guard frames.indices.contains(index) else {
        throw MissingControl(description: "button \(index) of \(frames.count)")
      }
      try click(CGPoint(x: frames[index].midX, y: frames[index].midY))
    }

    /// Replaces a field's text with real key presses, as selecting all and typing does.
    func replaceText(in field: NSTextField, with text: String) throws {
      try click(field)
      field.currentEditor()?.selectAll(nil)
      if text.isEmpty {
        try press(keyCode: 51, characters: "\u{7F}")
      } else {
        try type(text)
      }
      settle(0.02)
    }

    /// Steps one element of a date picker with real events: a click selects its first element,
    /// Right moves along, and Up or Down changes the one selected.
    func step(_ picker: NSDatePicker, element: Int = 0, upward: Bool) throws {
      let frame = picker.convert(picker.bounds, to: activeWindow.contentView)
      try click(CGPoint(x: frame.minX + 8, y: frame.midY))
      for _ in 0..<element { try press(keyCode: 124, characters: "\u{F703}") }
      try press(keyCode: upward ? 126 : 125, characters: upward ? "\u{F700}" : "\u{F701}")
      settle()
    }

    /// Sets a switch by clicking its side: a click on the right turns it on, the left off.
    func set(_ control: NSControl, isOn: Bool) throws {
      let frame = control.convert(control.bounds, to: activeWindow.contentView)
      try click(CGPoint(x: isOn ? frame.maxX - 6 : frame.minX + 6, y: frame.midY))
    }

    /// Opens a pop-up and chooses one of its items, however deep.
    func choose(_ title: String, inPopUp popUp: NSButton) throws {
      let frame = popUp.convert(popUp.bounds, to: activeWindow.contentView)
      let menu = try openMenu(CGPoint(x: frame.midX, y: frame.midY))
      try choose(title, in: menu)
    }

    /// The titles a pop-up offers, separators and section headers included.
    func titles(inPopUp popUp: NSButton) throws -> [String] {
      let frame = popUp.convert(popUp.bounds, to: activeWindow.contentView)
      return try openMenu(CGPoint(x: frame.midX, y: frame.midY)).items.map(\.title)
    }

    /// Clicks a segment; a segmented picker sizes them about equally.
    func click(segment index: Int, of control: NSSegmentedControl) throws {
      let frame = control.convert(control.bounds, to: activeWindow.contentView)
      let width = frame.width / CGFloat(control.segmentCount)
      try click(CGPoint(x: frame.minX + width * (CGFloat(index) + 0.5), y: frame.midY))
    }
  }

  extension OffscreenWindow {
    /// Lets what the view started with `Task` or `.task` run: a run loop spun inside this test's
    /// job holds them back on the main queue, so the test has to suspend. It returns once the
    /// window is at rest; each pass adds 20 ms to the limit.
    func letTasksRun(passes: Int = 4) async throws {
      await settleTasks(limit: .milliseconds(20 * passes + 10))
    }
  }

  /// The section in a scrolling document using this test's preferences.
  @MainActor
  func settingsForm<Pane: SettingsContent>(
    store: UserDefaults, width: CGFloat = 800, height: CGFloat = 800,
    scheme: InterfaceScheme? = nil,
    _ pane: () -> Pane
  ) -> OffscreenWindow<NSView> {
    SystemSideEffects.reset()
    let root = NativeLayoutView(frame: .zero)
    var context = NativeViewContext(view: root)
    context.settingsDefaults = store
    if let scheme { context.colorScheme = scheme }
    let contents = pane().makeView(in: context)
    let document = NativeStack(insets: ContentInsets(20), views: [contents])
    root.addSubview(NativeScrollPane(content: document))
    return OffscreenWindow(root, width: width, height: height)
  }

  /// Presents a native sheet over the offscreen test window.
  @MainActor
  func sheetScreen<Content: SettingsContent>(
    store: UserDefaults? = nil, _ content: () -> Content
  ) -> OffscreenWindow<NSView> {
    SystemSideEffects.reset()
    let root = NSView()
    let screen = OffscreenWindow(root, width: 800, height: 700)
    var context = NativeViewContext(view: root)
    context.settingsDefaults = store ?? .standard
    context.presentSheet("Settings", showsDone: false) { content().makeView(in: $0) }
    screen.settle(0.3)
    return screen
  }

  extension OffscreenWindow {
    /// A sheet's own controls, in reading order.
    var sheetButtons: [CGRect] { buttonFrames }

    func clickSheetButton(at index: Int) throws {
      try clickButton(at: index)
    }
  }

  extension CGRect {
    /// The point a click on this frame lands on.
    var center: CGPoint { CGPoint(x: midX, y: midY) }
  }

  /// Holds an async action open until the test lets it finish.
  @MainActor
  final class AsyncGate {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false

    func wait() async {
      if isOpen { return }
      await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
      isOpen = true
      for waiter in waiters { waiter.resume() }
      waiters = []
    }
  }

  extension WorkspaceSlots {
    /// Every tab's content is a line a test can read.
    static var filled: WorkspaceSlots {
      WorkspaceSlots(
        files: NSTextField(labelWithString: "files slot"),
        changes: NSTextField(labelWithString: "changes slot"),
        search: NSTextField(labelWithString: "search slot"),
        agents: NSTextField(labelWithString: "agents slot"))
    }
  }
#endif
