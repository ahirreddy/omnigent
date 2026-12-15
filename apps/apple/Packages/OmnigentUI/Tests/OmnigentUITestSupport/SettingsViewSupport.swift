#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import OmnigentUIComponents
  import Observation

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
#endif
