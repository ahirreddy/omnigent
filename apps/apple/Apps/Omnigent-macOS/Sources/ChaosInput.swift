#if DEBUG
  import AppKit

  struct ChaosKey: Sendable {
    let characters: String
    let unmodified: String
    let code: UInt16
    var isFunction = false

    private init(
      _ text: String, _ code: UInt16, unmodified: String? = nil, isFunction: Bool = false
    ) {
      (characters, self.unmodified, self.code, self.isFunction) = (
        text, unmodified ?? text, code, isFunction
      )
    }

    static let returnKey = Self("\r", 36)
    static let tab = Self("\t", 48)
    static let upArrow = function(NSUpArrowFunctionKey, code: 126)
    static let downArrow = function(NSDownArrowFunctionKey, code: 125)
    static let leftArrow = function(NSLeftArrowFunctionKey, code: 123)
    static let rightArrow = function(NSRightArrowFunctionKey, code: 124)

    static let allNamed: [(String, Self)] = [
      ("escape", Self("\u{1b}", 53)), ("return", .returnKey), ("tab", .tab),
      ("delete", Self("\u{7f}", 51)), ("up", .upArrow), ("down", .downArrow),
      ("left", .leftArrow), ("right", .rightArrow),
      ("pageUp", function(NSPageUpFunctionKey, code: 116)),
      ("pageDown", function(NSPageDownFunctionKey, code: 121)),
      ("home", function(NSHomeFunctionKey, code: 115)),
      ("end", function(NSEndFunctionKey, code: 119)),
    ]
    static let scriptKeys: [String: Self] = Dictionary(
      uniqueKeysWithValues: allNamed.filter {
        ["pageUp", "pageDown", "home", "end", "up", "down"].contains($0.0)
      })

    private static func function(_ key: Int, code: UInt16) -> Self {
      Self(Unicode.Scalar(UInt32(key)).map { String(Character($0)) } ?? "", code, isFunction: true)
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
    static func shortcut(_ character: Character) -> Self {
      Self(String(character), codes[character] ?? 0)
    }
    static func typing(_ character: Character) -> (key: Self, shift: Bool) {
      let text = String(character)
      if let code = codes[character] { return (Self(text, code), false) }
      let lower = Character(text.lowercased())
      if character.isUppercase, let code = codes[lower] {
        return (Self(text, code, unmodified: String(lower)), true)
      }
      if let base = shifted[character], let code = codes[base] {
        return (Self(text, code, unmodified: String(base)), true)
      }
      return (Self(text, 0), false)
    }
  }

  @MainActor
  enum ChaosInput {
    private static var eventNumber = 0
    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    static func after(_ delay: TimeInterval, _ work: @escaping @MainActor () -> Void) {
      DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
    static func press(
      _ key: ChaosKey, _ modifiers: NSEvent.ModifierFlags = [], in window: NSWindow?
    ) {
      let flags = key.isFunction ? modifiers.union([.function, .numericPad]) : modifiers
      for type in [NSEvent.EventType.keyDown, .keyUp] {
        if let event = NSEvent.keyEvent(
          with: type, location: .zero, modifierFlags: flags, timestamp: now,
          windowNumber: window?.windowNumber ?? 0, context: nil, characters: key.characters,
          charactersIgnoringModifiers: key.unmodified, isARepeat: false, keyCode: key.code)
        {
          NSApp.postEvent(event, atStart: false)
        }
      }
    }
    static func type(_ text: String, in window: NSWindow) {
      for character in text {
        let (key, shift) = ChaosKey.typing(character)
        press(key, shift ? .shift : [], in: window)
      }
    }
    static func click(
      at point: CGPoint, in window: NSWindow, right: Bool = false, count: Int = 1,
      modifiers: NSEvent.ModifierFlags = []
    ) {
      let (down, release): (NSEvent.EventType, NSEvent.EventType) =
        right ? (.rightMouseDown, .rightMouseUp) : (.leftMouseDown, .leftMouseUp)
      for clickCount in 1...max(1, count) {
        mouse(down, at: point, in: window, clickCount: clickCount, modifiers: modifiers)
        mouse(release, at: point, in: window, clickCount: clickCount, modifiers: modifiers)
      }
    }
    static func drag(from start: CGPoint, to end: CGPoint, steps: Int, in window: NSWindow) {
      mouse(.leftMouseDown, at: start, in: window)
      for point in path(from: start, to: end, steps: steps) {
        mouse(.leftMouseDragged, at: point, in: window)
      }
      mouse(.leftMouseUp, at: end, in: window)
    }
    static func hover(from start: CGPoint, to end: CGPoint, steps: Int, in window: NSWindow) {
      for point in [start] + path(from: start, to: end, steps: steps) {
        mouse(.mouseMoved, at: point, in: window)
      }
    }
    private static func path(from start: CGPoint, to end: CGPoint, steps: Int) -> [CGPoint] {
      let count = max(1, steps)
      return (1...count).map {
        let frac = CGFloat($0) / CGFloat(count)
        return CGPoint(x: start.x + (end.x - start.x) * frac, y: start.y + (end.y - start.y) * frac)
      }
    }
    @discardableResult
    static func compose(_ text: String, abandons: Bool, pause: TimeInterval, in window: NSWindow)
      -> Bool
    {
      guard let client = window.firstResponder as? (any NSTextInputClient) else { return false }
      let nowhere = NSRange(location: NSNotFound, length: 0)
      var (stages, marked): ([() -> Void], String) = ([], "")
      for character in text {
        marked.append(character)
        let stage = marked
        stages.append {
          client.setMarkedText(
            stage, selectedRange: NSRange(location: stage.utf16.count, length: 0),
            replacementRange: nowhere)
        }
      }
      if abandons {
        stages.append {
          client.setMarkedText("", selectedRange: NSRange(), replacementRange: nowhere)
          client.unmarkText()
        }
      } else {
        stages.append { client.insertText(text, replacementRange: nowhere) }
      }
      for (index, stage) in stages.enumerated() { after(pause * Double(index), stage) }
      return true
    }
    private static func mouse(
      _ type: NSEvent.EventType, at point: CGPoint, in window: NSWindow, clickCount: Int = 1,
      modifiers: NSEvent.ModifierFlags = []
    ) {
      eventNumber += 1
      let pressed = type == .leftMouseDown || type == .rightMouseDown || type == .leftMouseDragged
      if let event = NSEvent.mouseEvent(
        with: type, location: point, modifierFlags: modifiers, timestamp: now,
        windowNumber: window.windowNumber, context: nil, eventNumber: eventNumber,
        clickCount: clickCount, pressure: pressed ? 1 : 0)
      {
        NSApp.postEvent(event, atStart: false)
      }
    }
    @discardableResult
    static func scroll(
      at point: CGPoint, by delta: CGVector, ticks: Int, momentum: Bool = false,
      in window: NSWindow
    ) -> Bool {
      guard let view = window.contentView?.hitTest(point) else { return false }
      let screenPoint = window.convertPoint(toScreen: point)
      let location = CGPoint(
        x: screenPoint.x, y: (NSScreen.screens.first?.frame.height ?? 0) - screenPoint.y)
      for (index, step) in scrollSteps(ticks: ticks, momentum: momentum).enumerated() {
        after(0.016 * Double(index)) {
          if let event = scrollEvent(
            CGVector(dx: delta.dx * step.scale, dy: delta.dy * step.scale), step: step, at: location
          ) {
            view.scrollWheel(with: event)
          }
        }
      }
      return true
    }
    struct ScrollStep: Equatable {
      var phase: Int64 = 0
      var momentum: Int64 = 0
      var scale: CGFloat
    }
    nonisolated static func scrollSteps(ticks: Int, momentum: Bool) -> [ScrollStep] {
      var steps =
        [ScrollStep(phase: 1, scale: 0)]
        + Array(repeating: ScrollStep(phase: 2, scale: 1), count: max(1, ticks))
        + [ScrollStep(phase: 4, scale: 0)]
      guard momentum else { return steps }
      steps +=
        [ScrollStep(momentum: 1, scale: 0.9)]
        + (1...12).map { ScrollStep(momentum: 2, scale: pow(0.75, CGFloat($0))) }
        + [ScrollStep(momentum: 3, scale: 0)]
      return steps
    }
    private static func scrollEvent(_ delta: CGVector, step: ScrollStep, at location: CGPoint)
      -> NSEvent?
    {
      guard
        let cgEvent = CGEvent(
          scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(delta.dy),
          wheel2: Int32(delta.dx), wheel3: 0)
      else { return nil }
      cgEvent.location = location
      cgEvent.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
      cgEvent.setIntegerValueField(.scrollWheelEventScrollPhase, value: step.phase)
      cgEvent.setIntegerValueField(.scrollWheelEventMomentumPhase, value: step.momentum)
      return NSEvent(cgEvent: cgEvent)
    }
  }
#endif
