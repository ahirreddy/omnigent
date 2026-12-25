import Foundation
import Observation
import OmnigentPlatform

@testable import OmnigentUIComponents

@MainActor final class ActionLog {
  var entries: [String] = []
  var last: String? { entries.last }
  func add(_ entry: String) { entries.append(entry) }
  func clear() { entries.removeAll() }
  func take() -> [String] { also({ entries.removeAll() }, entries) }
  func tap(_ name: String) -> @MainActor () -> Void { { [self] in entries.append(name) } }
  func tap<T>(_ name: String) -> @MainActor (T) -> Void { { [self] in add("\(name) \($0)") } }
  #if os(macOS)
    func got(_ want: [String], loc: Loc = #_sourceLocation) -> UIStep {
      .exp(self.take() == want, loc)
    }
    func none(loc: Loc = #_sourceLocation) -> UIStep { .exp(self.entries.isEmpty, loc) }
  #endif
}
typealias HostLog = ActionLog
@MainActor @Observable final class EditedValue<Value> {
  var value: Value
  init(_ value: Value) { self.value = value }
  var binding: NativeValue<Value> { .init(get: { self.value }, set: { self.value = $0 }) }
}
typealias Val<Value> = EditedValue<Value>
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

  typealias Win = OffscreenWindow<NSView>
  typealias Side = SystemSideEffects
  typealias Mod = NSEvent.ModifierFlags
  typealias ModalResp = NSApplication.ModalResponse
  typealias StepAct = @MainActor (Win) async throws -> Void
  @MainActor func lbl(_ text: String) -> NSTextField { NSTextField(labelWithString: text) }
  @MainActor func settled(_ cond: () throws -> Bool, timeout: TimeInterval = 10) rethrows -> Bool {
    try MainLoop.settle(until: cond, timeout: timeout)
  }
  @MainActor final class ObservedSlot: NativeSlot {
    private let obs = NativeObservation()
    init<Input>(
      _ read: @escaping @MainActor () -> Input,
      apply: @escaping @MainActor (Input, ObservedSlot) -> Void
    ) {
      super.init(frame: .zero)
      obs.start(read) { [weak self] inp in if let self { apply(inp, self) } }
    }
    init(observe: @escaping @MainActor (ObservedSlot) -> Void) {
      super.init(frame: .zero)
      obs.observe { [weak self] in if let self { observe(self) } }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    func mount(_ make: () -> NSView, _ update: (NSView) -> Void) {
      if let content { update(content) }
      if content == nil { content = make() }
    }
  }
  @MainActor final class ViewSlot: NativeSlot {
    init(_ view: NSView) {
      super.init(frame: .zero)
      content = view
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    func show(_ view: NSView, on scr: Win) { (content, _) = (view, scr.settle()) }
  }
  @MainActor final class LiveSlot<State>: NativeSlot {
    let state: Val<State>
    private let obs = NativeObservation()
    init(_ initial: State, build: @escaping @MainActor (State, Ctx) -> NSView) {
      let holder = Val(initial)
      state = holder
      super.init(frame: .zero)
      let env = Ctx(view: self)
      obs.observe { [weak self] in if let self { self.content = build(holder.value, env) } }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    func show(_ next: State, on scr: Win) { (state.value, _) = (next, scr.settle()) }
    func showAsync(_ next: State, on scr: Win) async {
      state.value = next
      await scr.settleTasks()
    }
  }
  extension CGRect { var center: CGPoint { pos(midX, midY) } }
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
    var scrollX: CGFloat { contentView.bounds.minX }
    var scrollY: CGFloat { contentView.bounds.minY }
    func scrollTo(_ pnt: CGPoint) {
      _ = (contentView.scroll(to: pnt), reflectScrolledClipView(contentView))
    }
  }
  extension NSView {
    func frameIn(_ dst: NSView? = nil) -> CGRect { convert(bounds, to: dst) }
    var isVis: Bool { !isHiddenOrHasHiddenAncestor }
    var axID: String { accessibilityIdentifier() }
    var axLbl: String? { accessibilityLabel() }
    var axVal: String? { accessibilityValue() as? String }
    func axPress() -> Bool { accessibilityPerformPress() }
    func subviewsOf<V: NSView>(_ type: V.Type) -> [V] { subviews.compactMap { $0 as? V } }
    func firstSubview<V: NSView>(_ type: V.Type) throws -> V { try req(subviewsOf(type).first) }
    func hoveredByPointer(_ inside: Bool, at point: CGPoint? = nil) throws {
      let area = try req(trackingAreas.first { $0.options.contains(.mouseEnteredAndExited) })
      let (win, center) = (try req(unsafe self.window), point ?? bounds.center)
      chk(area.owner === self, point == nil || area.rect.contains(center))
      let evt = try req(
        unsafe NSEvent.enterExitEvent(
          with: inside ? .mouseEntered : .mouseExited, location: convert(center, to: nil),
          modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
          windowNumber: win.windowNumber, context: nil, eventNumber: 1, trackingNumber: 0,
          userData: nil))
      inside ? mouseEntered(with: evt) : mouseExited(with: evt)
    }
  }
  @MainActor func menuTitles(_ menu: NSMenu) -> [String] {
    menu.items.flatMap { item -> [String] in
      guard let sub = item.submenu else { return item.isSeparatorItem ? [] : [item.title] }
      return (item.title.isEmpty ? [] : [item.title]) + menuTitles(sub)
    }
  }
  @MainActor func copiedText() -> String? { Side.pasteboard.string(forType: .string) }
  @MainActor private func axAttr(_ name: String, of elem: NSObject) -> Any? {
    elem.responds(to: NSSelectorFromString(name)) ? elem.value(forKey: name) : nil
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
    var sheet: NSWindow? { window.attachedSheet }
    var responder: NSResponder? { window.firstResponder }
    func resize(_ wid: CGFloat, _ hgt: CGFloat) { window.setContentSize(dim(wid, hgt)) }
    func focus(_ resp: NSResponder?) -> Bool { window.makeFirstResponder(resp) }
    func tap(_ view: NSView) async throws { _ = (try click(view), try await letTasksRun()) }
    func hasText(_ txt: String, exact: Bool = false) -> Bool {
      views(NSTextField.self).contains {
        $0.isVis && (exact ? $0.stringValue == txt : $0.stringValue.contains(txt))
      }
    }
    func views<V: NSView>(_ type: V.Type) -> [V] { allViews.compactMap { $0 as? V } }
    func first<V: NSView>(_ type: V.Type) throws -> V { try req(views(type).first) }
    func view<V: NSView>(_ type: V.Type, id: String, visibleOnly: Bool = false) throws -> V {
      try req(views(type).first { $0.axID == id && (!visibleOnly || $0.isVis) }, "missing \(id)")
    }
    func button(_ id: String, visibleOnly: Bool = false) throws -> NSButton {
      try view(NSButton.self, id: id, visibleOnly: visibleOnly)
    }
    func clickButton(id: String, visibleOnly: Bool = false) throws {
      try click(button(id, visibleOnly: visibleOnly))
    }
    fileprivate func clickVis(_ id: String) throws { try clickButton(id: id, visibleOnly: true) }
    private var slotView: ViewSlot {
      guard let slot = host.subviews.first as? ViewSlot else { preconditionFailure("withSlot") }
      return slot
    }
    func show(_ view: NSView) { (slotView.content, _) = (view, settle()) }
    func showAsync(_ view: NSView) async {
      slotView.content = view
      await settleTasks()
    }
    func waitSheet(_ open: Bool = true) -> Bool { settled { (self.sheet != nil) == open } }
    func expectShows(_ expected: String..., hidden: [String] = [], loc: Loc = #_sourceLocation)
      throws
    { try expectShows(all: expected, hidden: hidden, sourceLocation: loc) }
    func expectShows(
      all expected: [String], hidden: [String] = [], sourceLocation loc: Loc = #_sourceLocation
    ) throws {
      let shown = try shownText()
      for txt in expected {
        #expect(shown.contains { $0.contains(txt) }, "missing '\(txt)'", sourceLocation: loc)
      }
      for txt in hidden {
        #expect(!shown.contains { $0.contains(txt) }, "unexpected '\(txt)'", sourceLocation: loc)
      }
    }
    func rowIndex(containing text: String) throws -> Int {
      let tbl = try req(list)
      return try req(
        (0..<tbl.numberOfRows).first { row in
          try tbl.rowView(atRow: row, makeIfNecessary: false).map {
            try shownText(under: $0).contains(text)
          } ?? false
        })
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
      try req(
        NSEvent.mouseEvent(
          with: type, location: location, modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime + delay,
          windowNumber: (target ?? window).windowNumber, context: nil, eventNumber: 1,
          clickCount: count, pressure: pressure))
    }
    func sendMouse(_ type: NSEvent.EventType, _ pnt: CGPoint) throws {
      let evt = try mouseEvent(type, location: host.convert(pnt, to: nil))
      _ = (send(evt, to: window), settle(0.02))
    }
    func liveScroll(_ scrollView: NSScrollView, began: Bool) {
      let name =
        began
        ? NSScrollView.willStartLiveScrollNotification : NSScrollView.didEndLiveScrollNotification
      _ = (NotificationCenter.default.post(name: name, object: scrollView), settle(0.03))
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
        _ = (found.append(view), pending.append(contentsOf: view.subviews.reversed()))
      }
      return found
    }
    func clickInPopover(at location: CGPoint) throws {
      let pop = try req(popoverWindow, "popover")
      pop.makeKey()
      press(
        try mouseEvent(.leftMouseDown, location: location, window: pop),
        releasedBy: try mouseEvent(.leftMouseUp, location: location, delay: 0.03, window: pop),
        in: pop
      ) { false }
      _ = (NSApp.discardEvents(matching: .leftMouseUp, before: nil), settle(0.2))
    }
    func clickInPopover(_ view: NSView) throws { try clickInPopover(at: view.frameIn().center) }
    func drop(_ text: String, at point: CGPoint) async throws {
      let root = activeWindow.contentView ?? host
      let dest = try req(
        allViews.last { !$0.registeredDraggedTypes.isEmpty && $0.frameIn(root).contains(point) },
        "drop")
      let info = DraggingInfoStub(
        window: window, location: root.convert(point, to: nil), string: text)
      _ = (dest.draggingEntered(info), settle(0.02))
      if !(dest is MacSidebarProjectCell || dest is MacSidebarSessionCell
        || dest is MacSidebarHeadingCell)
      {
        _ = dest.draggingUpdated(info)
      }
      _ = (settle(0.02), dest.prepareForDragOperation(info), dest.performDragOperation(info))
      _ = (try await letTasksRun(passes: 12), dest.concludeDragOperation(info))
      try await letTasksRun()
    }
    func withAccessibilityTree<Res>(_ body: () throws -> Res) throws -> Res {
      let set = NSSelectorFromString("accessibilitySetValue:forAttribute:")
      _ = unsafe NSApp.perform(set, with: true, with: "AXEnhancedUserInterface")
      defer { _ = unsafe NSApp.perform(set, with: false, with: "AXEnhancedUserInterface") }
      let result = try body()
      settle(0.2)
      return result
    }
    private func findAX(_ id: String, roots: [Any], includeLegacy: Bool) throws -> NSObject {
      var found: NSObject?
      axWalk(roots: roots, includeLegacy: includeLegacy) { obj in
        guard axAttr("accessibilityIdentifier", of: obj) as? String == id else { return false }
        return also({ found = obj }, true)
      }
      return try req(found, "\(id)")
    }
    func accessibilityElement(_ id: String) throws -> NSObject {
      try findAX(id, roots: [activeWindow.contentView ?? host], includeLegacy: true)
    }
    private func axFrame(of obj: NSObject, in view: NSView, win: NSWindow) throws -> CGRect {
      let raw = try req((axAttr("accessibilityFrame", of: obj) as? NSValue)?.rectValue)
      return view.convert(win.convertFromScreen(raw), from: nil)
    }
    func accessibilityFrame(_ id: String) throws -> CGRect {
      try axFrame(
        of: accessibilityElement(id), in: activeWindow.contentView ?? host, win: activeWindow)
    }
    func clickElement(_ id: String) throws {
      try click(withAccessibilityTree { try accessibilityFrame(id) }.center)
    }
    func listElementFrame(_ id: String) throws -> CGRect {
      try axFrame(
        of: findAX(id, roots: allViews.filter(\.isVis), includeLegacy: false), in: host, win: window
      )
    }
    func clickListElement(_ id: String) throws {
      try click(withAccessibilityTree { try listElementFrame(id) }.center)
    }
    func eventually(_ cond: @MainActor () throws -> Bool) async throws -> Bool {
      try await waitUntil(timeout: .seconds(10), cond)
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
      allViews.lazy.compactMap { $0 as? NSTextField }.first(where: \.isEditable)
    }
    func firstSwitch() throws -> NSControl { try req(switches.first) }
    func firstPopUp() throws -> NSPopUpButton { try req(popUps.first) }
    func firstField() throws -> NSTextField { try req(textFields.first) }
    func firstSecure() throws -> NSSecureTextField { try req(secureFields.first) }
    func firstSearch() throws -> NSSearchField { try req(searchFields.first) }
    func fill(_ holder: String, _ text: String) throws {
      try replaceText(in: req(textFields.first { $0.placeholderString == holder }), with: text)
    }
    func fillField(_ text: String) throws { try replaceText(in: firstField(), with: text) }
    var fields: [NSTextField] {
      let root = activeWindow.contentView
      return views(NSTextField.self).filter(\.isEditable).sorted {
        $0.frameIn(root).minY < $1.frameIn(root).minY
      }
    }
    func focusEditor() { _ = (textView.map { window.makeFirstResponder($0) }, settle(0.05)) }
    private var freshControls: [CGRect] {
      controlFrames { view in
        (view as? ComposerActionButton)?.isEnabled == true
          || (view as? ComposerEditorButtonView)?.isEnabled == true
          || (view as? MacDecisionButton)?.isEnabled == true
          || (view as? MacApprovalSummaryButton)?.isEnabled == true
          || ((view as? MacPressButton)?.axID.hasPrefix("draft-attachment-") == true)
      }
    }
    var menus: [CGRect] {
      let root = activeWindow.contentView
      return allViews.filter {
        $0.isVis
          && ($0 is NSPopUpButton
            || (($0 as? NSButton)?.isEnabled == true && $0.accessibilityRole() == .popUpButton))
      }.map { $0.frameIn(root) }.sorted {
        abs($0.midY - $1.midY) > 8 ? $0.midY < $1.midY : $0.minX < $1.minX
      }
    }
    var buttons: [CGRect] {
      let cur = menus
      return freshControls.filter { ctl in !cur.contains { $0.intersects(ctl) } }
    }
    var chips: [CGRect] {
      guard let editor = textView?.enclosingScrollView else { return [] }
      let bottom = editor.frameIn(activeWindow.contentView).maxY
      let appKit = menus.filter { mnu in !freshControls.contains { $0.intersects(mnu) } }
      return (freshControls + appKit).filter { $0.minY > bottom + 6 }.sorted { $0.minX < $1.minX }
    }
    var buttonFrames: [CGRect] { buttonFrames(including: { _ in false }) }
    func buttonFrames(including matches: (NSView) -> Bool) -> [CGRect] {
      let root = activeWindow.contentView
      let excluded =
        (switches + textFields + secureFields + searchFields + popUps + segmentedControls
        + allViews.filter { $0 is NSStepper || $0 is NSDatePicker }
        + views(NSButton.self).filter { !$0.isEnabled }).map { $0.frameIn(root) }
      return controlFrames(including: matches).filter { frm in
        !excluded.contains { $0.contains(frm.center) }
      }
    }
    func clickPoint(_ frm: CGRect) -> CGPoint { pos(frm.midX, frm.midY + 0.5) }
    private func frame(at idx: Int, in frms: [CGRect], label: String) throws -> CGRect {
      try req(frms.indices.contains(idx) ? frms[idx] : nil, "\(label) \(idx)")
    }
    func clickButton(at idx: Int) throws {
      try click(frame(at: idx, in: buttonFrames, label: "button").center)
    }
    func tapButton(_ idx: Int) throws {
      try click(clickPoint(frame(at: idx, in: buttons, label: "button")))
    }
    func tapButton(fromEnd off: Int) throws {
      let frms = buttons
      try click(clickPoint(frame(at: frms.count - 1 - off, in: frms, label: "button")))
    }
    func menu(at idx: Int) throws -> NSMenu {
      try openMenu(clickPoint(frame(at: idx, in: menus, label: "menu")))
    }
    func openMenu(_ pop: NSView) throws -> NSMenu {
      try openMenu(pop.frameIn(activeWindow.contentView).center)
    }
    func openMenu(control idx: Int) throws -> NSMenu {
      try openMenu(frame(at: idx, in: controlFrames, label: "control").center)
    }
    func choose(_ val: String, inPopUp pop: NSView) throws { try choose(val, in: openMenu(pop)) }
    func choose(_ title: String, inPopUpTitled cur: String) throws {
      try choose(title, inPopUp: req(popUps.first { $0.title == cur }, "no picker \(cur)"))
    }
    func titles(inPopUp pop: NSView) throws -> [String] { try openMenu(pop).items.map(\.title) }
    func type(_ text: String, intoField idx: Int) throws {
      let found = fields
      try #require(found.indices.contains(idx), "field \(idx)")
      _ = (activeWindow.makeFirstResponder(found[idx]), settle(0.05), try type(text))
    }
    func replaceText(in fld: NSTextField, with txt: String) throws {
      _ = (try click(fld), fld.currentEditor()?.selectAll(nil))
      _ = (try txt.isEmpty ? press(keyCode: 51, characters: "\u{7F}") : type(txt), settle(0.02))
    }
    func step(_ picker: NSDatePicker, element: Int = 0, upward: Bool) throws {
      let frm = picker.frameIn(activeWindow.contentView)
      try click(pos(frm.minX + 8, frm.midY))
      for _ in 0..<element { try press(keyCode: 124, characters: "\u{F703}") }
      try press(keyCode: upward ? 126 : 125, characters: upward ? "\u{F700}" : "\u{F701}")
      settle()
    }
    func set(_ ctrl: NSControl, isOn: Bool) throws {
      let frm = ctrl.frameIn(activeWindow.contentView)
      try click(pos(isOn ? frm.maxX - 6 : frm.minX + 6, frm.midY))
    }
    func click(segment idx: Int, of ctrl: NSSegmentedControl) throws {
      let frm = ctrl.frameIn(activeWindow.contentView)
      let xPos = frm.minX + frm.width / CGFloat(ctrl.segmentCount) * (CGFloat(idx) + 0.5)
      try click(pos(xPos, frm.midY))
    }
    func scrollToEnd() {
      guard
        let scr = views(NSScrollView.self).max(by: {
          ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0)
        })
      else { return }
      let maxY = max(0, (scr.documentView?.frame.height ?? 0) - scr.contentView.bounds.height)
      _ = (scr.scrollTo(pos(0, maxY)), settle(0.1))
    }
    func pressShortcut(keyCode: UInt16, characters: String, modifiers: Mod) throws -> Bool {
      let evt = try req(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: modifiers,
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, characters: characters, charactersIgnoringModifiers: characters,
          isARepeat: false, keyCode: keyCode))
      return also({ settle(0.05) }, window.performKeyEquivalent(with: evt))
    }
    private func key(_ cod: UInt16, _ chr: String, _ mod: Mod = []) throws {
      try press(keyCode: cod, characters: chr, modifiers: mod)
    }
    func pressReturn(_ mods: Mod = []) throws { try key(36, "\r", mods) }
    func pressTab(_ mods: Mod = []) throws { try key(48, "\t", mods) }
    func pressEscape() throws { try key(53, "\u{1B}") }
    func pressUp(_ mods: Mod = []) throws { try key(126, "\u{F700}", mods.union(.function)) }
    func pressDown(_ mods: Mod = []) throws { try key(125, "\u{F701}", mods.union(.function)) }
    func center(ofRow row: Int) throws -> CGPoint {
      let tbl = try req(list)
      return tbl.convert(tbl.rect(ofRow: row), to: activeWindow.contentView).center
    }
    func selectRow(_ row: Int) throws {
      let tbl = try req(list)
      _ = (tbl.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false), settle())
    }
    func menu(ofRow row: Int) throws -> NSMenu? { try contextMenu(at: center(ofRow: row)) }
    func rowMenu(_ row: Int) throws -> NSMenu { try req(menu(ofRow: row)) }
    func hoverTab(_ id: String) throws {
      let btn = try req(drawnViews.compactMap { $0 as? MacTabStripButton }.first { $0.tabID == id })
      _ = (try btn.hoveredByPointer(true), settle())
    }
    func tabButton(_ id: String) throws -> NSButton {
      try req(
        drawnViews.compactMap { $0 as? NSButton }.first { $0.axID == id && $0.isVis },
        Comment(rawValue: id))
    }
    var tabControlFrames: [CGRect] {
      drawnViews.compactMap { view -> CGRect? in
        guard let btn = view as? NSButton, btn.isVis else { return nil }
        let id = btn.axID
        guard
          ["tab-new", "tab-overview", "tab-toggle-split", "arrange-panes"].contains(id)
            || id.hasPrefix("tab-close-") || id.hasPrefix("tab-view-mode-")
        else { return nil }
        let vis = btn.bounds.intersection(btn.visibleRect)
        return vis.isEmpty ? nil : btn.convert(vis, to: host)
      }.sorted { $0.midX < $1.midX }
    }
    func clickTabControl(at idx: Int) throws {
      try click(frame(at: idx, in: tabControlFrames, label: "tab control").center)
    }
    func firstContextMenu(step: CGFloat = 12) throws -> NSMenu? {
      for row in stride(from: step / 2, to: host.bounds.height, by: step) {
        for col in stride(from: step / 2, to: host.bounds.width, by: step) {
          if let menu = try contextMenu(at: pos(col, row)) { return menu }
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
      let pbd = NSPasteboard(name: .init("DraggingInfoStub-\(UUID())"))
      draggingPasteboard = pbd
      _ = (pbd.clearContents(), pbd.setString(string, forType: .string))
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
    static var style: MessageTextStyle { style() }
    static func style(_ env: Ctx = .init()) -> MessageTextStyle {
      .init(environment: env, code: MessageCodeFont())
    }
    static var palette: MessageTextPalette { MessageTextPalette(style) }
    static func document(_ src: String) -> MessageTextDocument {
      var bld = MessageTextBuilder(palette: palette)
      return bld.document(MarkdownParser.parse(src))
    }
    static func offset(of word: String, in text: NSAttributedString, after: String? = nil) -> Int {
      let str = text.string
      let start = after.flatMap { str.range(of: $0)?.upperBound } ?? str.startIndex
      return str.range(of: word, range: start..<str.endIndex).map {
        str.utf16.distance(from: str.startIndex, to: $0.lowerBound)
      } ?? -1
    }
    static func value<T>(
      _ key: NSAttributedString.Key, at off: Int, in text: NSAttributedString, as _: T.Type
    ) -> T? {
      guard off >= 0, off < text.length else { return nil }
      return unsafe text.attribute(key, at: off, effectiveRange: nil) as? T
    }
    static func value<T>(
      _ key: NSAttributedString.Key, at word: String, in text: NSAttributedString, as type: T.Type
    ) -> T? { value(key, at: offset(of: word, in: text), in: text, as: type) }
    static func font(at off: Int, in text: NSAttributedString) -> NSFont? {
      value(.font, at: off, in: text, as: NSFont.self)
    }
    static func font(at word: String, in text: NSAttributedString) -> NSFont? {
      font(at: offset(of: word, in: text), in: text)
    }
    static func paragraph(at off: Int, in text: NSAttributedString) -> NSParagraphStyle? {
      value(.paragraphStyle, at: off, in: text, as: NSParagraphStyle.self)
    }
    static func weight(of font: NSFont) -> CGFloat {
      ((font.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any])?[.weight]
        as? CGFloat) ?? 0
    }
    static func contentViews(in scr: Win) -> [MessageTextContentView] {
      scr.views(MessageTextContentView.self).sorted { $0.frameIn().maxY > $1.frameIn().maxY }
    }
  }
  @MainActor @Observable final class ComposerScreenModel {
    var draft: String
    var state: ComposerViewState
    var focusRequest = 0
    init(draft: String = "", state: ComposerViewState) { (self.draft, self.state) = (draft, state) }
  }
  @MainActor private enum DictationStub {
    static var (count, isInstalled) = (0, false)
    private typealias SendAct =
      @convention(c) (NSApplication, Selector, Selector, Any?, Any?) -> Bool
    nonisolated(unsafe) private static var orig: IMP?
    static func install() {
      guard !isInstalled else { return }
      isInstalled = true
      guard
        let method = unsafe class_getInstanceMethod(
          NSApplication.self, #selector(NSApplication.sendAction(_:to:from:)))
      else { preconditionFailure("no sendAction") }
      unsafe orig = unsafe method_getImplementation(method)
      let repl: SendAct = { app, name, action, target, sender in
        if action == NSSelectorFromString("startDictation:") {
          return MainActor.assumeIsolated { also({ Self.count += 1 }, true) }
        }
        return unsafe unsafeBitCast(Self.orig, to: SendAct.self)(app, name, action, target, sender)
      }
      unsafe method_setImplementation(method, unsafeBitCast(repl, to: IMP.self))
    }
  }
  @MainActor final class ComposerActionLog {
    var events: [String] = []
    var attachments: [ComposerAttachmentInput] = []
    var lastQueued: String?
    var prompts: [String] = []
    init() { DictationStub.install() }
    func take() -> [String] { also({ events.removeAll() }, events) }
    func got(_ want: [String], loc: Loc = #_sourceLocation) -> UIStep {
      .exp(self.take() == want, loc)
    }
    func none(loc: Loc = #_sourceLocation) -> UIStep { .exp(self.events.isEmpty, loc) }
    private func rec(_ name: String) -> @MainActor () -> Void { { [self] in events.append(name) } }
    private func rec<T>(_ name: String) -> @MainActor (T) -> Void {
      { [self] in events.append("\(name):\($0)") }
    }
    var actions: ComposerActions {
      var ext = ComposerExtraActions(
        selectHost: { [self] in events.append("host:\($0.id)") }, connectHost: rec("connectHost"),
        selectApprovalMode: { [self] in events.append("mode:\($0.id)") },
        newSideChat: rec("sideChat"), setGoal: rec("goal"), togglePlan: rec("plan"),
        editQueued: { [self] in events.append("edit:\($0.id):\($1)") },
        sendQueuedNow: { [self] in events.append("sendNow:\($0.id)") },
        removeQueued: { [self] in events.append("remove:\($0.id)") },
        moveQueued: { [self] in events.append("move:\(Array($0)):\($1)") },
        recallPrevious: { [self] in also({ events.append("recallPrevious") }, prompts.last) },
        queueDraft: rec("queueDraft"), reconnect: rec("reconnect"),
        dismissCommandNotice: rec("dismissNotice"), createAgent: rec("createAgent"),
        importAgentBundle: rec("importBundle"))
      ext.indicators = .init(
        openPullRequests: rec("pullRequests"), openSubagent: rec("subagent"),
        openGoal: rec("openGoal"))
      (ext.attachMention, ext.removeMention) = (rec("attachMention"), rec("removeMention"))
      ext.quotes = .init(
        remove: rec("removeQuote"), editLead: { [self] in events.append("lead:\($0):\($1)") })
      (ext.setSmartRouting, ext.restoreUnsent) = (rec("smartRouting"), rec("restoreUnsent"))
      return ComposerActions(
        send: rec("send"), interrupt: rec("stop"),
        addAttachments: { [self] in attachments.append(contentsOf: $0) },
        removeAttachment: { [self] in events.append("removeAttachment:\($0.id)") },
        retryAttachment: { [self] in events.append("retryAttachment:\($0.id)") },
        selectModel: { [self] in events.append("model:\($0 ?? "default")") },
        selectEffort: { [self] in events.append("effort:\($0 ?? "default")") },
        selectAgent: rec("agent"), acknowledgeUncertainDelivery: rec("acknowledge"),
        dismissDeliveryError: rec("dismissDelivery"), extras: ext)
    }
    var history: ComposerHistoryActions {
      .init(
        prompts: { [self] in prompts },
        takeLastQueued: { [self] in also({ lastQueued = nil }, lastQueued) },
        sendAllQueued: rec("sendAll"))
    }
  }
  @MainActor private final class ComposerScreen: NativeSlot {
    private let changes = NativeObservation()
    init(model: ComposerScreenModel, actions: ComposerActions, owner: CommandReturnOwner?) {
      super.init(frame: .zero)
      var env = Ctx(view: self)
      env.commandReturnOwner = owner
      let draft = NativeValue(get: { model.draft }, set: { model.draft = $0 })
      changes.start(
        {
          ComposerView(
            draft: draft, state: model.state, actions: actions, focusRequest: model.focusRequest)
        },
        deliver: { [weak self] src in
          guard let self else { return }
          if let content { src.update(content, in: env) }
          if content == nil { content = src.makeView(in: env) }
        })
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    override func arrange(in rect: CGRect) {
      guard let content else { return }
      let hgt = min(rect.height, content.contentSizeThatFits(width: rect.width).height)
      content.place(in: box(0, rect.maxY - hgt, rect.width, hgt))
    }
  }
  @MainActor func withComposer(
    _ model: ComposerScreenModel, _ actions: ComposerActions, owner: CommandReturnOwner? = nil,
    appearance: NSAppearance.Name = .darkAqua, _ body: (Win) async throws -> Void
  ) async throws {
    try await withWindow(
      ComposerScreen(model: model, actions: actions, owner: owner), appearance: appearance,
      resetSideEffects: false
    ) { scr in _ = (scr.focusEditor(), scr.settle(), try await body(scr)) }
  }
  @MainActor final class ComposerSheetHost: NativeLayoutView {
    init(size: CGSize = dim(580, 540), sheet: @escaping @MainActor (Ctx) -> NSView) {
      super.init(frame: .zero)
      attachmentDidChange = { [weak self] attached in
        guard let self, attached else { return }
        Ctx(view: self).presentSheet("", size: size, showsDone: false, content: sheet)
      }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
  }
  @MainActor func withWindow<Res>(
    _ view: NSView, width: CGFloat = 700, height: CGFloat = 600,
    appearance: NSAppearance.Name = .darkAqua, styleMask: NSWindow.StyleMask = [.borderless],
    resetSideEffects: Bool = true, _ body: (Win) throws -> Res
  ) rethrows -> Res {
    if resetSideEffects { Side.reset() }
    let scr = Win(view, width: width, height: height, appearance: appearance, styleMask: styleMask)
    defer { scr.close() }
    return try body(scr)
  }
  @MainActor func withWindow<Res>(
    _ view: NSView, width: CGFloat = 700, height: CGFloat = 600,
    appearance: NSAppearance.Name = .darkAqua, styleMask: NSWindow.StyleMask = [.borderless],
    resetSideEffects: Bool = true, _ body: (Win) async throws -> Res
  ) async rethrows -> Res {
    if resetSideEffects { Side.reset() }
    let scr = Win(view, width: width, height: height, appearance: appearance, styleMask: styleMask)
    defer { scr.close() }
    return try await body(scr)
  }
  @MainActor func withSlot<Res>(
    _ view: NSView = NSView(), width: CGFloat = 700, height: CGFloat = 600,
    appearance: NSAppearance.Name = .darkAqua, styleMask: NSWindow.StyleMask = [.borderless],
    resetSideEffects: Bool = true, _ body: (Win) throws -> Res
  ) rethrows -> Res {
    try withWindow(
      ViewSlot(view), width: width, height: height, appearance: appearance, styleMask: styleMask,
      resetSideEffects: resetSideEffects, body)
  }
  @MainActor func withSlot<Res>(
    _ view: NSView = NSView(), width: CGFloat = 700, height: CGFloat = 600,
    appearance: NSAppearance.Name = .darkAqua, styleMask: NSWindow.StyleMask = [.borderless],
    resetSideEffects: Bool = true, _ body: (Win) async throws -> Res
  ) async rethrows -> Res {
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
    var env = Ctx(view: root)
    env.settingsDefaults = store
    if let scheme { env.colorScheme = scheme }
    root.addSubview(
      NativeScrollPane(content: NativeStack(insets: .init(20), views: [pane.makeView(in: env)])))
    return root
  }
  extension WorkspaceSlots {
    static var filled: WorkspaceSlots {
      .init(
        files: lbl("files slot"), changes: lbl("changes slot"), search: lbl("search slot"),
        agents: lbl("agents slot"))
    }
  }
  struct UIStep {
    let apply: StepAct
    private static func each<T>(_ seq: [T], _ act: @escaping @MainActor (Win, T) throws -> Void)
      -> Self
    { Self { for item in seq { try act($0, item) } } }
    private static func shw(_ inc: [String], _ hid: [String], _ loc: Loc) -> Self {
      Self { try $0.expectShows(all: inc, hidden: hid, sourceLocation: loc) }
    }
    static func show(_ view: NSView) -> Self { Self { $0.show(view) } }
    static func showA(_ view: NSView) -> Self { Self { await $0.showAsync(view) } }
    static func clk(_ view: NSView) -> Self { Self { try $0.click(view) } }
    static func clkPt(_ pnt: CGPoint) -> Self { Self { try $0.click(pnt) } }
    static func resz(_ wid: CGFloat, _ hgt: CGFloat) -> Self { Self { $0.resize(wid, hgt) } }
    static func chs(_ ttl: String, _ mnu: NSMenu) -> Self { Self { try $0.choose(ttl, in: mnu) } }
    static func run(_ act: @escaping @MainActor () throws -> Void) -> Self {
      Self { _ in try act() }
    }
    static func run(_ dur: Int = 60) -> Self {
      Self { await $0.settleTasks(limit: .milliseconds(dur)) }
    }
    static func tap(_ seq: Int...) -> Self { each(seq) { try $0.tapButton($1) } }
    static func tapEnd(_ off: Int) -> Self { Self { try $0.tapButton(fromEnd: off) } }
    static func btn(_ seq: Int...) -> Self { each(seq) { try $0.clickButton(at: $1) } }
    static func ctl(_ seq: Int...) -> Self { each(seq) { try $0.clickControl(at: $1) } }
    static func hit(_ seq: String...) -> Self { each(seq) { try $0.clickElement($1) } }
    static func vis(_ seq: String...) -> Self { each(seq) { try $0.clickVis($1) } }
    static func swi(_ seq: Int...) -> Self { each(seq) { try $0.click($0.switches[$1]) } }
    static func fld(_ txt: String) -> Self { Self { try $0.fillField(txt) } }
    static func fldIn(_ txt: String) -> Self {
      Self { _ = (try $0.click(req($0.firstTextField)), try $0.type(txt)) }
    }
    static func fill(_ hld: String, _ txt: String) -> Self { Self { try $0.fill(hld, txt) } }
    static func typ(_ idx: Int, _ txt: String) -> Self { Self { try $0.type(txt, intoField: idx) } }
    static func type(_ txt: String) -> Self { Self { try $0.type(txt) } }
    static func slp(_ sec: TimeInterval) -> Self { Self { $0.settle(sec) } }
    static func act(_ body: @escaping StepAct) -> Self { Self(apply: body) }
    static func has(_ txt: String..., loc: Loc = #_sourceLocation) -> Self { shw(txt, [], loc) }
    static func not(_ txt: String..., loc: Loc = #_sourceLocation) -> Self { shw([], txt, loc) }
    static func hasAll(_ all: [String], loc: Loc = #_sourceLocation) -> Self { shw(all, [], loc) }
    static func see(_ inc: [String], hidden: [String], loc: Loc = #_sourceLocation) -> Self {
      shw(inc, hidden, loc)
    }
    static func sees(_ txt: String, loc: Loc = #_sourceLocation) -> Self {
      evn({ try $0.shows(txt) }, loc: loc)
    }
    static func key(_ cod: UInt16, _ chr: String, _ mod: Mod = []) -> Self {
      Self { try $0.press(keyCode: cod, characters: chr, modifiers: mod) }
    }
    static func btnID(_ id: String) -> Self { Self { try $0.clickButton(id: id) } }
    static func popID(_ txt: String, _ id: String) -> Self {
      Self { try $0.choose(txt, inPopUp: $0.tabButton(id)) }
    }
    static func pop(_ val: String, _ cur: String) -> Self {
      Self { try $0.choose(val, inPopUpTitled: cur) }
    }
    static func pick(_ val: String) -> Self {
      Self { try $0.choose(val, inPopUp: $0.firstPopUp()) }
    }
    static func popLast(_ val: String) -> Self {
      Self { try $0.choose(val, inPopUp: req($0.popUps.last)) }
    }
    static func mnu(_ idx: Int, _ val: String) -> Self {
      Self { try $0.choose(val, in: $0.menu(at: idx)) }
    }
    static func seg(_ idx: Int) -> Self {
      Self { try $0.click(segment: idx, of: $0.first(NSSegmentedControl.self)) }
    }
    static func rep(_ idx: Int, _ txt: String) -> Self {
      Self { try $0.replaceText(in: $0.fields[idx], with: txt) }
    }
    static func sec(_ txt: String) -> Self {
      Self { try $0.replaceText(in: $0.firstSecure(), with: txt) }
    }
    static func srch(_ txt: String) -> Self {
      Self { try $0.replaceText(in: $0.firstSearch(), with: txt) }
    }
    static func sht(_ open: Bool = true, loc: Loc = #_sourceLocation) -> Self {
      Self { chk($0.waitSheet(open), loc: loc) }
    }
    static func exp(
      _ cond: @autoclosure @escaping @MainActor () throws -> Bool, _ loc: Loc = #_sourceLocation,
      loc altLoc: Loc? = nil
    ) -> Self { Self { _ in chk(try cond(), loc: altLoc ?? loc) } }
    static func til(
      _ cond: @autoclosure @escaping @MainActor () throws -> Bool, loc: Loc = #_sourceLocation
    ) -> Self { Self { chk(try await $0.eventually(cond), loc: loc) } }
    static func evn(_ cond: @escaping @MainActor (Win) throws -> Bool, loc: Loc = #_sourceLocation)
      -> Self
    { Self { win in chk(try await win.eventually { try cond(win) }, loc: loc) } }
    static let (
      ret, cmdRet, esc, down, wait, tasks, drain, tick, lastBtn, lastCtl, allBtns, allTaps, swiLast,
      endScroll, alr1, alr2, blur, endSht
    ) = (
      Self { try $0.pressReturn() }, Self { try $0.pressReturn(.command) },
      Self { try $0.pressEscape() }, Self { try $0.pressDown() }, Self { await $0.settleTasks() },
      Self { try await $0.letTasksRun() }, Self { await $0.drainTasks() }, Self { $0.settle() },
      Self { try $0.click(req($0.buttonFrames.last).center) },
      Self { try $0.click(req($0.controlFrames.last).center) },
      Self { for btn in $0.buttonFrames { try $0.click(btn.center) } },
      Self { for frm in $0.buttons { try $0.click($0.clickPoint(frm)) } },
      Self { try $0.click(req($0.switches.last)) }, Self { $0.scrollToEnd() },
      Self { _ in Side.answer(alert: .alertFirstButtonReturn) },
      Self { _ in Side.answer(alert: .alertSecondButtonReturn) },
      Self { _ = $0.activeWindow.makeFirstResponder(nil) },
      Self { if let sht = $0.sheet { $0.window.endSheet(sht) } }
    )
  }
  extension OffscreenWindow where Content == NSView {
    func drive(_ steps: UIStep...) async throws { for step in steps { try await step.apply(self) } }
  }
#endif
