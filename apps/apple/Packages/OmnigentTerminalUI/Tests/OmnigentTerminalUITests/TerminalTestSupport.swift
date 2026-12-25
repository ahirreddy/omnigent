import Foundation
import Testing

@testable import OmnigentTerminalUI

#if os(macOS)
  import AppKit
  import OmnigentGhosttyKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
#else
  import OmnigentGhosttyKit
  import OmnigentViewTesting
  import UIKit
#endif

func utf8(_ str: String) -> [UInt8] { Array(str.utf8) }

@MainActor
func wait(timeout: Duration = .seconds(5), _ check: () -> Bool) async -> Bool {
  let end = ContinuousClock.now + timeout
  while !check(), ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(20)) }
  return check()
}

#if os(macOS)
  @MainActor
  func makeTerminalWindow(
    _ view: NSView, _ wid: CGFloat, _ hgt: CGFloat, style: NSWindow.StyleMask = [.borderless]
  ) -> NSWindow {
    _ = NSApplication.shared
    let rect = CGRect(x: 0, y: 0, width: wid, height: hgt)
    let win = NSWindow(contentRect: rect, styleMask: style, backing: .buffered, defer: false)
    (win.isReleasedWhenClosed, win.contentView, view.frame) = (false, view, rect)
    return win
  }

  @MainActor @discardableResult
  func mountSurface(_ ctl: TerminalSurfaceController, _ wid: CGFloat = 640, _ hgt: CGFloat = 360)
    -> NSWindow
  {
    let win = makeTerminalWindow(ctl.view, wid, hgt, style: [.titled])
    win.makeKeyAndOrderFront(nil)
    win.makeFirstResponder(ctl.view)
    return win
  }

  final class SilentResponder: NSResponder {
    override func keyDown(with event: NSEvent) {}
    override func keyUp(with event: NSEvent) {}
    override func noResponder(for eventSelector: Selector) {}
  }

  @MainActor enum TermEvents {
    static func key(
      _ type: NSEvent.EventType = .keyDown, chars: String = "a", code: UInt16 = 0,
      flags: NSEvent.ModifierFlags = [], win: NSWindow? = nil
    ) throws -> NSEvent {
      try #require(
        NSEvent.keyEvent(
          with: type, location: .zero, modifierFlags: flags,
          timestamp: win == nil ? 0 : ProcessInfo.processInfo.systemUptime,
          windowNumber: win?.windowNumber ?? 0, context: nil, characters: chars,
          charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code))
    }
    static func mouse(
      _ type: NSEvent.EventType, at loc: CGPoint = CGPoint(x: 5, y: 5),
      flags: NSEvent.ModifierFlags = [], win: NSWindow? = nil
    ) throws -> NSEvent {
      try #require(
        NSEvent.mouseEvent(
          with: type, location: loc, modifierFlags: flags,
          timestamp: win == nil ? 0 : ProcessInfo.processInfo.systemUptime,
          windowNumber: win?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1,
          pressure: type == .leftMouseUp ? 0 : 1))
    }
    static func flags(code: UInt16, flags: CGEventFlags) throws -> NSEvent {
      let evt = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true))
      (evt.type, evt.flags) = (.flagsChanged, flags)
      return try #require(NSEvent(cgEvent: evt))
    }
    static func scroll(_ deltaY: Int32, _ deltaX: Int32 = 0, at loc: CGPoint? = nil) throws
      -> NSEvent
    {
      let evt = try #require(
        CGEvent(
          scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: deltaY,
          wheel2: deltaX, wheel3: 0))
      if let loc {
        evt.location = CGPoint(
          x: loc.x, y: try #require(NSScreen.screens.first).frame.height - loc.y)
      }
      return try #require(NSEvent(cgEvent: evt))
    }
  }

  @MainActor struct NeverShownSurface {
    let connection: EchoTerminalConnection
    let controller: TerminalSurfaceController
    let window: NSWindow
    var view: TerminalSurfaceNSView { controller.view }
    init(
      connection: EchoTerminalConnection = EchoTerminalConnection(prompt: "$ ", banner: "ready"),
      width: CGFloat = 480, height: CGFloat = 240
    ) throws {
      SystemSideEffects.install()
      self.connection = connection
      controller = try TerminalSurfaceController(connection: connection)
      window = makeTerminalWindow(controller.view, width, height)
      unsafe controller.view.nextResponder = SilentResponder()
    }
    func ready() async -> Bool { await wait { controller.visibleText().contains("ready") } }
    func survives(_ bytes: [UInt8], marker: String) async -> Bool {
      controller.feed(bytes)
      controller.render(.resetScreen)
      controller.feed(utf8(marker))
      await Task.yield()
      return await wait { controller.visibleText().contains(marker) }
    }
  }

  @MainActor
  func offscreen(
    _ view: NSView, _ wid: CGFloat = 600, _ hgt: CGFloat = 400, settle: TimeInterval? = 0
  ) -> OffscreenWindow<NSView> {
    let win = OffscreenWindow(view, width: wid, height: hgt)
    if let settle { win.settle(settle) }
    return win
  }

  extension OffscreenWindow {
    func firstView<Val: NSView>(_ type: Val.Type, _ match: (Val) -> Bool = { _ in true }) throws
      -> Val
    {
      let found = allViews.compactMap { $0 as? Val }.first(where: match)
      return try #require(found)
    }
    func button(_ title: String) throws -> NSButton {
      try firstView(NSButton.self) { $0.title == title }
    }
    func showsAll(_ texts: String...) throws -> Bool { try texts.allSatisfy { try shows($0) } }
  }

  @MainActor
  func settleWait<Content>(
    _ screen: OffscreenWindow<Content>, timeout: Duration = .seconds(5),
    _ check: () -> Bool = { false }
  ) async -> Bool {
    await wait(timeout: timeout) {
      screen.settle(0.005)
      return check()
    }
  }

  @MainActor
  func openLinkAction(_ bytes: [UInt8], on ctl: TerminalSurfaceController) -> Bool {
    bytes.withUnsafeBytes { raw in
      var action = unsafe ghostty_action_s()
      unsafe action.tag = GHOSTTY_ACTION_OPEN_URL
      unsafe action.action.open_url.url = raw.baseAddress?.assumingMemoryBound(to: CChar.self)
      unsafe action.action.open_url.len = UInt(bytes.count)
      return unsafe ctl.handle(action: action)
    }
  }
