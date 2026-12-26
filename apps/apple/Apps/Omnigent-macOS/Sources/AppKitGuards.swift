import AppKit
import OSLog
import ObjectiveC
import OmnigentAppUI
import OmnigentDesktop

struct AppKitGuard {
  let install: () -> Bool
  let missing: String
}

enum AppKitSwizzle {
  fileprivate static var installed: Set<ObjectIdentifier> = []
  static func exchange(_ target: AnyClass, _ pairs: [(Selector, Selector)]) -> Bool {
    let key = ObjectIdentifier(target)
    guard !installed.contains(key) else { return true }
    var methods: [(Method, Method)] = unsafe []
    for (origSel, replSel) in pairs {
      guard let orig = unsafe class_getInstanceMethod(target, origSel),
        let repl = unsafe class_getInstanceMethod(target, replSel)
      else { return false }
      unsafe methods.append((orig, repl))
    }
    for idx in pairs.indices {
      unsafe method_exchangeImplementations(methods[idx].0, methods[idx].1)
    }
    installed.insert(key)
    return true
  }
}

extension NSAlert {
  static func make(
    _ title: String, message: String, style: Style = .informational, buttons: [String] = []
  ) -> NSAlert {
    let alert = NSAlert()
    (alert.alertStyle, alert.messageText, alert.informativeText) = (style, title, message)
    for lbl in buttons { alert.addButton(withTitle: lbl) }
    return alert
  }
}
extension NSTextField {
  static func make(
    _ text: String = "", wrapping: Bool = false, font: NSFont? = nil, color: NSColor? = nil,
    align: NSTextAlignment? = nil, id: String? = nil
  ) -> NSTextField {
    let fld =
      wrapping ? NSTextField(wrappingLabelWithString: text) : NSTextField(labelWithString: text)
    if let font { fld.font = font }
    if let color { fld.textColor = color }
    if let align { fld.alignment = align }
    if let id { fld.setAccessibilityIdentifier(id) }
    return fld
  }
}
extension NSButton {
  static func make(
    _ title: String, target: AnyObject, action: Selector, key: String = "", id: String? = nil
  ) -> NSButton {
    let btn = NSButton(title: title, target: target, action: action)
    if !key.isEmpty { btn.keyEquivalent = key }
    if let id { btn.setAccessibilityIdentifier(id) }
    return btn
  }
}
extension NSProgressIndicator {
  static func smallSpinner(animating: Bool = false) -> NSProgressIndicator {
    let spn = NSProgressIndicator()
    (spn.style, spn.controlSize) = (.spinning, .small)
    if animating { spn.startAnimation(nil) }
    return spn
  }
}

enum SingleLinePasteGuard { nonisolated static let maximumLength = 4000 }

private enum WindowsMenuState {
  nonisolated(unsafe) static var isArranging = false
  nonisolated(unsafe) static var held: [() -> Void] = []
  nonisolated static func holding(_ arrange: () -> Void) {
    guard unsafe !isArranging else {
      arrange()
      return
    }
    unsafe isArranging = true
    arrange()
    unsafe isArranging = false
    let pending = unsafe held
    unsafe held = []
    for change in pending { change() }
  }
  nonisolated static func deferOrRun(_ act: @escaping () -> Void) {
    if unsafe isArranging { unsafe held.append(act) } else { act() }
  }
}

