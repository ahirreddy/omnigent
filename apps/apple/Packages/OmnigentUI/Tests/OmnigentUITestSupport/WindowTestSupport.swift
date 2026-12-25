import Foundation
import Observation
import OmnigentPlatform

@testable import OmnigentUIComponents

@MainActor final class ActionLog {
  private(set) var entries: [String] = []
  func record(_ entry: String) { entries.append(entry) }
  func add(_ entry: String) { entries.append(entry) }
  func clear() { entries.removeAll() }
  func take() -> [String] {
    defer { entries.removeAll() }
    return entries
  }
  func tap(_ name: String) -> @MainActor () -> Void { { [self] in entries.append(name) } }
  func tap<Value>(_ name: String) -> @MainActor (Value) -> Void {
    { [self] in entries.append("\(name) \($0)") }
  }
}
typealias HostLog = ActionLog

@MainActor @Observable final class EditedValue<Value> {
  var value: Value
  init(_ value: Value) { self.value = value }
  var binding: NativeValue<Value> { .init(get: { self.value }, set: { self.value = $0 }) }
}

@MainActor final class AsyncGate {
  private var waiters: [CheckedContinuation<Void, Never>] = []
  private var isOpen = false
  func wait() async { if !isOpen { await withCheckedContinuation { waiters.append($0) } } }
  func open() {
    isOpen = true
    for waiter in waiters { waiter.resume() }
    waiters = []
  }
}

