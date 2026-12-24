#if os(macOS)
  import enum OmnigentCoreFFI.ApprovalRisk
  import enum OmnigentCoreFFI.HarnessReadiness
  import struct OmnigentCoreFFI.ApprovalModeOption
  import struct OmnigentCoreFFI.CreationAgent
  import struct OmnigentCoreFFI.CreationCatalog
  import struct OmnigentCoreFFI.CreationHost
  import struct OmnigentCoreFFI.CreationSelection
  import struct OmnigentCoreFFI.CreationWorkspace
  import struct OmnigentCoreFFI.HostDirectoryListing
  import struct OmnigentCoreFFI.HostWorktree
  import struct OmnigentCoreFFI.ReplyQuote
  import struct OmnigentCoreFFI.ShellInput
  import struct OmnigentCoreFFI.SlashCommand
  import AppKit
  import Foundation
  import ObjectiveC
  import Observation
  import OmnigentPlatform
  import OmnigentViewTesting
  import Testing

  @testable import OmnigentUIComponents

  /// The CLI composer with a real draft, the way a screen hosts it.
  @MainActor
  struct CLIComposerHost {
    let state: ComposerViewState
    let actions: ComposerActions
    let layoutStyle: ComposerLayoutStyle
    let preferences: TranscriptPreferences
    let draft: String

    func makeView(in context: NativeViewContext) -> NSView {
      let composer = CLIComposer(draft: .local(draft), state: state, actions: actions)
      var editor: NSView?
      return ObservedContent(
        reading: { preferences.appearance(style: .cli) },
        render: { appearance in
          var values = context
          values.composerLayoutStyle = layoutStyle
          values.transcriptAppearance = appearance
          if let editor {
            composer.update(editor, in: values)
          } else {
            editor = composer.makeView(in: values)
          }
          return editor
        })
    }
  }

  /// Hosts the CLI composer off screen with its own preferences.
  @MainActor
  func cliComposerScreen(
    _ state: ComposerViewState, actions: ComposerActions, layoutStyle: ComposerLayoutStyle = .card,
    layout: LayoutWidth = .regular, draft: String = "", width: CGFloat = 800
  ) throws -> OffscreenWindow<NSView> {
    let defaults = try #require(UserDefaults(suiteName: "cli-composer-\(UUID().uuidString)"))
    return transcriptScreen(
      CLIComposerHost(
        state: state, actions: actions, layoutStyle: layoutStyle,
        preferences: TranscriptPreferences(defaults: defaults), draft: draft
      ).makeView(in:),
      width: width, height: 300, layout: layout)
  }

  /// Requests the native accessibility tree in this test process.
  extension OffscreenWindow {
    /// Runs `body` with the tree on, and turns it off again.
    func withAccessibilityTree<Result>(_ body: () throws -> Result) throws -> Result {
      let setter = NSSelectorFromString("accessibilitySetValue:forAttribute:")
      _ = unsafe NSApp.perform(setter, with: true, with: "AXEnhancedUserInterface")
      defer { _ = unsafe NSApp.perform(setter, with: false, with: "AXEnhancedUserInterface") }
      settle(0.2)
      return try body()
    }

    /// The accessibility element with this identifier.
    func accessibilityElement(_ identifier: String) throws -> NSObject {
      var pending: [Any] = [activeWindow.contentView ?? host]
      var seen = Set<ObjectIdentifier>()
      while let next = pending.popLast() {
        guard let element = next as? NSObject, seen.insert(ObjectIdentifier(element)).inserted
        else { continue }
        if Self.attribute("accessibilityIdentifier", of: element) as? String == identifier {
          return element
        }
        if let children = Self.attribute("accessibilityChildren", of: element) as? [Any] {
          pending.append(contentsOf: children)
        } else {
          // AppKit's table row and cell proxies expose children through the attribute API.
          let selector = NSSelectorFromString("accessibilityAttributeValue:")
          if element.responds(to: selector),
            let children = unsafe element.perform(selector, with: "AXChildren")?
              .takeUnretainedValue() as? [Any]
          {
            pending.append(contentsOf: children)
          }
        }
      }
      throw OffscreenWindowError.notFound(identifier)
    }

    /// Where the element with this identifier is, from the top left of the window's root view.
    func accessibilityFrame(_ identifier: String) throws -> CGRect {
      let element = try accessibilityElement(identifier)
      let frame = Self.attribute("accessibilityFrame", of: element) as? NSValue
      guard let onScreen = frame?.rectValue else {
        throw OffscreenWindowError.notFound("the frame of \(identifier)")
      }
      return (activeWindow.contentView ?? host).convert(
        activeWindow.convertFromScreen(onScreen), from: nil)
    }

    /// Clicks the middle of the element with this identifier.
    func clickElement(_ identifier: String) throws {
      let frame = try withAccessibilityTree { try accessibilityFrame(identifier) }
      try click(CGPoint(x: frame.midX, y: frame.midY))
    }

    /// The custom action of this name on an element.
    func customAction(_ name: String, of element: NSObject) throws -> NSAccessibilityCustomAction {
      let actions = Self.attribute("accessibilityCustomActions", of: element)
      guard
        let action = (actions as? [NSAccessibilityCustomAction])?.first(where: { $0.name == name })
      else { throw OffscreenWindowError.notFound(name) }
      return action
    }

    private static func attribute(_ name: String, of element: NSObject) -> Any? {
      element.responds(to: NSSelectorFromString(name)) ? element.value(forKey: name) : nil
    }
  }

  /// Stands in for `startDictation:` for this test process: the real one takes the microphone and
  /// shows the system's HUD on the person's screen. `NSApp.sendAction` is what the product calls.
  @MainActor
  enum DictationStub {
    static var count = 0
    /// Whether a responder takes the action; `false` is a Mac with dictation off.
    static var isAccepted = true
    private static var isInstalled = false

    private typealias SendAction =
      @convention(c) (NSApplication, Selector, Selector, Any?, Any?) -> Bool
    nonisolated(unsafe) private static var originalSendAction: IMP?

    static func install() {
      guard !isInstalled else { return }
      isInstalled = true
      let selector = #selector(NSApplication.sendAction(_:to:from:))
      guard let method = unsafe class_getInstanceMethod(NSApplication.self, selector) else {
        preconditionFailure("NSApplication has no sendAction:to:from:")
      }
      unsafe originalSendAction = unsafe method_getImplementation(method)
      let replacement: SendAction = { application, name, action, target, sender in
        if action == NSSelectorFromString("startDictation:") {
          return MainActor.assumeIsolated {
            guard Self.isAccepted else { return false }
            Self.count += 1
            return true
          }
        }
        let original = unsafe unsafeBitCast(Self.originalSendAction, to: SendAction.self)
        return original(application, name, action, target, sender)
      }
      unsafe method_setImplementation(method, unsafeBitCast(replacement, to: IMP.self))
    }
  }

  /// Passes a drag location and a private pasteboard directly to the AppKit drop target.
  @MainActor
  final class ScriptedDraggingInfo: NSObject, NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    var draggingLocation: NSPoint
    let draggingDestinationWindow: NSWindow?
    let draggingSourceOperationMask: NSDragOperation = .every
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    let draggingSource: Any? = nil
    let draggingSequenceNumber = 1
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    let springLoadingHighlight: NSSpringLoadingHighlight = .none

    init(window: NSWindow, location: NSPoint, pasteboard: NSPasteboard) {
      draggingDestinationWindow = window
      draggingLocation = location
      draggingPasteboard = pasteboard
    }

    func slideDraggedImage(to screenPoint: NSPoint) {}

    func enumerateDraggingItems(
      options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?,
      classes classArray: [AnyClass],
      searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
      using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}

    func resetSpringLoading() {}

  }

  extension OffscreenWindow {
    /// A pasteboard private to one test, holding these items.
    func dragPasteboard(_ write: (NSPasteboard) -> Void) -> NSPasteboard {
      let pasteboard = NSPasteboard(name: NSPasteboard.Name("omnigent-test-\(UUID().uuidString)"))
      pasteboard.clearContents()
      write(pasteboard)
      return pasteboard
    }

    /// Whether `condition` comes true within ten seconds, for work a view does in its own tasks:
    /// a dropped item arrives from NSItemProvider however long the machine lets it.
    func eventually(_ condition: @MainActor () throws -> Bool) async throws -> Bool {
      try await waitUntil(timeout: .seconds(10), condition)
    }

    /// The middle of the editor, where a drop or a click lands on the composer.
    var editorCenter: CGPoint? {
      guard let textView, let scroll = textView.enclosingScrollView else { return nil }
      let frame = scroll.convert(scroll.bounds, to: host)
      return CGPoint(x: frame.midX, y: frame.midY)
    }

    /// The topmost drop target under a point, as AppKit picks it.
    private func dropTarget(at point: CGPoint) -> NSView? {
      allViews.last { view in
        !view.registeredDraggedTypes.isEmpty && !view.isHiddenOrHasHiddenAncestor
          && view.convert(view.bounds, to: host).contains(point)
      }
    }

    /// Enters the target at `point` with this pasteboard, as a drag crossing into it does.
    func beginScriptedDrop(
      at point: CGPoint, pasteboard: NSPasteboard
    ) throws -> ScriptedDrop {
      guard let target = dropTarget(at: point) else {
        throw OffscreenWindowError.notFound("a drop target at \(point)")
      }
      let info = ScriptedDraggingInfo(
        window: window, location: host.convert(point, to: nil), pasteboard: pasteboard)
      let operation = target.draggingEntered(info)
      settle(0.05)
      _ = target.draggingUpdated(info)
      settle(0.05)
      return ScriptedDrop(target: target, info: info, operation: operation)
    }

    /// Lets go of a drag.
    @discardableResult
    func finishScriptedDrop(_ drop: ScriptedDrop) -> Bool {
      let accepted =
        drop.target.prepareForDragOperation(drop.info)
        && drop.target.performDragOperation(drop.info)
      drop.target.concludeDragOperation(drop.info)
      settle(0.05)
      return accepted
    }

    /// The pointer leaves the target during a drag.
    func exitScriptedDrop(_ drop: ScriptedDrop) {
      drop.target.draggingExited(drop.info)
      settle(0.05)
    }
  }

  /// A drag over a drop target.
  @MainActor
  struct ScriptedDrop {
    let target: NSView
    let info: ScriptedDraggingInfo
    let operation: NSDragOperation
  }

  /// The composer's inputs, which a test changes between events as the app's store would.
  @MainActor @Observable
  final class ComposerScreenModel {
    var draft: String
    var state: ComposerViewState
    var focusRequest = 0

    init(draft: String = "", state: ComposerViewState) {
      self.draft = draft
      self.state = state
    }
  }

  /// Records every action the composer calls, in order, as one readable word each.
  @MainActor
  final class ComposerActionLog {
    var events: [String] = []
    var attachments: [ComposerAttachmentInput] = []
    /// What Up pulls back from the queue.
    var lastQueued: String?
    /// Earlier prompts, oldest first; `nil` until a test wires them through `history`.
    var prompts: [String] = []

    init() {
      // Mic starts the Mac's own dictation: a click on it must never reach the real one.
      DictationStub.install()
    }

    private func recorder(_ name: String) -> @MainActor () -> Void {
      { [self] in events.append(name) }
    }

    private func recorder<Value>(_ name: String) -> @MainActor (Value) -> Void {
      { [self] value in events.append("\(name):\(value)") }
    }

    /// Every action wired to this log; a test sets the ones it needs absent back to `nil`.
    var actions: ComposerActions {
      var extras = ComposerExtraActions(
        selectHost: { [self] in events.append("host:\($0.id)") },
        connectHost: recorder("connectHost"),
        selectApprovalMode: { [self] in events.append("mode:\($0.id)") },
        newSideChat: recorder("sideChat"),
        setGoal: recorder("goal"),
        togglePlan: recorder("plan"),
        editQueued: { [self] message, text in events.append("edit:\(message.id):\(text)") },
        sendQueuedNow: { [self] in events.append("sendNow:\($0.id)") },
        removeQueued: { [self] in events.append("remove:\($0.id)") },
        moveQueued: { [self] from, to in events.append("move:\(Array(from)):\(to)") },
        recallPrevious: { [self] in
          events.append("recallPrevious")
          return prompts.last
        },
        queueDraft: recorder("queueDraft"),
        reconnect: recorder("reconnect"),
        dismissCommandNotice: recorder("dismissNotice"),
        createAgent: recorder("createAgent"),
        importAgentBundle: recorder("importBundle"))
      extras.indicators = ComposerIndicatorActions(
        openPullRequests: recorder("pullRequests"), openSubagent: recorder("subagent"),
        openGoal: recorder("openGoal"))
      extras.attachMention = recorder("attachMention")
      extras.removeMention = recorder("removeMention")
      extras.quotes = ComposerQuoteActions(
        remove: recorder("removeQuote"),
        editLead: { [self] index, text in events.append("lead:\(index):\(text)") })
      extras.setSmartRouting = recorder("smartRouting")
      extras.restoreUnsent = recorder("restoreUnsent")
      return ComposerActions(
        send: recorder("send"), interrupt: recorder("stop"),
        addAttachments: { [self] in attachments.append(contentsOf: $0) },
        removeAttachment: { [self] in events.append("removeAttachment:\($0.id)") },
        retryAttachment: { [self] in events.append("retryAttachment:\($0.id)") },
        selectModel: { [self] in events.append("model:\($0 ?? "default")") },
        selectEffort: { [self] in events.append("effort:\($0 ?? "default")") },
        selectAgent: recorder("agent"),
        acknowledgeUncertainDelivery: recorder("acknowledge"),
        dismissDeliveryError: recorder("dismissDelivery"), extras: extras)
    }

    /// The history actions, reading `prompts` and `lastQueued` on the key press.
    var history: ComposerHistoryActions {
      ComposerHistoryActions(
        prompts: { [self] in prompts },
        takeLastQueued: { [self] in
          defer { lastQueued = nil }
          return lastQueued
        },
        sendAllQueued: recorder("sendAll"))
    }
  }

  /// The composer over a test's model, as a screen hosts it.
  @MainActor
  final class ComposerScreen: NativeSlot {
    private let changes = NativeObservation()

    init(
      model: ComposerScreenModel, actions: ComposerActions, owner: CommandReturnOwner? = nil,
      layout: ComposerLayoutStyle = .platformDefault, layoutWidth: LayoutWidth = .regular
    ) {
      super.init(frame: .zero)
      var context = NativeViewContext(view: self)
      context.commandReturnOwner = owner
      context.composerLayoutStyle = layout
      context.layoutWidth = layoutWidth
      let draft = NativeValue.constant(model).draft
      changes.start(
        {
          ComposerView(
            draft: draft, state: model.state, actions: actions, focusRequest: model.focusRequest)
        },
        deliver: { [weak self] source in
          guard let self else { return }
          if let content {
            source.update(content, in: context)
          } else {
            content = source.makeView(in: context)
          }
        })
    }

    override func arrange(in rect: CGRect) {
      guard let content else { return }
      let height = min(rect.height, content.contentSizeThatFits(width: rect.width).height)
      content.place(in: CGRect(x: 0, y: rect.maxY - height, width: rect.width, height: height))
    }
  }

  /// Opens the composer offscreen with the editor focused.
  @MainActor
  func openComposer(
    _ model: ComposerScreenModel, _ actions: ComposerActions, owner: CommandReturnOwner? = nil,
    appearance: NSAppearance.Name = .darkAqua
  ) -> OffscreenWindow<NSView> {
    let screen = OffscreenWindow(
      ComposerScreen(model: model, actions: actions, owner: owner), appearance: appearance)
    screen.focusEditor()
    // The focused editor can change which actions the composer displays.
    screen.settle()
    return screen
  }

  /// Mounts the sheet in its own native window so keyboard focus and dismissal match the app.
  @MainActor final class ComposerSheetHost: NativeLayoutView {
    init(
      size: CGSize = CGSize(width: 580, height: 540),
      sheet: @escaping @MainActor (NativeViewContext) -> NSView
    ) {
      super.init(frame: .zero)
      attachmentDidChange = { [weak self] attached in
        guard let self, attached else { return }
        NativeViewContext(view: self).presentSheet("", size: size, showsDone: false, content: sheet)
      }
    }
  }

  /// Key codes the composer's editor reads.
  enum ComposerKey {
    static let tab: UInt16 = 48
    static let returnKey: UInt16 = 36
    static let escape: UInt16 = 53
    static let upArrow: UInt16 = 126
    static let downArrow: UInt16 = 125
  }

  extension OffscreenWindow {
    /// The composer's editor, which takes the keyboard when it comes on screen.
    var textView: NSTextView? {
      allViews.lazy.compactMap { $0 as? NSTextView }.first
    }

    /// Gives the editor the keyboard, as a click on it does.
    func focusEditor() {
      if let textView { _ = window.makeFirstResponder(textView) }
      settle(0.05)
    }

    /// Every control in reading order, on the current state of the view.
    private var freshControls: [CGRect] {
      controlFrames { view in
        (view as? ComposerActionButton)?.isEnabled == true
          || (view as? ComposerEditorButtonView)?.isEnabled == true
          || (view as? MacDecisionButton)?.isEnabled == true
          || (view as? MacApprovalSummaryButton)?.isEnabled == true
          || ((view as? MacPressButton)?.accessibilityIdentifier().hasPrefix("draft-attachment-")
            == true)
      }
    }

    /// The buttons and fields in reading order, without the borderless menus. A disabled plain
    /// button has no proxy, so it isn't listed.
    var buttons: [CGRect] {
      let menus = menus
      return freshControls.filter { control in
        !menus.contains { $0.intersects(control) }
      }
    }

    /// The borderless menus in reading order. Open them with `menu(at:)`, never a plain click:
    /// nothing else ends a menu's tracking loop.
    var menus: [CGRect] {
      let root = activeWindow.contentView
      return allViews.filter {
        !$0.isHiddenOrHasHiddenAncestor
          && ($0 is NSPopUpButton
            || (($0 as? NSButton)?.isEnabled == true && $0.accessibilityRole() == .popUpButton))
      }.map { $0.convert($0.bounds, to: root) }
        .sorted { first, second in
          abs(first.midY - second.midY) > 8 ? first.midY < second.midY : first.minX < second.minX
        }
    }

    /// The row under the pill, in reading order: its chips are plain menus, so a disabled chip
    /// isn't listed. Open them with `chip(_:)`, never a plain click.
    var chips: [CGRect] {
      guard let editor = textView?.enclosingScrollView else { return [] }
      let bottom = editor.convert(editor.bounds, to: activeWindow.contentView).maxY
      let appKitMenus = menus.filter { menu in !freshControls.contains { $0.intersects(menu) } }
      return (freshControls + appKitMenus).filter { $0.minY > bottom + 6 }
        .sorted { $0.minX < $1.minX }
    }

    /// Opens a chip by its position in `chips`, and returns the menu closed.
    func chip(_ index: Int) throws -> NSMenu {
      let frames = chips
      guard frames.indices.contains(index) else {
        throw OffscreenWindowError.notFound("chip \(index) of \(frames.count)")
      }
      // After a menu closes, the first click on a different plain menu opens nothing, however long
      // the wait. The next click works. A VM flow checks whether a real click does the same.
      if let menu = try? openMenu(clickPoint(frames[index])) { return menu }
      return try openMenu(clickPoint(frames[index]))
    }

    /// The editable text fields in reading order.
    var fields: [NSTextField] {
      let root = activeWindow.contentView
      return allViews.compactMap { $0 as? NSTextField }.filter(\.isEditable).sorted {
        $0.convert($0.bounds, to: root).minY < $1.convert($1.bounds, to: root).minY
      }
    }

    /// Gives a field the keyboard, as a click on it does, and types into it.
    func type(_ text: String, intoField index: Int) throws {
      let found = fields
      guard found.indices.contains(index) else {
        throw OffscreenWindowError.notFound("field \(index) of \(found.count)")
      }
      _ = activeWindow.makeFirstResponder(found[index])
      settle(0.05)
      try type(text)
    }

    /// Lets `Task`s a view started run: they queue on the main actor, which a test holds until it
    /// suspends, so `settle` alone doesn't reach them.
    func drainTasks() async {
      await settleTasks(limit: .milliseconds(150))
    }

    /// Clicks a button counting back from the last, as a sheet's own buttons come last.
    func tapButton(fromEnd offset: Int) throws {
      let frames = buttons
      guard frames.count > offset else {
        throw OffscreenWindowError.notFound("button \(offset) from the end of \(frames.count)")
      }
      try click(clickPoint(frames[frames.count - 1 - offset]))
    }

    /// Clicks a button by its position in `buttons`.
    func tapButton(_ index: Int) throws {
      let frames = buttons
      guard frames.indices.contains(index) else {
        throw OffscreenWindowError.notFound("button \(index) of \(frames.count)")
      }
      try click(clickPoint(frames[index]))
    }

    /// Scrolls the longest scroll view to its end, as a user would to reach a form's last row.
    func scrollToEnd() {
      let scrollViews = allViews.compactMap { $0 as? NSScrollView }
      guard let scrollView = scrollViews.max(by: { contentHeight($0) < contentHeight($1) }) else {
        return
      }
      let clip = scrollView.contentView
      clip.scroll(to: NSPoint(x: 0, y: max(0, contentHeight(scrollView) - clip.bounds.height)))
      scrollView.reflectScrolledClipView(clip)
      settle(0.1)
    }

    private func contentHeight(_ scrollView: NSScrollView) -> CGFloat {
      scrollView.documentView?.frame.height ?? 0
    }

    /// Clicks each listed button, for a screen where none should do anything.
    func clickEveryButton() throws {
      for frame in buttons { try click(clickPoint(frame)) }
    }

    /// Avoid a seam between two adjacent lines of text.
    func clickPoint(_ frame: CGRect) -> CGPoint {
      CGPoint(x: frame.midX, y: frame.midY + 0.5)
    }

    /// Opens a `Menu` by its position in `menus`, and returns it closed.
    func menu(at index: Int) throws -> NSMenu {
      let frames = menus
      guard frames.indices.contains(index) else {
        throw OffscreenWindowError.notFound("menu \(index) of \(frames.count)")
      }
      return try openMenu(clickPoint(frames[index]))
    }

    /// Runs a key equivalent as the app's main menu pass does before any view sees the key.
    func pressShortcut(
      keyCode: UInt16, characters: String, modifiers: NSEvent.ModifierFlags
    ) throws -> Bool {
      let event = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: modifiers,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, characters: characters, charactersIgnoringModifiers: characters,
        isARepeat: false, keyCode: keyCode)
      guard let event else { throw OffscreenWindowError.eventUnavailable }
      let handled = window.performKeyEquivalent(with: event)
      settle(0.05)
      return handled
    }

    func pressReturn(_ modifiers: NSEvent.ModifierFlags = []) throws {
      try press(keyCode: ComposerKey.returnKey, characters: "\r", modifiers: modifiers)
    }

    func pressTab(_ modifiers: NSEvent.ModifierFlags = []) throws {
      try press(keyCode: ComposerKey.tab, characters: "\t", modifiers: modifiers)
    }

    /// Shift-Tab as a keyboard sends it: the backtab character.
    func pressShiftTab() throws {
      try press(keyCode: ComposerKey.tab, characters: "\u{19}", modifiers: .shift)
    }

    func pressEscape() throws {
      try press(keyCode: ComposerKey.escape, characters: "\u{1B}")
    }

    func pressUp(_ modifiers: NSEvent.ModifierFlags = []) throws {
      try press(
        keyCode: ComposerKey.upArrow, characters: "\u{F700}", modifiers: modifiers.union(.function))
    }

    func pressDown(_ modifiers: NSEvent.ModifierFlags = []) throws {
      try press(
        keyCode: ComposerKey.downArrow, characters: "\u{F701}",
        modifiers: modifiers.union(.function))
    }
  }

  /// One menu's item titles at every depth, in order, with `>` before a submenu's items.
  @MainActor
  func menuTitles(_ menu: NSMenu) -> [String] {
    menu.items.flatMap { item -> [String] in
      guard let submenu = item.submenu else { return item.isSeparatorItem ? [] : [item.title] }
      return (item.title.isEmpty ? [] : [item.title]) + menuTitles(submenu)
    }
  }
#endif