extension NSMenuItem {
  @objc nonisolated fileprivate func ogSetTitle(_ title: String?) {
    ogSetTitle(title ?? "")
  }
}
extension NSTableView {
  nonisolated private var guardRowCount: Int { value(forKey: "numberOfRows") as? Int ?? 0 }
  nonisolated private func guardListed(_ rows: IndexSet, hit: Int) -> IndexSet? {
    let cnt = guardRowCount
    return (0..<cnt).contains(hit) ? rows.filteredIndexSet { (0..<cnt).contains($0) } : nil
  }
  @objc nonisolated fileprivate func ogFlockedDrag(_ rows: IndexSet, hit: Int, event: NSEvent?)
    -> Bool
  { guardListed(rows, hit: hit).map { ogFlockedDrag($0, hit: hit, event: event) } ?? false }
  @objc nonisolated fileprivate func ogClassicDrag(_ rows: IndexSet, hit: Int, event: NSEvent?)
    -> Bool
  { guardListed(rows, hit: hit).map { ogClassicDrag($0, hit: hit, event: event) } ?? false }
  @objc nonisolated fileprivate func ogMenuHighlight(_ row: Int) -> NSBezierPath? {
    (0..<guardRowCount).contains(row) ? ogMenuHighlight(row) : nil
  }
}
extension NSApplication {
  @objc nonisolated fileprivate func ogArrange(_ sender: Any?) {
    WindowsMenuState.holding { ogArrange(sender) }
  }
  @objc nonisolated fileprivate func ogAltArrange(_ sender: Any?) {
    WindowsMenuState.holding { ogAltArrange(sender) }
  }
  @objc nonisolated fileprivate func ogChangeWin(_ win: NSWindow?, title: String?, file: Bool) {
    WindowsMenuState.deferOrRun { self.ogChangeWin(win, title: title, file: file) }
  }
  @objc nonisolated fileprivate func ogAddWin(_ win: NSWindow?, title: String?, file: Bool) {
    WindowsMenuState.deferOrRun { self.ogAddWin(win, title: title, file: file) }
  }
  @objc nonisolated fileprivate func ogRemoveWin(_ win: NSWindow?) {
    WindowsMenuState.deferOrRun { self.ogRemoveWin(win) }
  }
}
extension NSTextView {
  @objc nonisolated fileprivate func ogReadSelection(
    _ pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType
  ) -> Bool {
    guard value(forKey: "fieldEditor") as? Bool == true,
      let fld = value(forKey: "delegate") as? NSTextField,
      let cell = fld.value(forKey: "cell") as? NSObject,
      cell.value(forKey: "usesSingleLineMode") as? Bool == true
        || cell.value(forKey: "scrollable") as? Bool == true,
      let text = pasteboard.string(forType: .string), let cur = value(forKey: "string") as? String,
      let sel = (value(forKey: "selectedRange") as? NSValue)?.rangeValue
    else { return ogReadSelection(pasteboard, type: type) }
    let room = max(0, SingleLinePasteGuard.maximumLength - (cur.utf16.count - sel.length))
    guard text.contains(where: \.isNewline) || text.utf16.count > room else {
      return ogReadSelection(pasteboard, type: type)
    }
    var (pasted, len) = ("", 0)
    for char in text.split(whereSeparator: \.isNewline).joined(separator: " ") {
      len += char.utf16.count
      guard len <= room else { break }
      pasted.append(char)
    }
    _ = unsafe perform(#selector(NSResponder.insertText(_:)), with: pasted)
    return true
  }
}
#if OMNIGENT_CHROMIUM
  extension NSObject {
    @objc nonisolated fileprivate func ogMonitorResume() {
      if responds(to: NSSelectorFromString("constantData")),
        let data = value(forKey: "constantData") as? NSObject,
        data.responds(to: NSSelectorFromString("window")),
        (data.value(forKey: "window") as? NSWindow)?.value(forKey: "screen") == nil
      {
        return
      }
      ogMonitorResume()
    }
  }
#endif

// Drops typing undo when NSTextStorage changes programmatically so undo cannot read stale ranges.
@MainActor enum TextUndoGuard {
  private static var (isInstalled, isUndoing) = (false, false)
  private static var changedFromCode: [ObjectIdentifier: NSTextStorage] = [:]
  private static var editedLength: [ObjectIdentifier: Int] = [:]
  static func install() {
    guard !isInstalled else { return }
    isInstalled = true
    func add(_ name: Notification.Name, _ body: @escaping @Sendable (Notification) -> Void) {
      NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil, using: body)
    }
    add(NSTextStorage.didProcessEditingNotification) { note in
      guard Thread.isMainThread, let stg = note.object as? NSTextStorage,
        stg.editedMask.contains(.editedCharacters)
      else { return }
      nonisolated(unsafe) let changed = stg
      MainActor.assumeIsolated { unsafe noteChange(changed) }
    }
    add(NSText.didChangeNotification) { note in
      guard Thread.isMainThread, let view = note.object as? NSTextView else { return }
      MainActor.assumeIsolated {
        guard let stg = unsafe view.textStorage else { return }
        let id = ObjectIdentifier(stg)
        (changedFromCode[id], editedLength[id]) = (nil, stg.length)
      }
    }
    for (name, undoing): (Notification.Name, Bool) in [
      (.NSUndoManagerWillUndoChange, true), (.NSUndoManagerWillRedoChange, true),
      (.NSUndoManagerDidUndoChange, false), (.NSUndoManagerDidRedoChange, false),
    ] {
      add(name) { _ in if Thread.isMainThread { MainActor.assumeIsolated { isUndoing = undoing } } }
    }
  }
  private static func noteChange(_ stg: NSTextStorage) {
    let key = ObjectIdentifier(stg)
    guard !isUndoing else {
      editedLength[key] = stg.length
      return
    }
    if changedFromCode.isEmpty {
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          let stgs = changedFromCode.values
          changedFromCode = [:]
          for item in stgs where editedLength[ObjectIdentifier(item)] != item.length {
            editedLength[ObjectIdentifier(item)] = item.length
            for win in NSApp.windows {
              win.undoManager?.removeAllActions(withTarget: item)
              if let view = win.firstResponder as? NSTextView, unsafe view.textStorage === item {
                view.breakUndoCoalescing()
              }
            }
          }
        }
      }
    }
    changedFromCode[key] = stg
  }
}

