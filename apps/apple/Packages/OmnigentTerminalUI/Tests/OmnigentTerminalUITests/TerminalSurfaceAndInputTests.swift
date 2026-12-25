import CoreGraphics
import Foundation
import OmnigentGhosttyKit
import Testing

@testable import OmnigentTerminalUI

#if os(macOS)
  import AppKit
  import Observation
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
#else
  import OmnigentViewTesting
  import UIKit
#endif

private let esc = "\u{1B}"
private func utf8(_ str: String) -> [UInt8] { Array(str.utf8) }
private func pnt(_ across: CGFloat, _ down: CGFloat) -> CGPoint { CGPoint(x: across, y: down) }
private func dim(_ wid: CGFloat, _ hgt: CGFloat) -> CGSize { CGSize(width: wid, height: hgt) }
private func mid(_ box: CGRect) -> CGPoint { pnt(box.midX, box.midY) }
private func rng(_ loc: Int, _ len: Int) -> NSRange { NSRange(location: loc, length: len) }
private func chk(_ flags: Bool..., sourceLocation: SourceLocation = #_sourceLocation) {
  for flag in flags { #expect(flag, sourceLocation: sourceLocation) }
}
private func req<Val>(_ val: Val?, sourceLocation: SourceLocation = #_sourceLocation) throws -> Val
{ try #require(val, sourceLocation: sourceLocation) }
private nonisolated func bad<Err: Error, Out>(
  _ kind: Err.Type, _ act: @autoclosure () throws -> Out
) -> Bool { if case .failure(let err) = Result(catching: act) { err is Err } else { false } }
@MainActor private func wait(timeout: Duration = .seconds(5), _ check: () -> Bool) async -> Bool {
  let end = ContinuousClock.now + timeout
  while !check(), ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(20)) }
  return check()
}

#if os(macOS)
  @MainActor private func makeTerminalWindow(
    _ view: NSView, _ wid: CGFloat, _ hgt: CGFloat, style: NSWindow.StyleMask = [.borderless]
  ) -> NSWindow {
    _ = NSApplication.shared
    let rect = CGRect(x: 0, y: 0, width: wid, height: hgt)
    let win = NSWindow(contentRect: rect, styleMask: style, backing: .buffered, defer: false)
    (win.isReleasedWhenClosed, win.contentView, view.frame) = (false, view, rect)
    return win
  }
  @MainActor @discardableResult private func mountSurface(
    _ ctl: TerminalSurfaceController, _ wid: CGFloat = 640, _ hgt: CGFloat = 360
  ) -> NSWindow {
    let win = makeTerminalWindow(ctl.view, wid, hgt, style: [.titled])
    _ = (win.makeKeyAndOrderFront(nil), win.makeFirstResponder(ctl.view))
    return win
  }
  private final class SilentResponder: NSResponder {
    override func keyDown(with event: NSEvent) {}
    override func keyUp(with event: NSEvent) {}
    override func noResponder(for eventSelector: Selector) {}
  }
  @MainActor private enum TermEvents {
    static func key(
      _ type: NSEvent.EventType = .keyDown, chars: String = "a", code: UInt16 = 0,
      flags: NSEvent.ModifierFlags = [], win: NSWindow? = nil
    ) throws -> NSEvent {
      try req(
        NSEvent.keyEvent(
          with: type, location: .zero, modifierFlags: flags,
          timestamp: win == nil ? 0 : ProcessInfo.processInfo.systemUptime,
          windowNumber: win?.windowNumber ?? 0, context: nil, characters: chars,
          charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code))
    }
    static func mouse(
      _ type: NSEvent.EventType, at loc: CGPoint = pnt(5, 5), flags: NSEvent.ModifierFlags = [],
      win: NSWindow? = nil
    ) throws -> NSEvent {
      try req(
        NSEvent.mouseEvent(
          with: type, location: loc, modifierFlags: flags,
          timestamp: win == nil ? 0 : ProcessInfo.processInfo.systemUptime,
          windowNumber: win?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1,
          pressure: type == .leftMouseUp ? 0 : 1))
    }
    static func flags(code: UInt16, flags: CGEventFlags) throws -> NSEvent {
      let evt = try req(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true))
      (evt.type, evt.flags) = (.flagsChanged, flags)
      return try req(NSEvent(cgEvent: evt))
    }
    static func scroll(_ deltaY: Int32, _ deltaX: Int32 = 0, at loc: CGPoint? = nil) throws
      -> NSEvent
    {
      let evt = try req(
        CGEvent(
          scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: deltaY,
          wheel2: deltaX, wheel3: 0))
      if let loc { evt.location = pnt(loc.x, try req(NSScreen.screens.first).frame.height - loc.y) }
      return try req(NSEvent(cgEvent: evt))
    }
  }
  @MainActor private struct NeverShownSurface {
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
      _ = (controller.feed(bytes), controller.render(.resetScreen), controller.feed(utf8(marker)))
      await Task.yield()
      return await wait { controller.visibleText().contains(marker) }
    }
  }
  @MainActor private func offscreen(
    _ view: NSView, _ wid: CGFloat = 600, _ hgt: CGFloat = 400, settle: TimeInterval? = 0
  ) -> OffscreenWindow<NSView> {
    let win = OffscreenWindow(view, width: wid, height: hgt)
    if let settle { win.settle(settle) }
    return win
  }
  extension OffscreenWindow {
    fileprivate func firstView<Val: NSView>(
      _ type: Val.Type, _ match: (Val) -> Bool = { _ in true }
    ) throws -> Val { try req(allViews.compactMap { $0 as? Val }.first(where: match)) }
    fileprivate func button(_ title: String) throws -> NSButton {
      try firstView(NSButton.self) { $0.title == title }
    }
    fileprivate func showsAll(_ texts: String...) throws -> Bool {
      try texts.allSatisfy { try shows($0) }
    }
    fileprivate var rowPoints: [CGPoint] {
      allViews.compactMap { $0 as? NSTableRowView }.map { $0.convert($0.bounds, to: host) }.sorted {
        $0.minY < $1.minY
      }.map(mid)
    }
    fileprivate func settingsMenu(_ suffix: String) throws -> NSMenu {
      try req(
        try firstView(NSPopUpButton.self) {
          $0.accessibilityIdentifier() == "settings.terminal-" + suffix
        }.menu)
    }
  }
  @MainActor private func settleWait<Content>(
    _ screen: OffscreenWindow<Content>, timeout: Duration = .seconds(5),
    _ check: () -> Bool = { false }
  ) async -> Bool {
    await wait(timeout: timeout) {
      screen.settle(0.005)
      return check()
    }
  }
  @MainActor private func openLinkAction(_ bytes: [UInt8], on ctl: TerminalSurfaceController)
    -> Bool
  {
    bytes.withUnsafeBytes { raw in
      var action = unsafe ghostty_action_s()
      unsafe action.tag = GHOSTTY_ACTION_OPEN_URL
      unsafe action.action.open_url.url = raw.baseAddress?.assumingMemoryBound(to: CChar.self)
      unsafe action.action.open_url.len = UInt(bytes.count)
      return unsafe ctl.handle(action: action)
    }
  }
  @MainActor @Observable private final class FocusPage {
    var surface: TerminalSurfaceController?
    var (isShown, isActive, showsSheet) = (true, true, false)
  }
  private final class FocusHost: NSView {
    let page: FocusPage
    private let (focus, watch) = (PageFocusView(frame: .zero), NativeObservation())
    private var terminal: SessionTerminalView?
    init(page: FocusPage) {
      self.page = page
      super.init(frame: .zero)
      addSubview(focus)
      watch.observe { [weak self] in self?.refresh() }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    private func refresh() {
      if let surf = page.surface {
        if let terminal {
          terminal.show(surf)
        } else {
          let view = SessionTerminalView(controller: surf)
          (view.frame, view.autoresizingMask, terminal) = (bounds, [.width, .height], view)
          addSubview(view)
        }
      } else {
        terminal?.removeFromSuperview()
        terminal = nil
      }
      focus.update(
        target: page.surface?.keyboardTarget, isShown: page.isShown, isActive: page.isActive)
      if page.showsSheet, let owner = unsafe window, owner.attachedSheet == nil {
        owner.beginSheet(makeTerminalWindow(NSView(), 200, 100, style: [.titled]))
      }
    }
  }
  @MainActor private final class ListActions {
    var (created, closed, selection) = ([] as [String], [] as [String], nil as String?)
  }
#else
  @MainActor @discardableResult private func mountSurface(
    _ ctl: TerminalSurfaceController, _ wid: CGFloat = 640, _ hgt: CGFloat = 360
  ) -> UIView {
    let rect = CGRect(x: 0, y: 0, width: wid, height: hgt)
    let win = UIView(frame: rect)
    win.addSubview(ctl.view)
    ctl.view.frame = rect
    ctl.view.layoutIfNeeded()
    return win
  }
  @MainActor private struct TouchSurface {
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
    func close() { _ = (view.stopMomentum(), screen.close()) }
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

@MainActor private final class FakeFrames {
  var (updated, shown, isInWindow) = (0, 0, true)
  var (fed, events) = ([] as [String], [] as [String])
  func pacer() -> TerminalOutputPacer {
    let probe = TerminalFrameProbe(
      updatedFrames: { self.updated }, shownFrames: { self.shown }, isInWindow: { self.isInWindow })
    return TerminalOutputPacer(
      probe: probe,
      feed: {
        self.fed.append(String(bytes: $0, encoding: .utf8) ?? "<bad>")
        self.events.append("feed")
      }, commit: { self.events.append("commit") })
  }
}

@Suite(.serialized) struct TerminalConfigAndHostileTests {
  private func configLines(_ app: TerminalAppearance, sysFont: String? = nil) -> Set<String> {
    Set(
      GhosttyConfigText.make(app, systemFontFamily: sysFont).split(separator: "\n").map(String.init)
    )
  }
  @Test func configGenerationPresetsLibghosttyAndSecurity() throws {
    let app = TerminalAppearance(
      fontFamily: "Menlo", fontSize: 14.5, colorScheme: .light, scrollback: .small,
      optionAsAlt: false, cursorBlink: false)
    let required: Set<String> = [
      "font-family = \"Menlo\"", "font-size = 14.5", "background = #fafafa",
      "minimum-contrast = 4.5", "scrollback-limit = 2000000", "macos-option-as-alt = false",
      "cursor-style-blink = false", "clipboard-read = deny", "clipboard-write = deny",
      "shell-integration = none",
    ]
    for preset in TerminalPreset.allCases {
      for scheme in TerminalColorScheme.allCases {
        let cand = TerminalAppearance(colorScheme: scheme, preset: preset)
        #expect(cand.palette.ansi.count == 16)
        try GhosttyRuntime.validate(cand)
      }
    }
    var presetApp = TerminalAppearance(fontFamily: "Menlo", fontSize: 17, colorScheme: .light)
    presetApp.applyPreset(.nord)
    let nordOK = presetApp.fontFamily == "Menlo" && presetApp.effectiveColorScheme == .dark
    presetApp.applyPreset(.ghostty)
    var col = TerminalAppearance(customConfig: "palette = 10=#abcdef\npalette=1=#fffaaa")
    col.setColorHex("#AABBCC", for: .ansi(1))
    let setCol = col.colorHex(.ansi(1)) == "#aabbcc" && col.colorHex(.ansi(10)) == "#abcdef"
    _ = try (GhosttyRuntime.validate(col), col.setColorHex(nil, for: .ansi(1)))
    let custom = "font-size = 18\nbackground = #112233\npalette = 2=#001122\ncursor-style = bar"
    let cfg = unsafe try GhosttyRuntime.makeConfig(.init(preset: .nord, customConfig: custom))
    defer { unsafe ghostty_config_free(cfg) }
    var (fontSize, contrast): (Float, Double) = (0, 0)
    var (bgColor, pal) = (ghostty_config_color_s(), ghostty_config_palette_s())
    let gotSize = unsafe ghostty_config_get(cfg, &fontSize, "font-size", 9)
    let gotContrast = unsafe ghostty_config_get(cfg, &contrast, "minimum-contrast", 16)
    let gotBG = unsafe ghostty_config_get(cfg, &bgColor, "background", 10)
    let gotPal = unsafe ghostty_config_get(cfg, &pal, "palette", 7)
    let inj = configLines(.init(fontFamily: "Menlo\nclipboard-write = allow"))
    var badHex = TerminalAppearance()
    badHex.setColorHex("#112233\ncommand = test", for: .background)
    badHex.setColorHex("#112233", for: .ansi(16))
    chk(
      required.isSubset(of: configLines(app, sysFont: "SF Mono")), nordOK,
      presetApp.fontFamily == "Monaco", presetApp.fontSize == 12, !presetApp.cursorBlink, setCol,
      col.colorHex(.ansi(1)) == "#b43c2a", gotSize, fontSize == 18, gotContrast, contrast == 4.5,
      gotBG, bgColor.r == 0x11, bgColor.b == 0x33, gotPal, pal.colors.2.g == 0x11,
      configLines(.init(fontFamily: "Me\"nlo\"\"")).contains("font-family = \"Menlo\""),
      !inj.contains("clipboard-write = allow"),
      !configLines(.init(fontSize: .nan)).contains { $0.hasPrefix("font-size") },
      badHex.customConfig.isEmpty)
    for dir in [
      "command = t", "initial-command = t", "input = raw:t", "config-file = f", "theme = o",
      "clipboard-read = allow", "clipboard-write = allow", "\u{feff}command = t",
      "font-size = 12\u{0}x", "#" + String(repeating: "a", count: 4_094),
    ] { #expect(bad(GhosttyError.self, try GhosttyRuntime.validate(.init(customConfig: dir)))) }
  }
  @Test func keyCodesPixelsPreferencesAndMomentum() throws {
    let (pix, suite) = (TerminalSurfaceController.pixels, "TerminalPrefs.\(UUID())")
    let defs = try req(UserDefaults(suiteName: suite))
    defs.removePersistentDomain(forName: suite)
    defer { defs.removePersistentDomain(forName: suite) }
    let base = TerminalAppearance(fontSize: 13, colorScheme: .light)
    var edited = TerminalPreferences.load(over: base, defaults: defs)
    edited.applyPreset(.ghostty)
    (edited.fontFamily, edited.fontSize) = ("Menlo", 17)
    (edited.scrollback, edited.customConfig) = (.large, "foreground = #c0c0c0")
    TerminalPreferences.save(edited, defaults: defs)
    let savedOK = TerminalPreferences.load(over: base, defaults: defs) == edited
    edited.fontFamily = nil
    TerminalPreferences.save(edited, defaults: defs)
    let clearedFam = defs.object(forKey: TerminalPreferences.fontFamilyKey) == nil
    for (stored, exp): (String, TerminalColorScheme) in [("dark", .dark), ("sepia", .light)] {
      defs.set(stored, forKey: TerminalThemeMode.key)
      #expect(TerminalPreferences.load(over: base, defaults: defs).colorScheme == exp)
    }
    let merged = TerminalPreferences.merge(
      .init(fontSize: 20, colorScheme: .light), into: .init(fontSize: 13, colorScheme: .dark))
    defs.removePersistentDomain(forName: suite)
    let clean = TerminalAppearance()
    for (key, bads): (String, [Any]) in [
      (TerminalPreferences.fontSizeKey, ["13", Double.nan, 7.99, 32.01]),
      (TerminalPreferences.scrollbackKey, ["2000000", -1, 2_000_001]),
    ] {
      for badVal in bads {
        defs.set(badVal, forKey: key)
        #expect(TerminalPreferences.load(over: clean, defaults: defs) == clean)
      }
      defs.removeObject(forKey: key)
    }
    let step = 1.0 / 120
    for speed: CGFloat in [900, -900] {
      var (mom, dist, time) = (TerminalMomentum(velocity: speed), CGFloat(0), 0.0)
      for idx in 0..<180 where !mom.isFinished {
        time += Double(idx.isMultiple(of: 2) ? 1 : 2) * step
        dist += mom.step(timestamp: idx == 0 ? 0 : time - step, target: time)
      }
      let exp = (abs(speed) - 20) * 0.94 / (60 * 0.06)
      chk(mom.isFinished, dist.sign == speed.sign, abs(abs(dist) - exp) < 1e-8)
    }
    var mom = TerminalMomentum(velocity: 800)
    let first = mom.step(timestamp: 0, target: 0.01)
    let stale = mom.step(timestamp: 5, target: 5.01)
    chk(
      HIDKeyCodes.macKeyCode[0x04] == 0x00, HIDKeyCodes.macKeyCode[0x29] == 0x35,
      TerminalKey.allCases.filter { $0 != .character }.allSatisfy {
        HIDKeyCodes.macKeyCode.values.contains($0.macKeyCode)
      }, pix(100.4, 2) == 201, pix(1e12, 2) == UInt32.max,
      ([0, .nan, .infinity] as [CGFloat]).allSatisfy { pix($0, 2) == nil }, savedOK, clearedFam,
      TerminalThemeMode(stored: "DARK") == .auto, merged.fontSize == 20,
      merged.colorScheme == .dark, TerminalMomentum(velocity: 60).isFinished, first > 0, stale == 0,
      mom.isFinished)
  }
  @Test func outputPacerLinksEchoShellAndRecordings() async throws {
    let (output, cont) = AsyncStream.makeStream(of: TerminalOutput.self)
    let full = [UInt8](repeating: 0x61, count: TerminalOutput.deliveryLimit)
    let suffix = utf8("end")
    for chunk: TerminalOutput in [.bytes([1]), .bytes(full + suffix), .resetScreen] {
      cont.yield(chunk)
    }
    cont.finish()
    var (delivered, pauses) = ([] as [TerminalOutput], [] as [Int])
    await TerminalOutput.deliver(output) {
      pauses.append(delivered.count)
    } render: {
      delivered.append($0)
    }
    func heldPacer() -> (FakeFrames, TerminalOutputPacer) {
      let box = FakeFrames()
      let pacer = box.pacer()
      pacer.submit(utf8("a"))
      box.updated += 1
      return (box, pacer)
    }
    let (frames, pacer) = heldPacer()
    _ = (pacer.submit(utf8("b")), pacer.submit(utf8("c")))
    let heldOK = frames.fed == ["a"] && pacer.pending == utf8("bc")
    let pending = try req(pacer.pendingFrame)
    frames.shown += 1
    await pending.value
    let (det, detPacer) = heldPacer()
    detPacer.submit(utf8("b"))
    det.isInWindow = false
    try await Task.sleep(for: .milliseconds(10))
    let (stuck, stuckPacer) = heldPacer()
    let started = ContinuousClock.now
    stuckPacer.submit(utf8("b"))
    let flushed = await wait { stuck.fed == ["a", "b"] }
    let elapsed = ContinuousClock.now - started
    func shellOut(_ input: [UInt8]) async -> String {
      let shell = EchoTerminalConnection(prompt: "$ ", banner: "hi")
      var out = shell.output.makeAsyncIterator()
      shell.start()
      _ = await out.next()
      shell.send(input)
      var text: [UInt8] = []
      while !lossyUTF8(text).hasSuffix("$ "), case .bytes(let bytes) = await out.next() {
        text += bytes
      }
      return lossyUTF8(text)
    }
    for (raw, needle): ([UInt8], String) in [
      (utf8("help\r"), "commands:"), (utf8("\(esc)[1;5Aa\(esc)OPb\r"), "echo: ab"),
      (utf8("ab\u{15}c\r"), "echo: c"), (utf8("ab\u{3}"), "ab^C"),
      ([0xFF, 0xC0, 0x80, 0x0D], "echo: \u{FFFD}"),
    ] { #expect(await shellOut(raw).contains(needle)) }
    let good = #"{"direction":"recv","kind":"binary","base64":"YQ=="}"#
    let bads = ["not json", good + "\n{", #"{"direction":"recv","kind":"binary","base64":"%%"}"#]
    let replay = try ReplayTerminalConnection(
      jsonl:
        #"{"direction":"send","kind":"x"}\#("\n")\#(good)\#("\n"){"direction":"recv","kind":"binary","base64":"Yg=="}"#
    )
    var iter = replay.output.makeAsyncIterator()
    replay.start()
    let got = [await iter.next(), await iter.next()]
    replay.stop()
    chk(
      pauses == [1, 2], delivered == [.bytes([1]), .bytes(full), .bytes(suffix), .resetScreen],
      heldOK, frames.fed == ["a", "bc"], frames.events == ["feed", "commit", "feed"],
      TerminalOutputPacer.leavesSynchronizedOutputOn(utf8("\(esc)[?2026h"), from: false),
      !TerminalOutputPacer.leavesSynchronizedOutputOn(utf8("\(esc)c"), from: true),
      det.fed == ["a", "b"], flushed, elapsed >= TerminalOutputPacer.longestHold,
      TerminalLinks.allowedSchemes == ["http", "https", "mailto"],
      ["", "file:///etc/passwd", "javascript:alert(1)", "omnigent://s/1", "\u{0}"].allSatisfy {
        !TerminalLinks.open($0)
      }, lossyUTF8([0xFF]) == "\u{FFFD}", lossyUTF8([0x61, 0xC3]) == "a\u{FFFD}",
      try bads.allSatisfy {
        bad(ReplayTerminalConnection.RecordingError.self, try ReplayTerminalConnection(jsonl: $0))
      }, got == [.bytes([0x61]), .bytes([0x62])], replay.state == .closed(.stopped))
  }
  #if os(macOS)
    @Test func hostileSequencesParserMailboxAndCreationFailures() async throws {
      let term = "\(esc)\\"
      let sequences = [
        "\(esc)[99999999999999999999;99999999999999999999H\(esc)[-1;-1H\(esc)[99;1r",
        "\(esc)[999999999L" + "\(esc)[" + String(repeating: "1;", count: 5_000) + "m",
        "\(esc)[?1049h\(esc)[?1049l" + String(repeating: "\(esc)[>1u", count: 200),
        "\(esc)]2;" + String(repeating: "T", count: 20_000) + term, "\(esc)]2;unterminated", term,
        "\(esc)]8;id=;file:///etc/passwd\(term)x\(esc)]8;;\(term)\(esc)_Ga=T,f=100;!!!!\(term)",
        "e" + String(repeating: "\u{0301}", count: 2_000) + "\u{202E}abc\u{202C}"
          + String(repeating: "\u{0}", count: 4_000),
        "\(esc)c\(esc)[!p\(esc)[3J\(esc)[2J\(esc)[>c\(esc)[6n",
      ]
      let surface = try NeverShownSurface()
      #expect(await surface.ready())
      for (idx, seq) in sequences.enumerated() {
        #expect(await surface.survives(utf8(seq), marker: "alive-\(idx)"))
      }
      surface.controller.feed(utf8("\(esc)]2;") + [0x61, 0xFF, 0xC0, 0x62] + utf8(term))
      let survived = await surface.survives([], marker: "after-invalid-title")
      for byte in utf8("\(esc)[38;2;1;2;3m界\(esc)]2;title\(term)") {
        _ = await (surface.controller.feed([byte]), Task.yield())
      }
      let titled = await wait { surface.controller.title == "title" }
      let box = GhosttyParserMailbox()
      let reqOK = box.requestTick() && !box.requestTick()
      var passes = 0
      box.waitForParser {
        passes += 1
        if passes == 1 { #expect(!box.requestTick()) } else { box.finish() }
      }
      let (conn, holder) = (EchoTerminalConnection(), TerminalControllerHolder())
      holder.load(EchoTerminalConnection()) { _ throws(GhosttyError) in throw .surfaceCreationFailed
      }
      let failed = if case .failure(.surfaceCreationFailed) = holder.result { true } else { false }
      chk(
        survived, surface.controller.title == nil, titled, reqOK, passes == 2,
        !box.takeScheduledTick(), box.requestTick(), box.takeScheduledTick(), conn.state == .idle,
        failed)
      #expect(throws: GhosttyError.self) {
        let cfg = try unsafe GhosttyRuntime.makeConfig(text: "no-such-setting = 1\n")
        unsafe ghostty_config_free(cfg)
      }
      #expect(throws: GhosttyError.appCreationFailed) {
        _ = unsafe try GhosttyRuntime(appearance: .system()) { _, _ in nil }
      }
      #expect(throws: GhosttyError.surfaceCreationFailed) {
        _ = unsafe try TerminalSurfaceController(connection: conn, runtime: nil) { _, _ in nil }
      }
    }
  #endif
}

@Suite(.serialized) struct TerminalSurfaceAndInputTests {
  @Test func echoRoundTripInputModesTUIsAndLocalLaunch() async throws {
    let conn = EchoTerminalConnection()
    let ctl = try TerminalSurfaceController(connection: conn)
    _ = mountSurface(ctl)
    let bannerOK = await wait { ctl.visibleText().contains("Omnigent echo shell") }
    chk(
      bannerOK, ctl.state == .attached(readOnly: false), ctl.gridSize != nil,
      conn.sizes.last == ctl.gridSize)
    _ = (ctl.type("echo round-trip"), ctl.press(.enter))
    let echoed = await wait { ctl.visibleText().contains("round-trip\n") }
    let recvOK = lossyUTF8(conn.received) == "echo round-trip\r"
    conn.emit(utf8("\r\n\(esc)[0;2mqueued hint\(esc)[0m typed"))
    let styled = await wait {
      ctl.styledScreenTail()?.contains("\(esc)[2mqueued hint\(esc)[0m typed") == true
    }
    ctl.press(.arrowUp)
    let upOK = await wait { conn.received.suffix(3) == utf8("\(esc)[A") }
    for (seq, suffix, act) in [
      ("\(esc)[?1h", "\(esc)OA", { ctl.press(.arrowUp) } as () -> Void),
      ("\(esc)[>1u", "\(esc)[27u", { ctl.press(.escape) }),
      ("\(esc)[<u\(esc)[?2004h", "\(esc)[200~pasted\(esc)[201~", { ctl.paste("pasted") }),
    ] {
      _ = try await (conn.emit(utf8(seq)), Task.sleep(for: .milliseconds(100)), act())
      let exp = utf8(suffix)
      #expect(await wait { conn.received.suffix(exp.count) == exp })
    }
    let (cols, rows) = (ctl.gridSize?.columns ?? 80, ctl.gridSize?.rows ?? 24)
    conn.emit(utf8(TerminalDemoContent.harnessTUI(columns: cols, rows: rows)))
    let inTUI = await wait { ctl.visibleText().contains("Harness TUI demo") }
    conn.emit(utf8(TerminalDemoContent.leaveHarnessTUI))
    let leftTUI = await wait { ctl.visibleText().contains("echo shell") }
    _ = (ctl.render(.resetScreen), conn.emit(utf8("seed after reconnect")))
    let seeded = await wait { ctl.visibleText().contains("seed after reconnect") }
    let replay = try TerminalSurfaceController(
      connection: ReplayTerminalConnection.recordedReplTUI())
    _ = mountSurface(replay, 900, 560)
    let replOK = await wait { replay.visibleText().contains("Choose your theme") }
    chk(
      echoed, recvOK, styled, upOK, inTUI, leftTUI, seeded,
      !ctl.visibleText().contains("echo shell"), replOK)
    #if os(macOS)
      var (exitCode, title) = (nil as UInt32?, nil as String?)
      let script =
        "test -t 0 && test -t 1 && test -r /dev/tty || exit 1\necho 'Select region'\n"
        + "read -r r </dev/tty\necho \"Selected: $r\"\nprintf '\\033]2;remote-machine\\007'\nexit 7"
      let local = try TerminalSurfaceController(localScript: script) { evt in
        switch evt {
        case .title(let val): title = val
        case .exited(let code): exitCode = code
        }
      }
      let win = mountSurface(local)
      defer { win.close() }
      try #require(await wait { local.visibleText().contains("Select region") })
      _ = (local.type("west"), local.press(.enter))
      let selOK = await wait { local.visibleText().contains("Selected: west") }
      _ = await wait { exitCode != nil }
      chk(selOK, title == "remote-machine", exitCode == 7)
    #endif
  }

  #if os(macOS)
    @Test func preSizeBufferingStateTransitionsResizesAndConfigUpdates() async throws {
      let held = try TerminalSurfaceController(connection: EchoTerminalConnection())
      held.render(.resetScreen)
      held.render(.bytes(utf8("\(esc)[H\(esc)[2Jseeded screen\r\n")))
      let unSized = held.gridSize == nil && !held.visibleText().contains("seeded screen")
      held.resize(points: dim(640, 360), scale: 2)
      let seededOK = await wait { held.visibleText().contains("seeded screen") }
      let qConn = EchoTerminalConnection(prompt: "ready")
      let queued = try TerminalSurfaceController(connection: qConn)
      queued.render(.resetScreen)
      queued.render(.bytes(utf8("\(esc)[18;1H❯ queued input\r\nctrl+x ctrl+s to send now")))
      let screen = try req(queued.styledScreenTailForQueue())
      let preResize =
        queued.styledScreenTail() == nil && screen.contains("queued input") && qConn.sizes.isEmpty
      queued.resize(points: dim(960, 640), scale: 2)
      let matchTail = queued.styledScreenTailForQueue() == queued.styledScreenTail()
      qConn.simulateDrop()
      let bounded = try TerminalSurfaceController(connection: EchoTerminalConnection())
      bounded.heldOutputLimit = 16
      bounded.render(.bytes(utf8("held")))
      let heldEmpty = bounded.visibleText().isEmpty
      bounded.render(.bytes(utf8(" then parsed past the limit")))
      let surface = try NeverShownSurface()
      let (ctl, conn) = (surface.controller, surface.connection)
      let ready = await surface.ready()
      conn.simulateDrop()
      let dropped = await wait { !ctl.state.acceptsInput }
      conn.simulateFailure(TerminalFailure(message: "nope"))
      let failed = await wait { ctl.state == .failed(TerminalFailure(message: "nope")) }
      conn.simulateExit()
      let exited = await wait { ctl.visibleText().contains("process exited") }
      conn.start()
      let reatt = await wait { ctl.state == .attached(readOnly: false) }
      let before = ctl.gridSize
      for (pts, scale): (CGSize, CGFloat) in [
        (.zero, 2), (dim(.nan, 10), 2), (dim(-480, -240), -2),
      ] {
        ctl.resize(points: pts, scale: scale)
        #expect(ctl.gridSize == before)
      }
      ctl.resize(points: dim(1, 1), scale: 1)
      let tinyOK = await surface.survives(utf8("wrap"), marker: "x")
      chk(
        unSized, seededOK, preResize, matchTail, queued.styledScreenTailForQueue() == nil,
        heldEmpty, bounded.visibleText().contains("held then parsed past the limit"), ready,
        dropped, failed, exited, reatt, tinyOK)
    }

    @Test func offscreenKeyboardChordsIMEAndMouse() async throws {
      let surface = try NeverShownSurface()
      let (ctl, conn, view) = (surface.controller, surface.connection, surface.view)
      let ready = await surface.ready()
      view.keyDown(with: try TermEvents.key())
      let gotA = await wait { conn.received == [0x61] }
      view.keyUp(with: try TermEvents.key(.keyUp))
      view.keyDown(with: try TermEvents.key(chars: "\u{F700}", code: 0x7E))
      let gotUp = await wait { conn.received.suffix(3) == utf8("\(esc)[A") }
      view.keyDown(with: try TermEvents.key(chars: "\u{3}", code: 8, flags: .control))
      let gotCtrlC = await wait { conn.received.last == 0x03 }
      let allMods: NSEvent.ModifierFlags = [.shift, .control, .option, .command]
      let gKey = unsafe try TermEvents.key(flags: allMods).ghosttyKeyEvent(GHOSTTY_ACTION_PRESS)
      let puaChars = try TermEvents.key(chars: "\u{F8FF}").ghosttyCharacters
      let selAll = try TermEvents.key(chars: "a", code: 0, flags: .command)
      let preFocus = view.performKeyEquivalent(with: selAll)
      let focused = surface.window.makeFirstResponder(view)
      let didSel = view.performKeyEquivalent(with: selAll)
      let hasSel = await wait { ctl.hasSelection }
      for (chr, code, flg) in [
        ("q", UInt16(12), NSEvent.ModifierFlags.command), ("t", 17, .command),
        ("f", 3, [.command, .shift]),
      ] {
        #expect(
          !view.performKeyEquivalent(with: try TermEvents.key(chars: chr, code: code, flags: flg)))
      }
      for (chr, code): (String, UInt16) in [("c", 8), ("v", 9), ("f", 3), ("=", 24), ("0", 29)] {
        #expect(view.isBinding(try TermEvents.key(chars: chr, code: code, flags: .command)))
      }
      let (none, range) = (rng(NSNotFound, 0), rng(0, 1))
      for item: Any in ["a", NSAttributedString(string: "b"), 7] {
        view.insertText(item, replacementRange: none)
      }
      let gotAB = await wait { conn.received.suffix(2) == utf8("ab") }
      view.setMarkedText("かな", selectedRange: range, replacementRange: none)
      let rect = unsafe view.firstRect(forCharacterRange: range, actualRange: nil)
      let markedOK = view.hasMarkedText() && view.markedText.string == "かな" && rect.height >= 1
      _ = (view.unmarkText(), ctl.feed(utf8("\(esc)[?1000h\(esc)[?1003h\(esc)[?1006h")))
      try await Task.sleep(for: .milliseconds(100))
      view.mouseDown(with: try TermEvents.mouse(.leftMouseDown))
      view.mouseUp(with: try TermEvents.mouse(.leftMouseUp))
      view.rightMouseDown(with: try TermEvents.mouse(.rightMouseDown))
      view.rightMouseUp(with: try TermEvents.mouse(.rightMouseUp))
      let gotMouse = await wait {
        lossyUTF8(conn.received).contains("[<0;") && lossyUTF8(conn.received).contains("[<2;")
      }
      view.mouseMoved(with: try TermEvents.mouse(.mouseMoved, at: pnt(.nan, .nan)))
      for delta: Int32 in [1, -1, .max, .min] {
        view.scrollWheel(with: try TermEvents.scroll(delta, delta))
      }
      let alive = await surface.survives([], marker: "after-mouse")
      let modsNZ = unsafe gKey.mods.rawValue != 0
      chk(
        ready, gotA, gotUp, gotCtrlC, ghosttyMods([]).rawValue == GHOSTTY_MODS_NONE.rawValue,
        modsNZ, puaChars == nil, !preFocus, focused, didSel, hasSel, gotAB,
        markedOK, !view.hasMarkedText(), view.selectedRange().location == NSNotFound, gotMouse,
        alive)
    }

    @Test func windowedSelectionResizeScrollChordsAndSearch() async throws {
      _ = (SystemSideEffects.install(), SystemSideEffects.reset())
      let conn = EchoTerminalConnection(prompt: "$ ", banner: "ready")
      let ctl = try TerminalSurfaceController(connection: conn)
      let screen = offscreen(SessionTerminalView(controller: ctl), 480, 240, settle: nil)
      screen.window.makeFirstResponder(nil)
      defer { screen.close() }
      func ghosttyGrid() -> TerminalGridSize? {
        guard let surf = unsafe ctl.surface else { return nil }
        let size = unsafe ghostty_surface_size(surf)
        return TerminalGridSize(columns: Int(size.columns), rows: Int(size.rows))
      }
      func chord(_ chars: String, _ code: UInt16) throws -> Bool {
        let evt = try TermEvents.key(chars: chars, code: code, flags: .command, win: screen.window)
        let ok = screen.window.performKeyEquivalent(with: evt)
        screen.settle(0.02)
        return ok
      }
      let ready = await settleWait(screen) { ctl.visibleText().contains("ready") }
      screen.window.makeKey()
      for (type, pos): (NSEvent.EventType, CGPoint) in [
        (.leftMouseDown, pnt(3, 8)), (.leftMouseDragged, pnt(240, 8)), (.leftMouseUp, pnt(240, 8)),
      ] {
        let winPt = screen.host.convert(pos, to: nil)
        screen.window.sendEvent(try TermEvents.mouse(type, at: winPt, win: screen.window))
      }
      let gotSel = await settleWait(screen) { ctl.hasSelection }
      let menu = try req(try screen.contextMenu(at: pnt(100, 100)))
      let copyItem = try req(menu.items.first { $0.title == "Copy" })
      let copied = ctl.view.tryToPerform(try req(copyItem.action), with: copyItem)
      screen.settle()
      let clip = SystemSideEffects.pasteboard.string(forType: .string)?.trimmingCharacters(
        in: .whitespacesAndNewlines)
      let inside = pnt(100, 100)
      try screen.click(inside)
      let before = try req(conn.sizes.last)
      screen.window.setContentSize(dim(800, 480))
      let didResize = await settleWait(screen) { conn.sizes.last != before }
      let resized = try req(conn.sizes.last)
      ctl.feed(utf8((1...200).map { "line-\($0)\r\n" }.joined()))
      let fed200 = await settleWait(screen) { ctl.visibleText().contains("line-200") }
      func firstNum() -> Int? {
        ctl.visibleText().split(separator: "\n").first { $0.hasPrefix("line-") }.flatMap {
          Int($0.dropFirst(5))
        }
      }
      let (newest, winPt) = (try req(firstNum()), screen.host.convert(inside, to: nil))
      screen.window.sendEvent(try TermEvents.scroll(300, at: winPt))
      let scrolledUp = await settleWait(screen) { (firstNum() ?? newest) < newest }
      screen.window.sendEvent(try TermEvents.scroll(-100_000, at: winPt))
      let scrolledDn = await settleWait(screen) { ctl.visibleText().contains("line-200") }
      let zoomIn = try chord("=", 24)
      let zoomed = await settleWait(screen) {
        guard let grid = ghosttyGrid() else { return false }
        return grid != resized && grid.columns <= resized.columns && grid.rows <= resized.rows
      }
      let zoomReset = try chord("0", 29)
      let restored = await settleWait(screen) { ghosttyGrid() == resized }
      let openFind = try chord("f", 3)
      let foundBar = await settleWait(screen) { ctl.search != nil }
      ctl.updateSearch("line-19")
      let hasMatches = await settleWait(screen) { (ctl.search?.total ?? 0) >= 2 }
      let next1 = try chord("g", 5)
      let hasSel = await settleWait(screen) { ctl.search?.selected != nil }
      chk(
        ready, !ctl.perform("nonsense"), gotSel, copied, clip == "ready", didResize,
        screen.window.firstResponder === ctl.view, resized.columns > before.columns,
        resized == ghosttyGrid(), fed200, scrolledUp, scrolledDn, zoomIn, zoomed, zoomReset,
        restored, openFind, foundBar, hasMatches, next1, hasSel)
    }

    @Test func clipboardLinksOsc52BellAndSecurityCallbacks() async throws {
      let surface = try NeverShownSurface()
      let (ctl, conn, view) = (surface.controller, surface.connection, surface.view)
      let ready = await surface.ready()
      SystemSideEffects.reset()
      SystemSideEffects.pasteboard.setString("first\nsecond", forType: .string)
      view.paste(nil)
      let pastedIn = await wait { conn.received == utf8("first\rsecond") }
      ctl.render(.clipboardWrite("\u{0}\n👩‍👩‍👧‍👦"))
      let hadClip = ctl.pendingClipboard?.text == "\u{0}\n👩‍👩‍👧‍👦"
      ctl.declinePendingClipboard()
      var routed: [URL] = []
      let opener = TerminalLinkOpener {
        routed.append($0)
        return false
      }
      ctl.remoteCopied("secret", policy: .ask)
      let screen = offscreen(SessionTerminalView(controller: ctl, opener: opener), 460, 160)
      defer { screen.close() }
      try screen.click(try screen.button("Copy"))
      let pasted = SystemSideEffects.pasteboard.string(forType: .string)
      let clearedClip = ctl.pendingClipboard == nil && pasted == "secret"
      ctl.remoteCopied("blocked", policy: .block)
      let blockedErr = ctl.lastError?.contains("blocked") == true
      _ = (ctl.clearError(), SystemSideEffects.reset())
      let badLinks =
        !openLinkAction([0xFF, 0xFE], on: ctl) && !openLinkAction(utf8("file:///tmp/e"), on: ctl)
      let goodLink = openLinkAction(utf8("https://example.com/page"), on: ctl)
      let hadErr = await wait { ctl.lastError?.contains("could not be opened") == true }
      let plain = try NeverShownSurface()
      let plainReady = await plain.ready()
      let printed = await plain.survives([], marker: "https://example.com/printed")
      SystemSideEffects.reset()
      let pos = pnt(80, 224)
      plain.view.flagsChanged(with: try TermEvents.flags(code: 0x37, flags: .maskCommand))
      plain.view.mouseDown(with: try TermEvents.mouse(.leftMouseDown, at: pos, flags: .command))
      plain.view.mouseUp(with: try TermEvents.mouse(.leftMouseUp, at: pos, flags: .command))
      let clicked = await wait {
        SystemSideEffects.record.openedURLs.map(\.absoluteString) == ["https://example.com/printed"]
      }
      SystemSideEffects.pasteboard.setString("secret", forType: .string)
      let cfg = unsafe try req(ghostty_config_new())
      defer { unsafe ghostty_config_free(cfg) }
      "clipboard-read = ask\n".withCString {
        unsafe ghostty_config_load_string(cfg, $0, 21, "test")
      }
      unsafe ghostty_config_finalize(cfg)
      unsafe plain.controller.apply(config: cfg, colorScheme: .dark)
      plain.connection.emit(utf8("\(esc)]52;c;?\u{07}"))
      let refused = await wait { plain.controller.lastError?.contains("refused") == true }
      var rings = 0
      plain.view.ringBell = { rings += 1 }
      plain.connection.emit([0x07])
      let rang = await wait { rings == 1 }
      let offMain = await Task.detached {
        ghosttyReadClipboard(nil, GHOSTTY_CLIPBOARD_STANDARD, nil)
      }.value
      chk(
        ready, pastedIn, hadClip, clearedClip, blockedErr, badLinks, goodLink, hadErr,
        routed.map(\.absoluteString) == ["https://example.com/page"], plainReady, printed, clicked,
        refused, rang, !offMain, !lossyUTF8(plain.connection.received).contains("c2VjcmV0"))
    }

    @Test func keyboardFocusLifecycleMovedTargetAndListKeys() async throws {
      SystemSideEffects.install()
      let page = FocusPage()
      let ctl = try TerminalSurfaceController(
        connection: EchoTerminalConnection(prompt: "$ ", banner: "ready"))
      page.surface = ctl
      let screen = offscreen(FocusHost(page: page), settle: nil)
      screen.window.makeFirstResponder(nil)
      defer { screen.close() }
      let gotFocus = await settleWait(screen) { screen.window.firstResponder === ctl.view }
      page.isShown = false
      _ = await settleWait(screen, timeout: .milliseconds(100))
      let lostFocus = screen.window.firstResponder === screen.window
      page.isShown = true
      let restored = await settleWait(screen) { screen.window.firstResponder === ctl.view }
      let sheetPage = FocusPage()
      let sheetWin = offscreen(FocusHost(page: sheetPage), settle: nil)
      sheetWin.window.makeFirstResponder(nil)
      defer { sheetWin.close() }
      sheetPage.showsSheet = true
      let hasSheet = await settleWait(sheetWin) { sheetWin.window.attachedSheet != nil }
      sheetPage.surface = try TerminalSurfaceController(connection: EchoTerminalConnection())
      _ = await settleWait(sheetWin, timeout: .milliseconds(250))
      final class TypingView: NSView { override var acceptsFirstResponder: Bool { true } }
      let orig = offscreen(NSView(), 300, 200, settle: nil)
      let other = offscreen(NSView(), 300, 200, settle: nil)
      defer { for win in [orig, other] { win.close() } }
      let (owner, target) = (PageFocusView(), TypingView())
      _ = (orig.host.addSubview(owner), orig.host.addSubview(target))
      owner.update(target: target, isShown: true, isActive: true)
      _ = (target.removeFromSuperview(), other.host.addSubview(target))
      _ = await settleWait(other, timeout: .milliseconds(200))
      let movedOK =
        other.window.firstResponder !== target && other.window.makeFirstResponder(target)
      owner.update(target: target, isShown: false, isActive: false)
      let arrow = try TermEvents.key(chars: "\u{F701}", code: 0x7D)
      let ctrlTab = try TermEvents.key(chars: "\t", code: 0x30, flags: .control)
      let focusReq = TerminalFocusRequest()
      focusReq.begin(after: ctrlTab)
      let pending = focusReq.isPending && !focusReq.complete(NSView())
      focusReq.cancel()
      chk(
        gotFocus, lostFocus, restored, hasSheet, sheetWin.window.firstResponder === sheetWin.window,
        movedOK, other.window.firstResponder === target, pending, !focusReq.isPending,
        TerminalFocusRequest.movesThroughList(arrow),
        !TerminalFocusRequest.movesThroughList(ctrlTab))
    }
  #endif
}

#if os(macOS)
  @Suite(.serialized) struct TerminalMacUITests {
    private func listScreen(
      items: [TerminalListItem], canEdit: Bool = true, error: String? = nil,
      actions: ListActions = ListActions()
    ) -> OffscreenWindow<NSView> {
      _ = (SystemSideEffects.install(), SystemSideEffects.reset())
      let view = TerminalListView(
        items: items, shellChoices: ["zsh", "bash"], canEdit: canEdit, errorMessage: error,
        selection: NativeValue(get: { actions.selection }, set: { actions.selection = $0 }),
        onCreate: { actions.created.append($0) }, onClose: { actions.closed.append($0) })
      return offscreen(view, 500, 400)
    }
    @Test func terminalListAndNewMenu() throws {
      let shell = TerminalListItem(
        id: "terminal_zsh", title: "zsh · one", status: .active, isAgentTerminal: false)
      let agent = TerminalListItem(
        id: "terminal_agent", title: "agent · two", status: .idle, isAgentTerminal: true)
      let empty = listScreen(items: [], error: "could not load")
      defer { empty.close() }
      let actions = ListActions()
      let screen = listScreen(items: [shell, agent], actions: actions)
      defer { _ = (screen.close(), SystemSideEffects.answer()) }
      let shellMenu = try req(try screen.contextMenu(at: screen.rowPoints[0]))
      SystemSideEffects.answer(alert: .alertSecondButtonReturn)
      _ = try (screen.choose("Close Terminal", in: shellMenu), screen.settle())
      let keptOpen = actions.closed.isEmpty
      _ = try (SystemSideEffects.answer(), screen.choose("Close Terminal", in: shellMenu))
      screen.settle()
      let agentMenu = try screen.contextMenu(at: screen.rowPoints[1])
      let readOnly = listScreen(items: [shell], canEdit: false)
      defer { readOnly.close() }
      let roMenu = try readOnly.contextMenu(at: readOnly.rowPoints[0])
      var created: [String] = []
      let newWin = offscreen(
        NewTerminalMenu(shellChoices: ["zsh", "bash"]) { created.append($0) }, 200, 60)
      defer { newWin.close() }
      let menu = try req(try newWin.firstView(NSPopUpButton.self).menu)
      try newWin.choose("bash", in: menu)
      try chk(
        empty.showsAll("No terminals yet.", "could not load"),
        screen.showsAll("zsh · one", "agent · two"), keptOpen, actions.closed == ["terminal_zsh"],
        agentMenu?.items.contains { $0.title == "Close Terminal" } != true,
        roMenu?.items.contains { $0.title == "Close Terminal" } != true,
        menu.items.map(\.title).filter { !$0.isEmpty }.suffix(2) == ["zsh", "bash"],
        created == ["bash"])
    }
    @Test func terminalSettingsControlsAndPaletteEditor() async throws {
      let runtime = try GhosttyRuntime.shared()
      let prevApp = runtime.appearance
      let keys = [
        TerminalPreferences.presetKey, TerminalPreferences.customConfigKey, TerminalThemeMode.key,
        TerminalPreferences.fontSizeKey, TerminalPreferences.fontFamilyKey,
        TerminalPreferences.scrollbackKey, TerminalPreferences.optionAsAltKey,
        TerminalPreferences.cursorBlinkKey, TerminalPreferences.smoothScrollingKey,
        TerminalClipboardPolicy.key,
      ]
      let prevVals = keys.map { ($0, UserDefaults.standard.object(forKey: $0)) }
      defer {
        try? runtime.update(appearance: prevApp)
        for (key, val) in prevVals { UserDefaults.standard.set(val, forKey: key) }
      }
      SystemSideEffects.install()
      let screen = offscreen(TerminalSettingsView(), 600, 760, settle: nil)
      defer { screen.close() }
      await screen.settleTasks()
      func pick(_ title: String, _ suffix: String) throws {
        try screen.choose(title, in: try screen.settingsMenu(suffix))
        screen.settle()
      }
      try pick("24 pt", "font-size-choices")
      let sized24 = runtime.appearance.fontSize == 24
      let titles = try screen.settingsMenu("font-family").items.map(\.title).filter { !$0.isEmpty }
      try pick(try req(titles.first { !$0.hasPrefix("System") }), "font-family")
      let setFont = runtime.appearance.fontFamily != nil
      try pick(try req(titles.first { $0.hasPrefix("System") }), "font-family")
      let clearedFont = runtime.appearance.fontFamily == nil
      let scrollback = try req(
        TerminalScrollback.allCases.first { $0 != runtime.appearance.scrollback })
      try pick(scrollback.label, "scrollback")
      let switches = screen.allViews.compactMap { $0 as? NSSwitch }.map {
        $0.convert($0.bounds, to: screen.host)
      }.sorted { $0.midY < $1.midY }
      let prevAlt = runtime.appearance.optionAsAlt
      _ = try (screen.click(mid(switches[0])), screen.settle())
      try pick(TerminalClipboardPolicy.block.title, "clipboard")
      try pick(TerminalPreset.ghostty.label, "preset")
      let wells = screen.allViews.compactMap { $0 as? NSColorWell }
      let editor = try screen.firstView(TerminalConfigEditor.self)
      let apply = try screen.button("Apply")
      func submit(_ draft: String) {
        editor.draft = draft
        _ = (apply.performClick(nil), screen.settle())
      }
      let before = runtime.appearance
      editor.draft = "unknown-terminal-setting = 3"
      let wellsDisabled = wells.allSatisfy { !$0.isEnabled }
      submit(editor.draft)
      let rejectedBad = runtime.appearance == before && editor.isDirty
      submit("cursor-style = bar\npalette = 1=#223344")
      let appliedCustom = runtime.appearance.colorHex(.ansi(1)) == "#223344" && !editor.isDirty
      let red = try req(wells.first { $0.accessibilityLabel() == "Red" })
      red.color = NSColor(displayP3Red: 1, green: 0, blue: 0, alpha: 1)
      let sentRed = red.sendAction(red.action, to: red.target)
      screen.settle()
      let gotRed = runtime.appearance.colorHex(.ansi(1)) == "#ff0000"
      _ = try (screen.button("Reset colors").performClick(nil), screen.settle())
      chk(
        sized24, setFont, clearedFont, runtime.appearance.scrollback == scrollback,
        runtime.appearance.optionAsAlt != prevAlt, runtime.appearance.preset == .ghostty,
        TerminalClipboardPolicy.current() == .block, wellsDisabled, rejectedBad, appliedCustom,
        sentRed, gotRed, editor.draft == "cursor-style = bar")
    }
    @Test func attachedOverlaysPaneMoveEditMenuAndFindBar() async throws {
      let surface = try NeverShownSurface()
      let (ctl, ready) = await (surface.controller, surface.ready())
      let screen = offscreen(SessionTerminalView(controller: ctl), settle: 0.2)
      defer { screen.close() }
      surface.connection.simulateExit()
      let ended = try await screen.waitUntil(idleRecheck: .milliseconds(50)) {
        try screen.shows("Terminal ended")
      }
      try screen.click(try screen.button("Reattach"))
      let reatt = await wait { ctl.state == .attached(readOnly: false) }
      await screen.settleTasks()
      let hidEnded = try !screen.shows("Terminal ended")
      let roSurf = try NeverShownSurface(
        connection: EchoTerminalConnection(prompt: "$ ", banner: "ready", readOnly: true))
      let roReady = await roSurf.ready()
      let roWin = offscreen(SessionTerminalView(controller: roSurf.controller), settle: 0.2)
      defer { roWin.close() }
      _ = await (roSurf.controller.report("something broke"), roWin.settleTasks())
      let hasErr = try roWin.shows("something broke")
      let hasRO = try await roWin.waitUntil(idleRecheck: .milliseconds(50)) {
        try roWin.shows("Read-only")
      }
      try roWin.click(mid(try req(roWin.controlFrames.first)))
      await roWin.settleTasks()
      var dest = ""
      func opener(_ name: String) -> TerminalLinkOpener {
        TerminalLinkOpener { _ in
          dest = name
          return true
        }
      }
      let firstWin = offscreen(
        SessionTerminalView(controller: ctl, opener: opener("first")), 480, 180)
      let secWin = offscreen(
        SessionTerminalView(controller: ctl, opener: opener("second")), 360, 220)
      defer { secWin.close() }
      let current = try secWin.firstView(MacTerminalPage.self)
      _ = (firstWin.close(), secWin.settle())
      let opened = await ctl.linkHandler?.open?(try req(URL(string: "https://example.com")))
      ctl.feed(utf8("needle one\r\nneedle two\r\nneedle three\r\n"))
      let gotFeed = await wait { ctl.visibleText().contains("needle three") }
      _ = try await (ctl.startSearch(), secWin.settleTasks(), secWin.type("needle"))
      let got3 = await wait { ctl.search?.total == 3 }
      secWin.settle()
      let shows3 = try secWin.shows("3 matches")
      let field = try secWin.firstView(NSTextField.self) {
        $0.accessibilityLabel() == "Find in terminal"
      }
      let editor = try req(field.currentEditor() as? NSTextView)
      let sel = rng(1, 3)
      editor.setSelectedRange(sel)
      try secWin.click(
        try secWin.firstView(NSButton.self) { $0.accessibilityLabel() == "Next match" })
      let gotNext = await wait { ctl.search?.selected != nil }
      ctl.search = TerminalSearch(needle: "needle", total: 5, selected: 2)
      await secWin.settleTasks()
      let keptSel = field.currentEditor() === editor && editor.selectedRange() == sel
      _ = try await (secWin.press(keyCode: 53, characters: esc), secWin.settleTasks())
      let ctlWin = unsafe ctl.view.window
      let win = try req(ctlWin)
      chk(
        ready, ended, reatt, hidEnded, roReady, hasErr, hasRO, roSurf.controller.lastError == nil,
        unsafe surface.view.superview === current, opened == true, dest == "second", gotFeed, got3,
        shows3, gotNext, keptSel, ctl.search == nil, win.firstResponder === ctl.view)
    }
    @Test func statusOverlaysAndReconnectGrace() async throws {
      var retries = 0
      func overlay(_ state: TerminalConnectionState, wasAttached: Bool = false) -> OffscreenWindow<
        NSView
      > {
        SystemSideEffects.install()
        let view = MacTerminalStatusView(frame: .zero)
        view.show(state, wasAttached: wasAttached) { retries += 1 }
        return offscreen(view, 500, 320)
      }
      let gone = overlay(.failed(.init(message: "runner attach factory failed: no process")))
      defer { gone.close() }
      let showsGone = try gone.shows("This terminal isn't running")
      try gone.click(try gone.firstView(NSButton.self))
      let signIn = overlay(.failed(.init(message: "401", requiresSignIn: true)))
      defer { signIn.close() }
      let showsSign = try signIn.shows("Sign in again")
      let visBtns = signIn.allViews.compactMap { $0 as? NSButton }.filter {
        !$0.isHiddenOrHasHiddenAncestor
      }
      let recon = TerminalConnectionState.reconnecting(
        failures: 2, retryInMilliseconds: 1_500, reason: "lost")
      let cold = overlay(recon)
      defer { cold.close() }
      let showsRec = try cold.shows("Reconnecting to the host…")
      let host = offscreen(NSView(frame: .zero), 420, 240, settle: nil)
      defer { host.close() }
      let waiting = MacTerminalStatusView(frame: host.host.bounds)
      _ = (host.host.addSubview(waiting), waiting.show(recon, wasAttached: true) {})
      let emptyAtStart = waiting.subviews.isEmpty
      let showed = await wait(timeout: .milliseconds(2_800)) { !waiting.subviews.isEmpty }
      chk(
        TerminalStatusCard.shellIsGone("attach failed: runner attach factory failed"),
        !TerminalStatusCard.shellIsGone("attach failed: busy"), showsGone, showsSign, showsRec,
        retries == 1, visBtns.isEmpty, emptyAtStart, showed)
    }
  }
#elseif os(iOS)
  @Suite(.serialized) struct MobileTerminalTests {
    @Test func hardwareKeysTouchGesturesAccessoryBarAndIME() async throws {
      let surface = try TouchSurface()
      defer { surface.close() }
      let ready = await surface.ready()
      let (ctl, view) = (surface.controller, surface.view)
      let ctrlC = ScriptedKey("c", .keyboardC, .control)
      view.pressesBegan(ctrlC.pressed, with: nil)
      let gotCtrlC = await surface.receives("\u{3}")
      let heldC = view.heldKeys[.keyboardC] == 0x08
      view.pressesEnded(ctrlC.pressed, with: nil)
      let clearedHeld = view.heldKeys.isEmpty
      _ = (surface.sendKey("\u{F700}", .keyboardUpArrow), surface.sendKey("", .keyboardEscape))
      let gotSeq = await surface.receives("\u{3}\(esc)[A\(esc)")
      surface.sendKey("a", .keyboardA, .alternate)
      let gotAltA = await wait { surface.connection.received.last == 0x61 }
      view.pressesCancelled(ctrlC.pressed, with: nil)
      _ = (view.tapped(ScriptedTap(at: pnt(20, 20))), ctl.selectAll())
      let selected = await wait { ctl.hasSelection }
      view.tapped(ScriptedTap(at: pnt(20, 20)))
      let respOK = view.isFirstResponder && selected && !ctl.hasSelection
      surface.connection.emit(utf8("\(esc)[?1000h\(esc)[?1006h"))
      try await Task.sleep(for: .milliseconds(120))
      view.tapped(ScriptedTap(at: pnt(4, 4)))
      let tappedMouse = await wait { surface.sent.hasSuffix("\(esc)[<0;1;1M\(esc)[<0;1;1m") }
      let pan = ScriptedPan()
      func doPan(_ phase: UIGestureRecognizer.State, movedY: CGFloat = 0, speedY: CGFloat = 0) {
        (pan.phase, pan.moved, pan.speed) = (phase, pnt(0, movedY), pnt(0, speedY))
        view.panned(pan)
      }
      _ = (doPan(.began), doPan(.changed, movedY: 90))
      let panned = await wait { surface.sent.contains("\(esc)[<64;") }
      doPan(.ended, speedY: 900)
      let hasMom = view.momentum != nil
      doPan(.began)
      let press = ScriptedLongPress()
      for (phase, pos): (UIGestureRecognizer.State, CGPoint) in [
        (.began, pnt(4, 8)), (.changed, pnt(200, 8)),
      ] {
        (press.phase, press.point) = (phase, pos)
        view.longPressed(press)
      }
      let longSel = await wait { ctl.hasSelection }
      press.phase = .ended
      view.longPressed(press)
      let soft = try TouchSurface()
      let sView = soft.view
      defer { soft.close() }
      let softReady = await soft.ready()
      _ = (sView.insertText("ls\n"), sView.deleteBackward())
      let gotLS = await soft.receives("ls\r\u{7f}")
      let control = try req(soft.accessory("Control"))
      let ctrlOn = control.accessibilityValue == "Off" && soft.press("Control")
      let ctrlVal = control.accessibilityValue == "On"
      sView.insertText("c")
      let sentCtrlC = await soft.receives("ls\r\u{7f}\u{3}")
      let ctrlOff =
        control.accessibilityValue == "Off" && soft.press("Option") && soft.press("Left")
      let sentOpt = await wait { soft.sent.count > 4 }
      let escTab = soft.press("Escape") && soft.press("Tab")
      let gotEscTab = await wait { soft.sent.hasSuffix("\(esc)\t") }
      let hidKbd =
        sView.becomeFirstResponder() && soft.press("Hide keyboard") && !sView.isFirstResponder
      sView.setMarkedText("にほ", selectedRange: rng(2, 0))
      let marked = sView.markedText == "にほ" && sView.text(in: TerminalTextRange(0, 1)) == "に"
      soft.sendKey("c", .keyboardC, .control)
      let ignoredKey = sView.heldKeys.isEmpty
      sView.unmarkText()
      let committed = await wait { soft.sent.hasSuffix("にほ") }
      chk(
        ready, gotCtrlC, heldC, clearedHeld, gotSeq, gotAltA, respOK, tappedMouse, panned, hasMom,
        view.momentum == nil, longSel, surface.editMenu.presentedAt == [pnt(200, 8)],
        view.canPerformAction(#selector(UIResponder.copy(_:)), withSender: nil), softReady, gotLS,
        ctrlOn, ctrlVal, sentCtrlC, ctrlOff, sentOpt, escTab, gotEscTab, hidKbd, marked, ignoredKey,
        sView.markedText.isEmpty, sView.markedTextRange == nil, committed)
    }
  }
#endif