#else
  @MainActor @discardableResult
  func mountSurface(_ ctl: TerminalSurfaceController, _ wid: CGFloat = 640, _ hgt: CGFloat = 360)
    -> UIView
  {
    let rect = CGRect(x: 0, y: 0, width: wid, height: hgt)
    let win = UIView(frame: rect)
    win.addSubview(ctl.view)
    ctl.view.frame = rect
    ctl.view.layoutIfNeeded()
    return win
  }

  @MainActor struct TouchSurface {
    let connection = EchoTerminalConnection(prompt: "$ ", banner: "ready")
    let controller: TerminalSurfaceController
    let screen: InProcessWindow
    let editMenu: RecordingEditMenu
    var view: TerminalSurfaceUIView { controller.view }
    var sent: String { lossyUTF8(connection.received) }
    init() throws {
      controller = try TerminalSurfaceController(connection: connection)
      editMenu = RecordingEditMenu(delegate: controller.view)
      controller.view.editMenu = editMenu
      screen = try InProcessWindow(view: controller.view, width: 480, height: 240)
    }
    func close() {
      view.stopMomentum()
      screen.close()
    }
    func ready() async -> Bool { await wait { controller.visibleText().contains("ready") } }
    func receives(_ text: String) async -> Bool { await wait { connection.received == utf8(text) } }
    func sendKey(_ chars: String, _ code: UIKeyboardHIDUsage, _ mods: UIKeyModifierFlags = []) {
      view.pressesBegan(ScriptedKey(chars, code, mods).pressed, with: nil)
    }
    func accessory(_ label: String) -> UIButton? {
      var stack: [UIView] = [view.accessoryBar]
      while let next = stack.popLast() {
        if let btn = next as? UIButton, btn.accessibilityLabel == label { return btn }
        stack.append(contentsOf: next.subviews)
      }
      return nil
    }
    func press(_ label: String) -> Bool {
      guard let btn = accessory(label) else { return false }
      btn.sendActions(for: .touchUpInside)
      return true
    }
  }
#endif