extension OmnigentMacAppDelegate {
  private static func swizzleGuard(
    _ tgt: AnyClass, _ pairs: [(Selector, Selector)], _ missing: String
  ) -> AppKitGuard {
    AppKitGuard(install: { AppKitSwizzle.exchange(tgt, pairs) }, missing: missing)
  }
  static var appKitGuards: [AppKitGuard] {
    let sel = NSSelectorFromString
    var guards = [
      swizzleGuard(
        NSMenuItem.self, [(#selector(setter: NSMenuItem.title), #selector(NSMenuItem.ogSetTitle))],
        "AppKit lacks the menu item title setter; nil titles are unguarded."),
      swizzleGuard(
        NSTableView.self,
        [
          (sel("_performFlockedDragOfIndexes:hitRow:event:"), #selector(NSTableView.ogFlockedDrag)),
          (sel("_performClassicDragOfIndexes:hitRow:event:"), #selector(NSTableView.ogClassicDrag)),
          (sel("_regularContextMenuHighlightPathForRow:"), #selector(NSTableView.ogMenuHighlight)),
        ], "AppKit lacks the table row methods; drags and menus on removed rows quit."),
      swizzleGuard(
        NSApplication.self,
        [
          (#selector(NSApplication.arrangeInFront), #selector(NSApplication.ogArrange)),
          (sel("alternateArrangeInFront:"), #selector(NSApplication.ogAltArrange)),
          (#selector(NSApplication.changeWindowsItem), #selector(NSApplication.ogChangeWin)),
          (#selector(NSApplication.addWindowsItem), #selector(NSApplication.ogAddWin)),
          (#selector(NSApplication.removeWindowsItem), #selector(NSApplication.ogRemoveWin)),
        ], "AppKit lacks the Windows menu methods; arranging while a window changes quits."),
      swizzleGuard(
        NSTextView.self,
        [(#selector(NSTextView.readSelection(from:type:)), #selector(NSTextView.ogReadSelection))],
        "AppKit lacks the text view paste method; pasted lines stay unjoined."),
    ]
    #if OMNIGENT_CHROMIUM
      guards.append(
        AppKitGuard(
          install: {
            guard let mon = NSClassFromString("_NSScrollingConcurrentVBLMonitor") else {
              return false
            }
            let key = ObjectIdentifier(mon)
            guard !AppKitSwizzle.installed.contains(key) else { return true }
            let guarded = #selector(NSObject.ogMonitorResume)
            guard let orig = unsafe class_getInstanceMethod(mon, sel("resume")),
              let repl = unsafe class_getInstanceMethod(NSObject.self, guarded),
              unsafe class_addMethod(
                mon, guarded, method_getImplementation(repl), method_getTypeEncoding(repl)),
              let added = unsafe class_getInstanceMethod(mon, guarded)
            else { return false }
            unsafe method_exchangeImplementations(orig, added)
            AppKitSwizzle.installed.insert(key)
            return true
          }, missing: "AppKit lacks the scroll monitor to guard; its resumes are unguarded."))
    #endif
    return guards
  }
  @discardableResult static func install(_ guards: [AppKitGuard], logger: Logger) -> [String] {
    let missing = guards.filter { !$0.install() }.map(\.missing)
    for msg in missing { logger.error("\(msg, privacy: .public)") }
    return missing
  }
}