#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  @MainActor final class ObservedSlot: NativeSlot {
    private let observation = NativeObservation()
    init<Input>(
      _ read: @escaping @MainActor () -> Input,
      apply: @escaping @MainActor (Input, ObservedSlot) -> Void
    ) {
      super.init(frame: .zero)
      observation.start(read) { [weak self] input in if let self { apply(input, self) } }
    }
    init(observe: @escaping @MainActor (ObservedSlot) -> Void) {
      super.init(frame: .zero)
      observation.observe { [weak self] in if let self { observe(self) } }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    func mount(make: () -> NSView, update: (NSView) -> Void) {
      if let content { update(content) } else { content = make() }
    }
  }

  @MainActor final class ViewSlot: NativeSlot {
    init(_ view: NSView) {
      super.init(frame: .zero)
      content = view
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    func show(_ view: NSView, on screen: OffscreenWindow<NSView>) {
      content = view
      screen.settle()
    }
    func showAsync(_ view: NSView, on screen: OffscreenWindow<NSView>) async {
      content = view
      await screen.settleTasks()
    }
  }

  @MainActor final class LiveSlot<State>: NativeSlot {
    let state: EditedValue<State>
    private let observation = NativeObservation()
    init(_ initial: State, build: @escaping @MainActor (State, NativeViewContext) -> NSView) {
      let holder = EditedValue(initial)
      state = holder
      super.init(frame: .zero)
      let ctx = NativeViewContext(view: self)
      observation.observe { [weak self] in if let self { self.content = build(holder.value, ctx) } }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    func show(_ next: State, on screen: OffscreenWindow<NSView>) {
      state.value = next
      screen.settle()
    }
    func showAsync(_ next: State, on screen: OffscreenWindow<NSView>) async {
      state.value = next
      await screen.settleTasks()
    }
  }

  extension CGRect { var center: CGPoint { CGPoint(x: midX, y: midY) } }

  extension NSMenu {
    var titles: [String] { items.filter { !$0.isSeparatorItem }.map(\.title) }
    func item(named title: String) -> NSMenuItem? {
      for item in items {
        if item.title == title { return item }
        if let found = item.submenu?.item(named: title) { return found }
      }
      return nil
    }
  }

  extension NSScrollView {
    func scrollTo(_ point: CGPoint) {
      contentView.scroll(to: point)
      reflectScrolledClipView(contentView)
    }
  }

  extension NSView {
    func firstSubview<View: NSView>(_ type: View.Type) throws -> View {
      try #require(subviews.compactMap { $0 as? View }.first)
    }
    func hoveredByPointer(_ inside: Bool, at point: CGPoint? = nil) throws {
      let area = try #require(trackingAreas.first { $0.options.contains(.mouseEnteredAndExited) })
      let (window, center) = (try #require(unsafe self.window), point ?? bounds.center)
      #expect(area.owner === self && (point == nil || area.rect.contains(center)))
      let event = try #require(
        unsafe NSEvent.enterExitEvent(
          with: inside ? .mouseEntered : .mouseExited, location: convert(center, to: nil),
          modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
          windowNumber: window.windowNumber, context: nil, eventNumber: 1, trackingNumber: 0,
          userData: nil))
      if inside { mouseEntered(with: event) } else { mouseExited(with: event) }
    }
  }

  @MainActor func menuTitles(_ menu: NSMenu) -> [String] {
    menu.items.flatMap { item -> [String] in
      guard let sub = item.submenu else { return item.isSeparatorItem ? [] : [item.title] }
      return (item.title.isEmpty ? [] : [item.title]) + menuTitles(sub)
    }
  }
  @MainActor func copiedText() -> String? { SystemSideEffects.pasteboard.string(forType: .string) }
  @MainActor private func axAttr(_ name: String, of element: NSObject) -> Any? {
    element.responds(to: NSSelectorFromString(name)) ? element.value(forKey: name) : nil
  }
  @MainActor private func axWalk(
    roots: [Any], includeLegacy: Bool = false, visit: (NSObject) -> Bool
  ) {
    var (pending, seen) = (roots, Set<ObjectIdentifier>())
    let legacy = NSSelectorFromString("accessibilityAttributeValue:")
    while let next = pending.popLast() {
      guard let obj = next as? NSObject, seen.insert(ObjectIdentifier(obj)).inserted else {
        continue
      }
      if visit(obj) { return }
      if let kids = axAttr("accessibilityChildren", of: obj) as? [Any] {
        pending.append(contentsOf: kids)
      } else if includeLegacy && obj.responds(to: legacy),
        let kids = unsafe obj.perform(legacy, with: "AXChildren")?.takeUnretainedValue() as? [Any]
      {
        pending.append(contentsOf: kids)
      }
    }
  }

  enum ComposerKey { static let (tab, returnKey, escape): (UInt16, UInt16, UInt16) = (48, 36, 53) }

  extension OffscreenWindow {
    func views<View: NSView>(_ type: View.Type) -> [View] { allViews.compactMap { $0 as? View } }
    func first<View: NSView>(_ type: View.Type) throws -> View { try #require(views(type).first) }
    func view<View: NSView>(
      _ type: View.Type, id identifier: String, visibleOnly: Bool = false
    ) throws -> View {
      try #require(
        views(type).first {
          $0.accessibilityIdentifier() == identifier
            && (!visibleOnly || !$0.isHiddenOrHasHiddenAncestor)
        }, "missing \(type) '\(identifier)'")
    }
    func button(_ identifier: String, visibleOnly: Bool = false) throws -> NSButton {
      try view(NSButton.self, id: identifier, visibleOnly: visibleOnly)
    }
    func clickButton(id identifier: String, visibleOnly: Bool = false) throws {
      try click(try button(identifier, visibleOnly: visibleOnly))
    }
    private var slotView: ViewSlot {
      guard let slot = host.subviews.first as? ViewSlot else {
        preconditionFailure("show requires withSlot")
      }
      return slot
    }
    func show(_ view: NSView) {
      slotView.content = view
      settle()
    }
    func showAsync(_ view: NSView) async {
      slotView.content = view
      await settleTasks()
    }
    func waitSheet(_ open: Bool = true) -> Bool {
      MainLoop.settle(until: { (self.window.attachedSheet != nil) == open })
    }
    func expectShows(
      _ expected: String..., hidden: [String] = [],
      sourceLocation: SourceLocation = #_sourceLocation
    ) throws { try expectShows(all: expected, hidden: hidden, sourceLocation: sourceLocation) }
    func expectShows(
      all expected: [String], hidden: [String] = [],
      sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
      let shown = try shownText()
      for text in expected {
        #expect(
          shown.contains { $0.contains(text) }, "expected '\(text)'", sourceLocation: sourceLocation
        )
      }
      for text in hidden {
        #expect(
          !shown.contains { $0.contains(text) }, "unexpected '\(text)'",
          sourceLocation: sourceLocation)
      }
    }
    func send(_ event: NSEvent, to targetWindow: NSWindow? = nil) {
      nonisolated(unsafe) let sent = event
      let target = targetWindow ?? activeWindow
      CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue) {
        MainActor.assumeIsolated { target.sendEvent(unsafe sent) }
        CFRunLoopStop(CFRunLoopGetMain())
      }
      _ = CFRunLoopRunInMode(.defaultMode, .greatestFiniteMagnitude, false)
    }
    func mouseEvent(
      _ type: NSEvent.EventType, location: CGPoint, delay: TimeInterval = 0,
      window target: NSWindow? = nil, count: Int = 1, pressure: Float = 1
    ) throws -> NSEvent {
      try #require(
        NSEvent.mouseEvent(
          with: type, location: location, modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime + delay,
          windowNumber: (target ?? window).windowNumber, context: nil, eventNumber: 1,
          clickCount: count, pressure: pressure))
    }
    func sendMouse(_ type: NSEvent.EventType, _ point: CGPoint) throws {
      send(try mouseEvent(type, location: host.convert(point, to: nil)), to: window)
      settle(0.02)
    }
    func liveScroll(_ scrollView: NSScrollView, began: Bool) {
      NotificationCenter.default.post(
        name: began
          ? NSScrollView.willStartLiveScrollNotification
          : NSScrollView.didEndLiveScrollNotification, object: scrollView)
      settle(0.03)
    }
    var popoverWindow: NSWindow? {
      NSApp.windows.first {
        $0.isVisible && String(describing: Swift.type(of: $0)).contains("Popover")
          && $0.parent == window
      }
    }
    var popoverViews: [NSView] {
      guard let root = popoverWindow?.contentView else { return [] }
      var (found, pending): ([NSView], [NSView]) = ([], [root])
      while let view = pending.popLast() {
        found.append(view)
        pending.append(contentsOf: view.subviews.reversed())
      }
      return found
    }
    func clickInPopover(at location: CGPoint) throws {
      let popover = try #require(popoverWindow, "popover")
      popover.makeKey()
      press(
        try mouseEvent(.leftMouseDown, location: location, window: popover),
        releasedBy: try mouseEvent(.leftMouseUp, location: location, delay: 0.03, window: popover),
        in: popover
      ) { false }
      NSApp.discardEvents(matching: .leftMouseUp, before: nil)
      settle(0.2)
    }
    func clickInPopover(_ view: NSView) throws {
      try clickInPopover(at: view.convert(view.bounds, to: nil).center)
    }
    func drop(_ text: String, at point: CGPoint) async throws {
      let root = activeWindow.contentView ?? host
      let dest = try #require(
        allViews.last {
          !$0.registeredDraggedTypes.isEmpty && $0.convert($0.bounds, to: root).contains(point)
        }, "a drop destination")
      let info = DraggingInfoStub(
        window: window, location: root.convert(point, to: nil), string: text)
      _ = dest.draggingEntered(info)
      settle(0.02)
      if !(dest is MacSidebarProjectCell || dest is MacSidebarSessionCell
        || dest is MacSidebarHeadingCell)
      {
        _ = dest.draggingUpdated(info)
      }
      settle(0.02)
      _ = dest.prepareForDragOperation(info)
      _ = dest.performDragOperation(info)
      try await letTasksRun(passes: 12)
      dest.concludeDragOperation(info)
      try await letTasksRun()
    }
    func withAccessibilityTree<Result>(_ body: () throws -> Result) throws -> Result {
      let setter = NSSelectorFromString("accessibilitySetValue:forAttribute:")
      _ = unsafe NSApp.perform(setter, with: true, with: "AXEnhancedUserInterface")
      defer { _ = unsafe NSApp.perform(setter, with: false, with: "AXEnhancedUserInterface") }
      settle(0.2)
      return try body()
    }
    private func findAX(_ id: String, roots: [Any], includeLegacy: Bool) throws -> NSObject {
      var found: NSObject?
      axWalk(roots: roots, includeLegacy: includeLegacy) { obj in
        guard axAttr("accessibilityIdentifier", of: obj) as? String == id else { return false }
        found = obj
        return true
      }
      return try #require(found, "\(id)")
    }
    func accessibilityElement(_ id: String) throws -> NSObject {
      try findAX(id, roots: [activeWindow.contentView ?? host], includeLegacy: true)
    }
    private func axFrame(of element: NSObject, in container: NSView, window: NSWindow) throws
      -> CGRect
    {
      container.convert(
        window.convertFromScreen(
          try #require((axAttr("accessibilityFrame", of: element) as? NSValue)?.rectValue)),
        from: nil)
    }
    func accessibilityFrame(_ id: String) throws -> CGRect {
      try axFrame(
        of: try accessibilityElement(id), in: activeWindow.contentView ?? host, window: activeWindow
      )
    }
    func clickElement(_ id: String) throws {
      try click(try withAccessibilityTree { try accessibilityFrame(id) }.center)
    }
    func listElementFrame(_ id: String) throws -> CGRect {
      try axFrame(
        of: try findAX(
          id, roots: allViews.filter { !$0.isHiddenOrHasHiddenAncestor }, includeLegacy: false),
        in: host, window: window)
    }
    func clickListElement(_ id: String) throws {
      try click(try withAccessibilityTree { try listElementFrame(id) }.center)
    }
    func eventually(_ condition: @MainActor () throws -> Bool) async throws -> Bool {
      try await waitUntil(timeout: .seconds(10), condition)
    }
    func letTasksRun(passes: Int = 4) async throws {
      await settleTasks(limit: .milliseconds(20 * passes + 10))
    }
    func drainTasks() async { await settleTasks(limit: .milliseconds(150)) }
    var textView: NSTextView? { allViews.lazy.compactMap { $0 as? NSTextView }.first }
    var list: NSTableView? { allViews.lazy.compactMap { $0 as? NSTableView }.first }
    var switches: [NSControl] { views(NSSwitch.self) }
    var popUps: [NSPopUpButton] { views(NSPopUpButton.self) }
    var secureFields: [NSSecureTextField] { views(NSSecureTextField.self) }
    var searchFields: [NSSearchField] { views(NSSearchField.self) }
    var segmentedControls: [NSSegmentedControl] { views(NSSegmentedControl.self) }
    var textFields: [NSTextField] {
      views(NSTextField.self).filter {
        $0.isEditable && !($0 is NSSecureTextField || $0 is NSSearchField)
      }
    }
    var firstTextField: NSTextField? {
      allViews.lazy.compactMap { $0 as? NSTextField }.first { $0.isEditable }
    }
    func firstSwitch() throws -> NSControl { try #require(switches.first) }
    func firstPopUp() throws -> NSPopUpButton { try #require(popUps.first) }
    func firstField() throws -> NSTextField { try #require(textFields.first) }
    func firstSecure() throws -> NSSecureTextField { try #require(secureFields.first) }
    func firstSearch() throws -> NSSearchField { try #require(searchFields.first) }
    func fill(_ placeholder: String, _ text: String) throws {
      try replaceText(
        in: try #require(textFields.first { $0.placeholderString == placeholder }), with: text)
    }
    func fillField(_ text: String) throws { try replaceText(in: try firstField(), with: text) }
    var fields: [NSTextField] {
      let root = activeWindow.contentView
      return views(NSTextField.self).filter(\.isEditable).sorted {
        $0.convert($0.bounds, to: root).minY < $1.convert($1.bounds, to: root).minY
      }
    }
    func focusEditor() {
      if let textView { _ = window.makeFirstResponder(textView) }
      settle(0.05)
    }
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
    var menus: [CGRect] {
      let root = activeWindow.contentView
      return allViews.filter {
        !$0.isHiddenOrHasHiddenAncestor
          && ($0 is NSPopUpButton
            || (($0 as? NSButton)?.isEnabled == true && $0.accessibilityRole() == .popUpButton))
      }.map { $0.convert($0.bounds, to: root) }.sorted {
        abs($0.midY - $1.midY) > 8 ? $0.midY < $1.midY : $0.minX < $1.minX
      }
    }
    var buttons: [CGRect] {
      let current = menus
      return freshControls.filter { control in !current.contains { $0.intersects(control) } }
    }
    var chips: [CGRect] {
      guard let editor = textView?.enclosingScrollView else { return [] }
      let bottom = editor.convert(editor.bounds, to: activeWindow.contentView).maxY
      let appKit = menus.filter { menu in !freshControls.contains { $0.intersects(menu) } }
      return (freshControls + appKit).filter { $0.minY > bottom + 6 }.sorted { $0.minX < $1.minX }
    }
    var buttonFrames: [CGRect] { buttonFrames(including: { _ in false }) }
    func buttonFrames(including matches: (NSView) -> Bool) -> [CGRect] {
      let root = activeWindow.contentView
      let excluded =
        (switches + textFields + secureFields + searchFields + popUps + segmentedControls
        + allViews.filter { $0 is NSStepper || $0 is NSDatePicker }
        + views(NSButton.self).filter { !$0.isEnabled }).map { $0.convert($0.bounds, to: root) }
      return controlFrames(including: matches).filter { frame in
        !excluded.contains { $0.contains(frame.center) }
      }
    }
    func clickPoint(_ frame: CGRect) -> CGPoint { CGPoint(x: frame.midX, y: frame.midY + 0.5) }
    private func frame(at index: Int, in frames: [CGRect], label: String) throws -> CGRect {
      try #require(frames.indices.contains(index) ? frames[index] : nil, "\(label) \(index)")
    }
    func clickButton(at index: Int) throws {
      try click(try frame(at: index, in: buttonFrames, label: "button").center)
    }
    func tapButton(_ index: Int) throws {
      try click(clickPoint(try frame(at: index, in: buttons, label: "button")))
    }
    func tapButton(fromEnd offset: Int) throws {
      let frames = buttons
      try click(clickPoint(try frame(at: frames.count - 1 - offset, in: frames, label: "button")))
    }
    func menu(at index: Int) throws -> NSMenu {
      try openMenu(clickPoint(try frame(at: index, in: menus, label: "menu")))
    }
    func openMenu(_ popUp: NSView) throws -> NSMenu {
      try openMenu(popUp.convert(popUp.bounds, to: activeWindow.contentView).center)
    }
    func openMenu(control index: Int) throws -> NSMenu {
      try openMenu(try frame(at: index, in: controlFrames, label: "control").center)
    }
    func choose(_ title: String, inPopUp popUp: NSView) throws {
      try choose(title, in: try openMenu(popUp))
    }
    func choose(_ title: String, inPopUpTitled current: String) throws {
      try choose(
        title, inPopUp: try #require(popUps.first { $0.title == current }, "no picker \(current)"))
    }
    func titles(inPopUp popUp: NSView) throws -> [String] { try openMenu(popUp).items.map(\.title) }
    func typeIntoField(_ text: String) throws {
      try click(try #require(firstTextField))
      try type(text)
    }
    func type(_ text: String, intoField index: Int) throws {
      let found = fields
      try #require(found.indices.contains(index), "field \(index)")
      _ = activeWindow.makeFirstResponder(found[index])
      settle(0.05)
      try type(text)
    }
    func replaceText(in field: NSTextField, with text: String) throws {
      try click(field)
      field.currentEditor()?.selectAll(nil)
      if text.isEmpty { try press(keyCode: 51, characters: "\u{7F}") } else { try type(text) }
      settle(0.02)
    }
    func step(_ picker: NSDatePicker, element: Int = 0, upward: Bool) throws {
      let frame = picker.convert(picker.bounds, to: activeWindow.contentView)
      try click(CGPoint(x: frame.minX + 8, y: frame.midY))
      for _ in 0..<element { try press(keyCode: 124, characters: "\u{F703}") }
      try press(keyCode: upward ? 126 : 125, characters: upward ? "\u{F700}" : "\u{F701}")
      settle()
    }
    func set(_ control: NSControl, isOn: Bool) throws {
      let frame = control.convert(control.bounds, to: activeWindow.contentView)
      try click(CGPoint(x: isOn ? frame.maxX - 6 : frame.minX + 6, y: frame.midY))
    }
    func click(segment index: Int, of control: NSSegmentedControl) throws {
      let frame = control.convert(control.bounds, to: activeWindow.contentView)
      try click(
        CGPoint(
          x: frame.minX + frame.width / CGFloat(control.segmentCount) * (CGFloat(index) + 0.5),
          y: frame.midY))
    }
    func scrollToEnd() {
      guard
        let scroll = views(NSScrollView.self).max(by: {
          ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0)
        })
      else { return }
      let maxY = max(0, (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height)
      scroll.scrollTo(NSPoint(x: 0, y: maxY))
      settle(0.1)
    }
    func pressShortcut(
      keyCode: UInt16, characters: String, modifiers: NSEvent.ModifierFlags
    ) throws -> Bool {
      let event = try #require(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: modifiers,
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, characters: characters, charactersIgnoringModifiers: characters,
          isARepeat: false, keyCode: keyCode))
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
    func pressEscape() throws { try press(keyCode: ComposerKey.escape, characters: "\u{1B}") }
    func pressUp(_ modifiers: NSEvent.ModifierFlags = []) throws {
      try press(keyCode: 126, characters: "\u{F700}", modifiers: modifiers.union(.function))
    }
    func pressDown(_ modifiers: NSEvent.ModifierFlags = []) throws {
      try press(keyCode: 125, characters: "\u{F701}", modifiers: modifiers.union(.function))
    }
    func center(ofRow row: Int) throws -> CGPoint {
      let table = try #require(list)
      return table.convert(table.rect(ofRow: row), to: activeWindow.contentView).center
    }
    func selectRow(_ row: Int) throws {
      try #require(list).selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
      settle()
    }
    func menu(ofRow row: Int) throws -> NSMenu? { try contextMenu(at: try center(ofRow: row)) }
    func rowMenu(_ row: Int) throws -> NSMenu { try #require(try menu(ofRow: row)) }
    func hoverTab(_ id: String) throws {
      try #require(drawnViews.compactMap { $0 as? MacTabStripButton }.first { $0.tabID == id })
        .hoveredByPointer(true)
      settle()
    }
    func tabButton(_ id: String) throws -> NSButton {
      try #require(
        drawnViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == id && !$0.isHiddenOrHasHiddenAncestor
        }, "missing tab button '\(id)'")
    }
    var tabControlFrames: [CGRect] {
      drawnViews.compactMap { view -> CGRect? in
        guard let button = view as? NSButton, !button.isHiddenOrHasHiddenAncestor else {
          return nil
        }
        let id = button.accessibilityIdentifier()
        guard
          ["tab-new", "tab-overview", "tab-toggle-split", "arrange-panes"].contains(id)
            || id.hasPrefix("tab-close-") || id.hasPrefix("tab-view-mode-")
        else { return nil }
        let visible = button.bounds.intersection(button.visibleRect)
        return visible.isEmpty ? nil : button.convert(visible, to: host)
      }.sorted { $0.midX < $1.midX }
    }
    func clickTabControl(at index: Int) throws {
      try click(try frame(at: index, in: tabControlFrames, label: "tab control").center)
    }
    func firstContextMenu(step: CGFloat = 12) throws -> NSMenu? {
      for row in stride(from: step / 2, to: host.bounds.height, by: step) {
        for col in stride(from: step / 2, to: host.bounds.width, by: step) {
          if let menu = try contextMenu(at: CGPoint(x: col, y: row)) { return menu }
        }
      }
      return nil
    }
  }

  @MainActor final class DraggingInfoStub: NSObject, NSDraggingInfo {
    let draggingDestinationWindow: NSWindow?
    let draggingLocation: NSPoint
    let draggingPasteboard: NSPasteboard
    var draggingSourceOperationMask: NSDragOperation { .every }
    var draggedImageLocation: NSPoint { draggingLocation }
    var (draggedImage, draggingSource): (NSImage?, Any?) = (nil, nil)
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .none
    var (animatesToDestination, numberOfValidItemsForDrop) = (false, 1)
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    init(window: NSWindow?, location: NSPoint, string: String) {
      (draggingDestinationWindow, draggingLocation) = (window, location)
      draggingPasteboard = NSPasteboard(name: .init("DraggingInfoStub-\(UUID())"))
      draggingPasteboard.clearContents()
      draggingPasteboard.setString(string, forType: .string)
    }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func enumerateDraggingItems(
      options enumOpts: NSDraggingItemEnumerationOptions, for view: NSView?,
      classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any],
      using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}
    func resetSpringLoading() {}
  }

  @MainActor enum MessageTextFixture {
    static let ramp = TypeRamp(body: TypeRamp.defaultBody)
    static var style: MessageTextStyle {
      MessageTextStyle(environment: NativeViewContext(), code: MessageCodeFont())
    }
    static func document(_ markdown: String) -> MessageTextDocument {
      var builder = MessageTextBuilder(palette: MessageTextPalette(style))
      return builder.document(MarkdownParser.parse(markdown))
    }
    static func offset(of word: String, in text: NSAttributedString, after: String? = nil) -> Int {
      let str = text.string
      let start = after.flatMap { str.range(of: $0)?.upperBound } ?? str.startIndex
      return str.range(of: word, range: start..<str.endIndex).map {
        str.utf16.distance(from: str.startIndex, to: $0.lowerBound)
      } ?? -1
    }
    static func value<Value>(
      _ key: NSAttributedString.Key, at offset: Int, in text: NSAttributedString, as _: Value.Type
    ) -> Value? {
      offset >= 0 && offset < text.length
        ? unsafe text.attribute(key, at: offset, effectiveRange: nil) as? Value : nil
    }
    static func value<Value>(
      _ key: NSAttributedString.Key, at word: String, in text: NSAttributedString,
      as type: Value.Type
    ) -> Value? { value(key, at: offset(of: word, in: text), in: text, as: type) }
    static func font(at offset: Int, in text: NSAttributedString) -> NSFont? {
      value(.font, at: offset, in: text, as: NSFont.self)
    }
    static func font(at word: String, in text: NSAttributedString) -> NSFont? {
      font(at: offset(of: word, in: text), in: text)
    }
    static func paragraph(at offset: Int, in text: NSAttributedString) -> NSParagraphStyle? {
      value(.paragraphStyle, at: offset, in: text, as: NSParagraphStyle.self)
    }
    static func weight(of font: NSFont) -> CGFloat {
      ((font.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any])?[.weight]
        as? CGFloat) ?? 0
    }
    static func contentViews(in screen: OffscreenWindow<NSView>) -> [MessageTextContentView] {
      screen.views(MessageTextContentView.self)
        .sorted { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY }
    }
  }

  @MainActor @Observable final class ComposerScreenModel {
    var draft: String
    var state: ComposerViewState
    var focusRequest = 0
    init(draft: String = "", state: ComposerViewState) { (self.draft, self.state) = (draft, state) }
  }

  @MainActor enum DictationStub {
    static var (count, isAccepted) = (0, true)
    private static var isInstalled = false
    private typealias SendAction =
      @convention(c) (NSApplication, Selector, Selector, Any?, Any?) -> Bool
    nonisolated(unsafe) private static var originalSendAction: IMP?
    static func install() {
      guard !isInstalled else { return }
      isInstalled = true
      guard
        let method = unsafe class_getInstanceMethod(
          NSApplication.self, #selector(NSApplication.sendAction(_:to:from:)))
      else { preconditionFailure("NSApplication has no sendAction:to:from:") }
      unsafe originalSendAction = unsafe method_getImplementation(method)
      let replacement: SendAction = { app, name, action, target, sender in
        if action == NSSelectorFromString("startDictation:") {
          return MainActor.assumeIsolated {
            guard Self.isAccepted else { return false }
            Self.count += 1
            return true
          }
        }
        return unsafe unsafeBitCast(Self.originalSendAction, to: SendAction.self)(
          app, name, action, target, sender)
      }
      unsafe method_setImplementation(method, unsafeBitCast(replacement, to: IMP.self))
    }
  }

  @MainActor final class ComposerActionLog {
    var events: [String] = []
    var attachments: [ComposerAttachmentInput] = []
    var lastQueued: String?
    var prompts: [String] = []
    init() { DictationStub.install() }
    func take() -> [String] {
      defer { events.removeAll() }
      return events
    }
    private func rec(_ name: String) -> @MainActor () -> Void { { [self] in events.append(name) } }
    private func rec<Value>(_ name: String) -> @MainActor (Value) -> Void {
      { [self] in events.append("\(name):\($0)") }
    }
    var actions: ComposerActions {
      var extras = ComposerExtraActions(
        selectHost: { [self] in events.append("host:\($0.id)") }, connectHost: rec("connectHost"),
        selectApprovalMode: { [self] in events.append("mode:\($0.id)") },
        newSideChat: rec("sideChat"), setGoal: rec("goal"), togglePlan: rec("plan"),
        editQueued: { [self] in events.append("edit:\($0.id):\($1)") },
        sendQueuedNow: { [self] in events.append("sendNow:\($0.id)") },
        removeQueued: { [self] in events.append("remove:\($0.id)") },
        moveQueued: { [self] in events.append("move:\(Array($0)):\($1)") },
        recallPrevious: { [self] in
          events.append("recallPrevious")
          return prompts.last
        }, queueDraft: rec("queueDraft"), reconnect: rec("reconnect"),
        dismissCommandNotice: rec("dismissNotice"), createAgent: rec("createAgent"),
        importAgentBundle: rec("importBundle"))
      extras.indicators = ComposerIndicatorActions(
        openPullRequests: rec("pullRequests"), openSubagent: rec("subagent"),
        openGoal: rec("openGoal"))
      (extras.attachMention, extras.removeMention) = (rec("attachMention"), rec("removeMention"))
      extras.quotes = ComposerQuoteActions(
        remove: rec("removeQuote"), editLead: { [self] in events.append("lead:\($0):\($1)") })
      (extras.setSmartRouting, extras.restoreUnsent) = (rec("smartRouting"), rec("restoreUnsent"))
      return ComposerActions(
        send: rec("send"), interrupt: rec("stop"),
        addAttachments: { [self] in attachments.append(contentsOf: $0) },
        removeAttachment: { [self] in events.append("removeAttachment:\($0.id)") },
        retryAttachment: { [self] in events.append("retryAttachment:\($0.id)") },
        selectModel: { [self] in events.append("model:\($0 ?? "default")") },
        selectEffort: { [self] in events.append("effort:\($0 ?? "default")") },
        selectAgent: rec("agent"), acknowledgeUncertainDelivery: rec("acknowledge"),
        dismissDeliveryError: rec("dismissDelivery"), extras: extras)
    }
    var history: ComposerHistoryActions {
      ComposerHistoryActions(
        prompts: { [self] in prompts },
        takeLastQueued: { [self] in
          defer { lastQueued = nil }
          return lastQueued
        }, sendAllQueued: rec("sendAll"))
    }
  }

  @MainActor final class ComposerScreen: NativeSlot {
    private let changes = NativeObservation()
    init(
      model: ComposerScreenModel, actions: ComposerActions, owner: CommandReturnOwner? = nil,
      layout: ComposerLayoutStyle = .platformDefault, layoutWidth: LayoutWidth = .regular
    ) {
      super.init(frame: .zero)
      var ctx = NativeViewContext(view: self)
      (ctx.commandReturnOwner, ctx.composerLayoutStyle, ctx.layoutWidth) = (
        owner, layout, layoutWidth
      )
      let draft = NativeValue(get: { model.draft }, set: { model.draft = $0 })
      changes.start(
        {
          ComposerView(
            draft: draft, state: model.state, actions: actions, focusRequest: model.focusRequest)
        },
        deliver: { [weak self] src in
          guard let self else { return }
          if let content { src.update(content, in: ctx) } else { content = src.makeView(in: ctx) }
        })
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    override func arrange(in rect: CGRect) {
      guard let content else { return }
      let height = min(rect.height, content.contentSizeThatFits(width: rect.width).height)
      content.place(in: CGRect(x: 0, y: rect.maxY - height, width: rect.width, height: height))
    }
  }

  @MainActor func withComposer(
    _ model: ComposerScreenModel, _ actions: ComposerActions, owner: CommandReturnOwner? = nil,
    appearance: NSAppearance.Name = .darkAqua,
    _ body: (OffscreenWindow<NSView>) async throws -> Void
  ) async throws {
    try await withWindow(
      ComposerScreen(model: model, actions: actions, owner: owner), appearance: appearance,
      resetSideEffects: false
    ) { screen in
      screen.focusEditor()
      screen.settle()
      try await body(screen)
    }
  }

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
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
  }

  @MainActor func withWindow<Result>(
    _ view: NSView, width: CGFloat = 700, height: CGFloat = 600,
    appearance: NSAppearance.Name = .darkAqua, styleMask: NSWindow.StyleMask = [.borderless],
    resetSideEffects: Bool = true, _ body: (OffscreenWindow<NSView>) throws -> Result
  ) rethrows -> Result {
    if resetSideEffects { SystemSideEffects.reset() }
    let screen = OffscreenWindow(
      view, width: width, height: height, appearance: appearance, styleMask: styleMask)
    defer { screen.close() }
    return try body(screen)
  }
  @MainActor func withWindow<Result>(
    _ view: NSView, width: CGFloat = 700, height: CGFloat = 600,
    appearance: NSAppearance.Name = .darkAqua, styleMask: NSWindow.StyleMask = [.borderless],
    resetSideEffects: Bool = true, _ body: (OffscreenWindow<NSView>) async throws -> Result
  ) async rethrows -> Result {
    if resetSideEffects { SystemSideEffects.reset() }
    let screen = OffscreenWindow(
      view, width: width, height: height, appearance: appearance, styleMask: styleMask)
    defer { screen.close() }
    return try await body(screen)
  }
  @MainActor func withSlot<Result>(
    _ view: NSView = NSView(), width: CGFloat = 700, height: CGFloat = 600,
    appearance: NSAppearance.Name = .darkAqua, styleMask: NSWindow.StyleMask = [.borderless],
    resetSideEffects: Bool = true, _ body: (OffscreenWindow<NSView>) throws -> Result
  ) rethrows -> Result {
    try withWindow(
      ViewSlot(view), width: width, height: height, appearance: appearance, styleMask: styleMask,
      resetSideEffects: resetSideEffects, body)
  }
  @MainActor func withSlot<Result>(
    _ view: NSView = NSView(), width: CGFloat = 700, height: CGFloat = 600,
    appearance: NSAppearance.Name = .darkAqua, styleMask: NSWindow.StyleMask = [.borderless],
    resetSideEffects: Bool = true, _ body: (OffscreenWindow<NSView>) async throws -> Result
  ) async rethrows -> Result {
    try await withWindow(
      ViewSlot(view), width: width, height: height, appearance: appearance, styleMask: styleMask,
      resetSideEffects: resetSideEffects, body)
  }

  @MainActor func axInfo(under root: NSObject) -> [String: String] {
    var map: [String: String] = [:]
    axWalk(roots: [root]) { obj in
      if let id = axAttr("accessibilityIdentifier", of: obj) as? String {
        map[id] = axAttr("accessibilityLabel", of: obj) as? String ?? ""
      }
      return false
    }
    return map
  }

  @MainActor func settingsFormRoot<Pane: SettingsContent>(
    store: UserDefaults, scheme: InterfaceScheme? = nil, _ pane: Pane
  ) -> NSView {
    let root = NativeLayoutView(frame: .zero)
    var ctx = NativeViewContext(view: root)
    ctx.settingsDefaults = store
    if let scheme { ctx.colorScheme = scheme }
    root.addSubview(
      NativeScrollPane(content: NativeStack(insets: .init(20), views: [pane.makeView(in: ctx)])))
    return root
  }

  extension WorkspaceSlots {
    static var filled: WorkspaceSlots {
      WorkspaceSlots(
        files: NSTextField(labelWithString: "files slot"),
        changes: NSTextField(labelWithString: "changes slot"),
        search: NSTextField(labelWithString: "search slot"),
        agents: NSTextField(labelWithString: "agents slot"))
    }
  }

  struct UIStep {
    let apply: @MainActor (OffscreenWindow<NSView>) async throws -> Void
    static func show(_ view: NSView) -> Self { Self { $0.show(view) } }
    static func tap(_ indices: Int...) -> Self {
      Self { for idx in indices { try $0.tapButton(idx) } }
    }
    static func tapEnd(_ offset: Int) -> Self { Self { try $0.tapButton(fromEnd: offset) } }
    static func btn(_ indices: Int...) -> Self {
      Self { for idx in indices { try $0.clickButton(at: idx) } }
    }
    static func ctl(_ indices: Int...) -> Self {
      Self { for idx in indices { try $0.clickControl(at: idx) } }
    }
    static func hit(_ ids: String...) -> Self {
      Self { for id in ids { try $0.clickElement(id) } }
    }
    static func btnID(_ id: String, visibleOnly: Bool = false) -> Self {
      Self { try $0.clickButton(id: id, visibleOnly: visibleOnly) }
    }
    static func swi(_ indices: Int...) -> Self {
      Self { for idx in indices { try $0.click($0.switches[idx]) } }
    }
    static func pop(_ item: String, _ current: String) -> Self {
      Self { try $0.choose(item, inPopUpTitled: current) }
    }
    static func pick(_ item: String) -> Self {
      Self { try $0.choose(item, inPopUp: try $0.firstPopUp()) }
    }
    static func popLast(_ item: String) -> Self {
      Self { try $0.choose(item, inPopUp: try #require($0.popUps.last)) }
    }
    static func mnu(_ idx: Int, _ item: String) -> Self {
      Self { try $0.choose(item, in: try $0.menu(at: idx)) }
    }
    static func seg(_ idx: Int) -> Self {
      Self { try $0.click(segment: idx, of: try $0.first(NSSegmentedControl.self)) }
    }
    static func fld(_ text: String) -> Self { Self { try $0.fillField(text) } }
    static func fill(_ holder: String, _ text: String) -> Self {
      Self { try $0.fill(holder, text) }
    }
    static func typ(_ idx: Int, _ text: String) -> Self {
      Self { try $0.type(text, intoField: idx) }
    }
    static func rep(_ idx: Int, _ text: String) -> Self {
      Self { try $0.replaceText(in: $0.fields[idx], with: text) }
    }
    static func type(_ text: String) -> Self { Self { try $0.type(text) } }
    static func sec(_ text: String) -> Self {
      Self { try $0.replaceText(in: try $0.firstSecure(), with: text) }
    }
    static func has(_ texts: String..., loc: SourceLocation = #_sourceLocation) -> Self {
      Self { try $0.expectShows(all: texts, sourceLocation: loc) }
    }
    static func not(_ texts: String..., loc: SourceLocation = #_sourceLocation) -> Self {
      Self { try $0.expectShows(all: [], hidden: texts, sourceLocation: loc) }
    }
    static func see(
      _ shown: [String], hidden: [String], loc: SourceLocation = #_sourceLocation
    ) -> Self { Self { try $0.expectShows(all: shown, hidden: hidden, sourceLocation: loc) } }
    static func slp(_ sec: TimeInterval) -> Self { Self { $0.settle(sec) } }
    static func sht(_ open: Bool = true, loc: SourceLocation = #_sourceLocation) -> Self {
      Self { #expect($0.waitSheet(open), sourceLocation: loc) }
    }
    static func alr(_ ans: NSApplication.ModalResponse) -> Self {
      Self { _ in SystemSideEffects.answer(alert: ans) }
    }
    static func exp(
      _ cond: @autoclosure @escaping @MainActor () throws -> Bool,
      loc: SourceLocation = #_sourceLocation
    ) -> Self {
      Self { _ in
        let ok = try cond()
        #expect(ok, sourceLocation: loc)
      }
    }
    static func evn(
      _ cond: @escaping @MainActor (OffscreenWindow<NSView>) throws -> Bool,
      loc: SourceLocation = #_sourceLocation
    ) -> Self {
      Self { win in
        let ok = try await win.eventually { try cond(win) }
        #expect(ok, sourceLocation: loc)
      }
    }
    static func act(_ body: @escaping @MainActor (OffscreenWindow<NSView>) async throws -> Void)
      -> Self
    { Self(apply: body) }
    static let (
      ret, cmdRet, esc, down, wait, tasks, drain, tick, lastBtn, lastCtl, allBtns, allTaps, swiLast,
      endScroll
    ) = (
      Self { try $0.pressReturn() }, Self { try $0.pressReturn(.command) },
      Self { try $0.pressEscape() }, Self { try $0.pressDown() },
      Self { await $0.settleTasks() }, Self { try await $0.letTasksRun() },
      Self { await $0.drainTasks() }, Self { $0.settle() },
      Self { try $0.click(try #require($0.buttonFrames.last).center) },
      Self { try $0.click(try #require($0.controlFrames.last).center) },
      Self { for btn in $0.buttonFrames { try $0.click(btn.center) } },
      Self { for frame in $0.buttons { try $0.click($0.clickPoint(frame)) } },
      Self { try $0.click(try #require($0.switches.last)) }, Self { $0.scrollToEnd() }
    )
  }

  extension OffscreenWindow where Content == NSView {
    func drive(_ steps: UIStep...) async throws {
      for step in steps { try await step.apply(self) }
    }
  }
#endif
