#if DEBUG
  import AppKit

  nonisolated struct ChaosKey: Sendable {
    let (characters, unmodified): (String, String)
    let (code, isFunction): (UInt16, Bool)
    private init(_ text: String, _ code: UInt16, raw: String? = nil, fnKey: Bool = false) {
      (characters, unmodified, self.code, isFunction) = (text, raw ?? text, code, fnKey)
    }
    static let returnKey = Self("\r", 36)
    static let tab = Self("\t", 48)
    static let upArrow = function(NSUpArrowFunctionKey, 126)
    static let downArrow = function(NSDownArrowFunctionKey, 125)
    static let leftArrow = function(NSLeftArrowFunctionKey, 123)
    static let rightArrow = function(NSRightArrowFunctionKey, 124)
    static let allNamed: [(String, Self)] = [
      ("escape", Self("\u{1b}", 53)), ("return", .returnKey), ("tab", .tab),
      ("delete", Self("\u{7f}", 51)), ("up", .upArrow), ("down", .downArrow),
      ("left", .leftArrow), ("right", .rightArrow), ("pageUp", function(NSPageUpFunctionKey, 116)),
      ("pageDown", function(NSPageDownFunctionKey, 121)),
      ("home", function(NSHomeFunctionKey, 115)), ("end", function(NSEndFunctionKey, 119)),
    ]
    static let scriptKeys: [String: Self] = Dictionary(
      uniqueKeysWithValues: allNamed.filter {
        ["pageUp", "pageDown", "home", "end", "up", "down"].contains($0.0)
      })
    private static func function(_ key: Int, _ code: UInt16) -> Self {
      Self(Unicode.Scalar(UInt32(key)).map { String(Character($0)) } ?? "", code, fnKey: true)
    }
    private static let codes: [Character: UInt16] = [
      "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11,
      "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21,
      "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31,
      "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41,
      "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, " ": 49, "`": 50,
    ]
    private static let shifted: [Character: Character] = [
      "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8", "(": "9",
      ")": "0", "_": "-", "+": "=", "{": "[", "}": "]", "|": "\\", ":": ";", "\"": "'", "<": ",",
      ">": ".", "?": "/", "~": "`",
    ]
    static func shortcut(_ char: Character) -> Self { Self(String(char), codes[char] ?? 0) }
    static func typing(_ char: Character) -> (key: Self, shift: Bool) {
      let text = String(char)
      if let code = codes[char] { return (Self(text, code), false) }
      let base = char.isUppercase ? Character(text.lowercased()) : shifted[char]
      if let base, let code = codes[base] { return (Self(text, code, raw: String(base)), true) }
      return (Self(text, 0), false)
    }
  }

  @MainActor enum ChaosInput {
    nonisolated struct ScrollStep {
      let (phase, momentum): (Int64, Int64)
      let scale: CGFloat
      init(_ phase: Int64, _ momentum: Int64, _ scale: CGFloat) {
        (self.phase, self.momentum, self.scale) = (phase, momentum, scale)
      }
    }
    private static var eventNumber = 0
    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    static func after(_ delay: TimeInterval, _ work: @escaping @MainActor () -> Void) {
      DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
    static func press(_ key: ChaosKey, _ mods: NSEvent.ModifierFlags = [], in win: NSWindow?) {
      let flags = key.isFunction ? mods.union([.function, .numericPad]) : mods
      for kind in [NSEvent.EventType.keyDown, .keyUp] {
        if let evt = NSEvent.keyEvent(
          with: kind, location: .zero, modifierFlags: flags, timestamp: now,
          windowNumber: win?.windowNumber ?? 0, context: nil, characters: key.characters,
          charactersIgnoringModifiers: key.unmodified, isARepeat: false, keyCode: key.code)
        {
          NSApp.postEvent(evt, atStart: false)
        }
      }
    }
    static func type(_ text: String, in win: NSWindow) {
      for char in text {
        let (key, shift) = ChaosKey.typing(char)
        press(key, shift ? .shift : [], in: win)
      }
    }
    static func click(
      at point: CGPoint, in win: NSWindow, right: Bool = false, count: Int = 1,
      modifiers: NSEvent.ModifierFlags = []
    ) {
      let kinds: [NSEvent.EventType] =
        right ? [.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp]
      for num in 1...max(1, count) {
        for kind in kinds { mouse(kind, at: point, in: win, clicks: num, mods: modifiers) }
      }
    }
    static func drag(from start: CGPoint, to end: CGPoint, steps: Int, in win: NSWindow) {
      mouse(.leftMouseDown, at: start, in: win)
      for pos in path(from: start, to: end, steps: steps) {
        mouse(.leftMouseDragged, at: pos, in: win)
      }
      mouse(.leftMouseUp, at: end, in: win)
    }
    static func hover(from start: CGPoint, to end: CGPoint, steps: Int, in win: NSWindow) {
      for pos in [start] + path(from: start, to: end, steps: steps) {
        mouse(.mouseMoved, at: pos, in: win)
      }
    }
    private static func path(from start: CGPoint, to end: CGPoint, steps: Int) -> [CGPoint] {
      let cnt = max(1, steps)
      return (1...cnt).map {
        let frac = CGFloat($0) / CGFloat(cnt)
        return CGPoint(x: start.x + (end.x - start.x) * frac, y: start.y + (end.y - start.y) * frac)
      }
    }
    @discardableResult
    static func compose(_ text: String, abandons: Bool, pause: TimeInterval, in win: NSWindow)
      -> Bool
    {
      guard let cli = win.firstResponder as? (any NSTextInputClient) else { return false }
      let none = NSRange(location: NSNotFound, length: 0)
      var (stages, marked): ([@MainActor () -> Void], String) = ([], "")
      for char in text {
        marked.append(char)
        let stg = marked
        stages.append {
          cli.setMarkedText(
            stg, selectedRange: NSRange(location: stg.utf16.count, length: 0),
            replacementRange: none)
        }
      }
      stages.append(
        abandons
          ? {
            cli.setMarkedText("", selectedRange: NSRange(), replacementRange: none)
            cli.unmarkText()
          } : { cli.insertText(text, replacementRange: none) })
      for (idx, stg) in stages.enumerated() { after(pause * Double(idx), stg) }
      return true
    }
    private static func mouse(
      _ type: NSEvent.EventType, at point: CGPoint, in win: NSWindow, clicks: Int = 1,
      mods: NSEvent.ModifierFlags = []
    ) {
      eventNumber += 1
      let down = type == .leftMouseDown || type == .rightMouseDown || type == .leftMouseDragged
      if let evt = NSEvent.mouseEvent(
        with: type, location: point, modifierFlags: mods, timestamp: now,
        windowNumber: win.windowNumber, context: nil, eventNumber: eventNumber, clickCount: clicks,
        pressure: down ? 1 : 0)
      {
        NSApp.postEvent(evt, atStart: false)
      }
    }
    @discardableResult
    static func scroll(
      at point: CGPoint, by delta: CGVector, ticks: Int, momentum: Bool = false, in win: NSWindow
    ) -> Bool {
      guard let view = win.contentView?.hitTest(point) else { return false }
      let scr = win.convertPoint(toScreen: point)
      let loc = CGPoint(x: scr.x, y: (NSScreen.screens.first?.frame.height ?? 0) - scr.y)
      for (idx, step) in scrollSteps(ticks: ticks, momentum: momentum).enumerated() {
        after(0.016 * Double(idx)) {
          guard
            let cgEvt = CGEvent(
              scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
              wheel1: Int32(delta.dy * step.scale), wheel2: Int32(delta.dx * step.scale), wheel3: 0)
          else { return }
          cgEvt.location = loc
          cgEvt.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
          cgEvt.setIntegerValueField(.scrollWheelEventScrollPhase, value: step.phase)
          cgEvt.setIntegerValueField(.scrollWheelEventMomentumPhase, value: step.momentum)
          if let evt = NSEvent(cgEvent: cgEvt) { view.scrollWheel(with: evt) }
        }
      }
      return true
    }
    nonisolated static func scrollSteps(ticks: Int, momentum: Bool) -> [ScrollStep] {
      let base =
        [ScrollStep(1, 0, 0)] + Array(repeating: ScrollStep(2, 0, 1), count: max(1, ticks))
        + [ScrollStep(4, 0, 0)]
      guard momentum else { return base }
      return base + [ScrollStep(0, 1, 0.9)]
        + (1...12).map { ScrollStep(0, 2, pow(0.75, CGFloat($0))) } + [ScrollStep(0, 3, 0)]
    }
  }

  @MainActor enum ChaosMenu {
    typealias Mods = NSEvent.ModifierFlags
    struct Item {
      let path: String
      let (menu, index): (NSMenu, Int)
    }
    struct Shortcut {
      let name: String
      let (key, modifiers): (ChaosKey, Mods)
    }
    private static let blocked = [
      "Quit", "Hide", "Services", "Check for Updates", "Sign Out", "Log Out", "Dictation",
      "Emoji", "Print", "Help", "Debug", "Open…", "Open...", "Export", "Import", "Save As",
      "Reveal", "Finder", "Share", "AutoFill", "Install", "Local Server", "Speech", "Writing Tools",
      "Open in", "Choose", "Attach", "Upload",
    ]
    static func items() -> [Item] {
      guard let main = NSApp.mainMenu else { return [] }
      var found: [Item] = []
      func collect(_ menu: NSMenu, path: String, depth: Int) {
        menu.update()
        for (idx, item) in menu.items.enumerated()
        where !item.isSeparatorItem && !item.isHidden && !item.title.isEmpty {
          let pth = "\(path) > \(item.title)"
          if blocked.contains(where: { pth.localizedCaseInsensitiveContains($0) }) { continue }
          if let sub = item.submenu {
            if depth < 3 { collect(sub, path: pth, depth: depth + 1) }
          } else if item.isEnabled {
            found.append(Item(path: pth, menu: menu, index: idx))
          }
        }
      }
      for top in main.items {
        if let menu = top.submenu {
          collect(menu, path: top.title.isEmpty ? "App" : top.title, depth: 1)
        }
      }
      return found
    }
    static let shortcuts: [Shortcut] = {
      let (cmd, opt): (Mods, Mods) = (.command, [.command, .option])
      let (shf, ctl): (Mods, Mods) = ([.command, .shift], .control)
      let all: Mods = [.command, .option, .shift]
      let chars = [
        ("palette", Character("k"), cmd), ("find session", "s", opt), ("shortcuts", "/", cmd),
        ("previous session", "[", cmd), ("next session", "]", cmd), ("stop", ".", cmd),
        ("rename", "r", opt), ("view mode", "\\", opt), ("inspector", "i", opt),
        ("right panel", "]", opt), ("sidebar", "s", [.command, .control]),
        ("sidebar alias", "[", opt), ("search workspace", "f", shf), ("expand editor", "e", shf),
        ("choose model", "m", [.control, .shift]), ("cycle model", "m", [.control, .option]),
        ("cycle effort", "e", [.control, .option]), ("focus composer", "l", [.control, .shift]),
        ("new tab", "t", cmd), ("close tab", "w", cmd), ("reopen tab", "t", shf),
        ("all tabs", "\\", shf), ("terminal", "`", ctl), ("new shell", "t", opt),
        ("browser", "b", opt), ("split", "\\", cmd), ("previous pane", "[", all),
        ("next pane", "]", all), ("new session", "n", cmd), ("new window", "n", shf),
        ("settings", ",", cmd), ("reconnect", "r", all), ("find", "f", cmd),
        ("find next", "g", cmd), ("find previous", "g", shf), ("selection for find", "e", cmd),
        ("zoom in", "=", cmd), ("zoom out", "-", cmd), ("actual size", "0", cmd),
        ("undo", "z", cmd), ("redo", "z", shf), ("select all", "a", cmd), ("copy", "c", cmd),
        ("cut", "x", cmd), ("paste", "v", cmd), ("close window", "w", shf),
      ]
      let digits: [Shortcut] = (1...9).flatMap { num in
        [("tab", cmd), ("right panel tab", opt), ("pinned", [.command, .control] as Mods)].map {
          Shortcut(name: "\($0.0) \(num)", key: .shortcut(Character("\(num)")), modifiers: $0.1)
        }
      }
      let add = { Shortcut(name: $0, key: $1, modifiers: $2) }
      let keys = [
        add("send", .returnKey, cmd), add("send alternative", .returnKey, opt),
        add("jump to latest", .downArrow, cmd), add("jump to first", .upArrow, cmd),
        add("previous message", .upArrow, opt), add("next message", .downArrow, opt),
        add("left pane", .leftArrow, opt), add("right pane", .rightArrow, opt),
        add("next tab", .tab, ctl), add("previous tab", .tab, [.control, .shift]),
      ]
      return chars.map { Shortcut(name: $0.0, key: .shortcut($0.1), modifiers: $0.2) } + digits
        + keys
    }()
  }

  enum ChaosText {
    static let snippets = [
      "hello", "Summarize the notes", "/", "/help", "@", "@notes", "**bold** and `code`",
      "```swift\nlet x = 1\n```", "# Heading", "- [ ] task", "| a | b |\n|---|---|", "é",
      "naïve café", "漢字かな", "🙂👍🏽", "مرحبا", " ", "    ", "a\tb", "x", "ls -la",
      "echo chaos", "https://example.com", String(repeating: "long ", count: 60),
    ]
    static func paste(lines: Int, seed: UInt64) -> String {
      var gen = SplitMix(seed: seed)
      let pieces = snippets + ["", "> quote", "1. first", "    indented code", "<b>html</b>"]
      return (0..<max(1, lines)).map { "\($0) \(pieces[gen.int(below: pieces.count)])" }
        .joined(separator: "\n")
    }
  }

  @MainActor enum ChaosTargets {
    struct Control {
      let (point, name): (CGPoint, String)
      let element: any NSAccessibilityProtocol
    }
    private static let roles: Set<NSAccessibility.Role> = [
      .button, .link, .checkBox, .radioButton, .popUpButton, .menuButton, .row, .cell,
      .textField, .textArea, .slider, .disclosureTriangle, .incrementor, .comboBox, .tabGroup,
      .image, .staticText, .scrollBar, .splitter,
    ]
    private static var isTreeBuilt = false
    static func controls(in win: NSWindow, limit: Int = 4000) -> [Control] {
      if !isTreeBuilt {
        isTreeBuilt = true
        _ = unsafe NSApp.perform(
          NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true,
          with: "AXEnhancedUserInterface")
      }
      var found: [Control] = []
      let bounds = win.contentView?.bounds ?? .zero
      _ = walk(win, limit: limit) { _, elem in
        guard let elem, let role = elem.accessibilityRole(), roles.contains(role) else { return }
        let frm = elem.accessibilityFrame()
        let mid = win.convertPoint(fromScreen: CGPoint(x: frm.midX, y: frm.midY))
        guard frm.width > 1, frm.height > 1, bounds.contains(mid) else { return }
        let (ident, lbl) = (elem.accessibilityIdentifier() ?? "", elem.accessibilityLabel() ?? "")
        found.append(
          Control(
            point: mid,
            name: "\(role.rawValue) \(ident.isEmpty ? "" : "#\(ident) ")\(lbl.prefix(40))",
            element: elem))
      }
      return found
    }
    static func census(of win: NSWindow, limit: Int = 4000) -> String {
      var counts: [String: Int] = [:]
      let visited = walk(win, limit: limit) { item, elem in
        let key =
          elem.map { $0.accessibilityRole()?.rawValue ?? "\(Swift.type(of: $0)) without a role" }
          ?? "\(Swift.type(of: item))"
        counts[key, default: 0] += 1
      }
      let top = counts.sorted { $0.value > $1.value }.prefix(6).map { "\($0.key) \($0.value)" }
      return "\(visited) elements: \(top.joined(separator: ", "))"
    }
    private static func walk(
      _ win: NSWindow, limit: Int, visit: (Any, (any NSAccessibilityProtocol)?) -> Void
    ) -> Int {
      var (queue, visited): ([Any], Int) = (win.accessibilityChildren() ?? [], 0)
      while visited < queue.count, visited < limit {
        let item = queue[visited]
        visited += 1
        let elem = ChaosLegacyElement.element(item)
        if let kids = elem?.accessibilityChildren() { queue += kids }
        visit(item, elem)
      }
      return visited
    }
  }

  @MainActor enum ChaosAccessibility {
    static func act(in win: NSWindow, pick: (Int) -> Int, log: (String) -> Void) {
      let ctls = ChaosTargets.controls(in: win)
      guard !ctls.isEmpty else {
        log(
          "accessibility: no controls in \(ChaosLog.describe(win)), visible \(win.isVisible), \(ChaosTargets.census(of: win))"
        )
        return
      }
      for _ in 0..<10 {
        let ctl = ctls[pick(ctls.count)]
        let elem = ctl.element
        guard let obj = elem as? NSObject else { continue }
        var offered: [(String, @MainActor () -> Void)] = []
        func offer(_ name: String, _ run: @escaping @MainActor () -> Void) {
          offered.append((name, run))
        }
        if obj.responds(to: NSSelectorFromString("accessibilityPerformPress")),
          (elem as? ChaosLegacyElement)?.offersPress != false
        {
          offer("press") { _ = elem.accessibilityPerformPress() }
        }
        if let role = elem.accessibilityRole(), [.slider, .incrementor, .scrollBar].contains(role) {
          offer("increment") { _ = elem.accessibilityPerformIncrement() }
          offer("decrement") { _ = elem.accessibilityPerformDecrement() }
        }
        if obj.responds(to: NSSelectorFromString("accessibilityCustomActions")) {
          for custom in elem.accessibilityCustomActions() ?? [] {
            offer("custom \"\(custom.name)\"") {
              if let handler = custom.handler {
                _ = handler()
              } else if let tgt = custom.target as? NSObject, let sel = custom.selector,
                tgt.responds(to: sel)
              {
                _ = unsafe tgt.perform(sel, with: custom)
              }
            }
          }
        }
        guard !offered.isEmpty else { continue }
        let (name, perform) = offered[pick(offered.count)]
        log("accessibility \(name) on \(ctl.name) in \(ChaosLog.describe(win))")
        DispatchQueue.main.async { perform() }
        return
      }
      log("accessibility: no actions")
    }
  }

  // Bridges informal AX proxy objects (e.g. list cells) to NSAccessibilityProtocol.
  nonisolated final class ChaosLegacyElement: NSAccessibilityElement {
    private static let valueSel = NSSelectorFromString("accessibilityAttributeValue:")
    private static let namesSel = NSSelectorFromString("accessibilityActionNames")
    private static let performSel = NSSelectorFromString("accessibilityPerformAction:")
    private let object: NSObject
    static func element(_ item: Any) -> (any NSAccessibilityProtocol)? {
      if let elem = item as? any NSAccessibilityProtocol { return elem }
      guard let obj = item as? NSObject,
        obj.responds(to: valueSel) || obj.responds(to: NSSelectorFromString("accessibilityRole"))
      else { return nil }
      return ChaosLegacyElement(obj)
    }
    private init(_ object: NSObject) {
      self.object = object
      super.init()
    }
    private func responds(_ name: String) -> Selector? {
      let sel = NSSelectorFromString(name)
      return object.responds(to: sel) ? sel : nil
    }
    private func value(_ method: String?, or attr: String) -> Any? {
      if let method, let sel = responds(method) {
        return unsafe object.perform(sel)?.takeUnretainedValue()
      }
      return object.responds(to: Self.valueSel)
        ? unsafe object.perform(Self.valueSel, with: attr)?.takeUnretainedValue() : nil
    }
    private func attr(_ name: String) -> Any? { value("accessibility\(name)", or: "AX\(name)") }
    private var actionNames: [String] {
      object.responds(to: Self.namesSel)
        ? unsafe object.perform(Self.namesSel)?.takeUnretainedValue() as? [String] ?? [] : []
    }
    private func perform(_ name: String) -> Bool {
      if let sel = responds("accessibilityPerform\(name)") {
        typealias Call = @convention(c) (NSObject, Selector) -> Bool
        return unsafe unsafeBitCast(object.method(for: sel), to: Call.self)(object, sel)
      }
      guard actionNames.contains("AX\(name)") else { return false }
      _ = unsafe object.perform(Self.performSel, with: "AX\(name)")
      return true
    }
    var offersPress: Bool {
      responds("accessibilityPerformPress") != nil || actionNames.contains("AXPress")
    }
    override func accessibilityFrame() -> NSRect {
      if let sel = responds("accessibilityFrame") {
        typealias Call = @convention(c) (NSObject, Selector) -> NSRect
        return unsafe unsafeBitCast(object.method(for: sel), to: Call.self)(object, sel)
      }
      guard let pos = (value(nil, or: "AXPosition") as? NSValue)?.pointValue,
        let size = (value(nil, or: "AXSize") as? NSValue)?.sizeValue
      else { return .zero }
      return NSRect(origin: pos, size: size)
    }
    override func accessibilityParent() -> Any? { attr("Parent") }
    override func isAccessibilityFocused() -> Bool { value(nil, or: "AXFocused") as? Bool ?? false }
    override func accessibilityIdentifier() -> String { attr("Identifier") as? String ?? "" }
    // swiftlint:disable:next discouraged_optional_collection
    override func accessibilityChildren() -> [Any]? { attr("Children") as? [Any] }
    override func accessibilityRole() -> NSAccessibility.Role? {
      (attr("Role") as? String).map(NSAccessibility.Role.init(rawValue:))
    }
    override func accessibilityLabel() -> String? {
      value("accessibilityLabel", or: "AXDescription") as? String ?? attr("Title") as? String
    }
    override func accessibilityPerformPress() -> Bool { perform("Press") }
    override func accessibilityPerformIncrement() -> Bool { perform("Increment") }
    override func accessibilityPerformDecrement() -> Bool { perform("Decrement") }
  }
#endif
