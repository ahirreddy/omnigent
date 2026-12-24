public import AppKit
internal import OWLProtocol
internal import OmnigentInput
internal import os

/// Mouse buttons for synthetic agent input.
nonisolated public enum AgentMouseButton: Sendable, Hashable {
  /// Primary button.
  case left
  /// Middle button.
  case middle
  /// Secondary button.
  case right

  var wire: PointerButton {
    switch self {
    case .left: .left
    case .middle: .middle
    case .right: .right
    }
  }
}

/// Modifier keys held during synthetic agent input.
nonisolated public struct AgentModifiers: OptionSet, Sendable, Hashable {
  /// Raw bitmask.
  public let rawValue: Int
  /// Creates modifiers from raw bits.
  public init(rawValue: Int) { self.rawValue = rawValue }

  /// Shift key.
  public static let shift = Self(rawValue: 1 << 0)
  /// Control key.
  public static let control = Self(rawValue: 1 << 1)
  /// Option key.
  public static let option = Self(rawValue: 1 << 2)
  /// Command key.
  public static let command = Self(rawValue: 1 << 3)

  var wire: InputModifiers {
    var result: InputModifiers = []
    if contains(.shift) { result.insert(.shift) }
    if contains(.control) { result.insert(.control) }
    if contains(.option) { result.insert(.alt) }
    if contains(.command) { result.insert(.command) }
    return result
  }
}

/// Forwards user NSEvents and isolated synthetic agent input into a view's renderer.
public final class WebContentRenderer {
  /// Receives re-synthesized NSEvents for user keys declined by the page.
  public var onUnhandledKeyEvent: ((NSEvent) -> Void)?

  weak var webView: WebView?
  private var lastKeyDown: [UInt16: NSEvent] = [:]

  init(webView: WebView) { self.webView = webView }

  // MARK: User input

  /// Forwards a mouse, drag, or scroll event using top-left view coordinates.
  public func forwardMouseEvent(_ event: NSEvent, location: CGPoint) {
    guard let input = InputTranslator.pointerInput(for: event, location: location) else { return }
    webView?.noteInputDelivery(happened: event.timestamp)
    webView?.noteInput(
      owl_input_class(OWLMessageKind.inputMouse.rawValue, input.kind.rawValue, 0, 0))
    webView?.sendIfLive(.inputMouse, input.encoded(origin: .user, eventTime: event.timestamp))
  }

  /// Forwards keyDown, keyUp, and flagsChanged events.
  public func forwardKeyEvent(_ event: NSEvent) {
    if event.type == .keyDown { lastKeyDown[event.keyCode] = event }
    webView?.noteInputDelivery(happened: event.timestamp)
    for input in InputTranslator.keyInputs(for: event) {
      webView?.noteInput(Self.inputClass(of: input))
      webView?.sendIfLive(.inputKey, input.encoded(origin: .user, eventTime: event.timestamp))
    }
  }

  func handleUnhandledKey(_ fields: WireDecoder) {
    guard let keyCode = fields.u64(.nativeKeyCode).map({ UInt16(truncatingIfNeeded: $0) }) else {
      Logger.view.error("KeyUnhandled without a key code.")
      return
    }
    let template = lastKeyDown.removeValue(forKey: keyCode)
    let event = InputTranslator.unhandledKeyEvent(
      UnhandledKey(
        keyCode: keyCode, modifiers: InputModifiers(rawValue: fields.u64(.modifiers) ?? 0),
        character: UInt16(truncatingIfNeeded: fields.u64(.character) ?? 0),
        unmodifiedCharacter: UInt16(truncatingIfNeeded: fields.u64(.unmodifiedCharacter) ?? 0)),
      template: template, windowNumber: template?.windowNumber ?? 0)
    forwardUnhandledKey(event, keyCode: keyCode)
  }

  func forwardUnhandledKey(_ event: NSEvent?, keyCode: UInt16) {
    guard let event else {
      Logger.view.error("Could not rebuild an NSEvent for unhandled key \(keyCode).")
      return
    }
    guard let onUnhandledKeyEvent else {
      Logger.view.debug("Unhandled key \(keyCode) has no receiver; no view is attached.")
      return
    }
    onUnhandledKeyEvent(event)
  }

  // MARK: Agent input

  /// Clicks at `point` in top-left view coordinates.
  public func agentClick(
    at point: CGPoint, button: AgentMouseButton = .left, clickCount: Int = 1,
    modifiers: AgentModifiers = []
  ) throws(WebLayerError) {
    try agentMove(to: point, modifiers: modifiers)
    for kind in [PointerEventKind.press, .release] {
      try sendAgentMessage(
        .inputMouse,
        PointerInput(
          kind: kind, location: point, button: button.wire, clickCount: clickCount,
          modifiers: modifiers.wire
        ).encoded(origin: .agent), as: .click)
    }
  }

  /// Moves the pointer to `point` in top-left view coordinates.
  public func agentMove(to point: CGPoint, modifiers: AgentModifiers = []) throws(WebLayerError) {
    try sendAgentMessage(
      .inputMouse,
      PointerInput(kind: .move, location: point, modifiers: modifiers.wire).encoded(
        origin: .agent), as: .move)
  }

  /// Scrolls at `point` by the given point deltas (positive `deltaY` scrolls up).
  public func agentScroll(at point: CGPoint, deltaX: Double, deltaY: Double)
    throws(WebLayerError)
  {
    try sendAgentMessage(
      .inputMouse,
      PointerInput(kind: .wheel, location: point, deltaX: deltaX, deltaY: deltaY).encoded(
        origin: .agent), as: .wheel)
  }

  /// Types `text` into the focused element, one key press per character.
  public func agentType(_ text: String) throws(WebLayerError) {
    for character in text {
      try agentPress(character == "\n" ? .enter : .character(character))
    }
  }

  /// Presses and releases one key with optional modifiers.
  public func agentPress(_ key: AgentKey, modifiers: AgentModifiers = []) throws(WebLayerError) {
    for input in key.keyInputs(modifiers: modifiers.wire) {
      try sendAgentMessage(.inputKey, input.encoded(origin: .agent), as: Self.inputClass(of: input))
    }
  }

  private static func inputClass(of input: NativeKeyInput) -> OWLInputClass {
    owl_input_class(
      OWLMessageKind.inputKey.rawValue, 0, input.kind.rawValue, UInt64(input.nativeKeyCode))
  }

  private func sendAgentMessage(
    _ kind: OWLMessageKind, _ fields: WireEncoder, as input: OWLInputClass
  ) throws(WebLayerError) {
    guard let webView else { throw .viewClosed }
    webView.noteInput(input)
    try webView.requireLive()
    try webView.session.post(kind, target: webView.id, fields)
  }
}

/// Payload carried by a drag-and-drop operation between the app and page (protocol 1.1).
nonisolated public struct WebDragData: Sendable, Hashable, Codable {
  /// Plain text payload.
  public var text: String?
  /// HTML fragment payload.
  public var html: String?
  /// Link URL string.
  public var url: String?
  /// Link title.
  public var urlTitle: String?
  /// Virtual file name for content dragged out of the page.
  public var fileName: String?
  /// Absolute file paths for dragged files.
  public var paths: [String]

  private enum CodingKeys: String, CodingKey {
    case text, html, url, urlTitle, fileName, paths
  }

  /// Creates drag payload data.
  public init(
    text: String? = nil, html: String? = nil, url: String? = nil, urlTitle: String? = nil,
    fileName: String? = nil, paths: [String] = []
  ) {
    self.text = text
    self.html = html
    self.url = url
    self.urlTitle = urlTitle
    self.fileName = fileName
    self.paths = paths
  }

  /// Decodes DragData JSON where every key is optional.
  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    text = try container.decodeIfPresent(String.self, forKey: .text)
    html = try container.decodeIfPresent(String.self, forKey: .html)
    url = try container.decodeIfPresent(String.self, forKey: .url)
    urlTitle = try container.decodeIfPresent(String.self, forKey: .urlTitle)
    fileName = try container.decodeIfPresent(String.self, forKey: .fileName)
    paths = try container.decodeIfPresent([String].self, forKey: .paths) ?? []
  }
}

/// Bitmask of drag operations matching Chromium's drag mask.
nonisolated public struct WebDragOperations: OptionSet, Sendable, Hashable {
  /// Raw bitmask.
  public let rawValue: UInt64
  /// Creates drag operations from raw bits.
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  /// Copy operation.
  public static let copy = Self(rawValue: OWLDragOperation.copy.rawValue)
  /// Link operation.
  public static let link = Self(rawValue: OWLDragOperation.link.rawValue)
  /// Generic operation (AppKit default).
  public static let generic = Self(rawValue: OWLDragOperation.generic.rawValue)
  /// Move operation.
  public static let move = Self(rawValue: OWLDragOperation.move.rawValue)
  /// Delete operation.
  public static let delete = Self(rawValue: OWLDragOperation.delete.rawValue)

  private static let flagPairs: [(Self, NSDragOperation)] = [
    (.copy, .copy), (.link, .link), (.generic, .generic), (.move, .move), (.delete, .delete),
  ]

  /// AppKit `NSDragOperation` equivalent.
  public var dragOperation: NSDragOperation {
    Self.flagPairs.reduce(into: []) { if contains($1.0) { $0.insert($1.1) } }
  }

  /// Converts an AppKit `NSDragOperation` mask.
  public init(_ operation: NSDragOperation) {
    self = Self.flagPairs.reduce(into: []) { if operation.contains($1.1) { $0.insert($1.0) } }
  }
}

/// IME composition and drag-and-drop forwarding for protocol 1.1+ hosts.
extension WebContentRenderer {
  /// Updates active IME marked text and selection/replacement ranges.
  public func setComposition(_ text: String, selectedRange: NSRange, replacementRange: NSRange?) {
    let fields = Self.withReplacement(
      WireEncoder()
        .string(.text, text)
        .i64(.rangeStart, Int64(selectedRange.location))
        .i64(.rangeEnd, Int64(NSMaxRange(selectedRange))),
      replacementRange)
    sendUser(.imeSetComposition, fields)
  }

  /// Commits text and ends any active composition.
  public func commitText(_ text: String, replacementRange: NSRange?) {
    sendUser(.imeCommitText, Self.commitFields(text, replacementRange: replacementRange))
  }

  /// Commits the current composition in place.
  public func finishComposing(keepSelection: Bool) {
    sendUser(.imeFinishComposing, WireEncoder().bool(.keepSelection, keepSelection))
  }

  /// Cancels the active IME composition.
  public func cancelComposition() { sendUser(.imeCancelComposition) }

  /// Inserts `text` as a single agent-originated input event (falling back to `agentType` before 1.1).
  public func agentInsertText(_ text: String) throws(WebLayerError) {
    guard let webView else { throw .viewClosed }
    guard webView.session.supportsBrowserUI else {
      try agentType(text)
      return
    }
    try sendAgentMessage(
      .imeCommitText, Self.commitFields(text, replacementRange: nil).bool(.agentInput, true),
      as: .text)
  }

  /// Reports an incoming drag entering the page.
  public func dragEntered(
    _ data: WebDragData, at point: CGPoint, operations: WebDragOperations,
    modifiers: NSEvent.ModifierFlags = []
  ) {
    sendUser(
      .dragEnter,
      Self.dragFields(point, modifiers).u64(.dragOperations, operations.rawValue)
        .string(.dragData, WireJSON.encode(data)))
  }

  /// Reports an incoming drag moving over the page.
  public func dragUpdated(
    at point: CGPoint, operations: WebDragOperations, modifiers: NSEvent.ModifierFlags = []
  ) {
    sendUser(.dragOver, Self.dragFields(point, modifiers).u64(.dragOperations, operations.rawValue))
  }

  /// Reports an incoming drag leaving the page.
  public func dragExited() { sendUser(.dragLeave) }

  /// Reports a drop onto the page.
  public func performDrop(at point: CGPoint, modifiers: NSEvent.ModifierFlags = []) {
    sendUser(.dragDrop, Self.dragFields(point, modifiers))
  }

  /// Reports completion of a page-initiated drag.
  public func dragSourceEnded(at point: CGPoint, operation: WebDragOperations) {
    sendUser(.dragSourceEnded, Self.dragFields(point, []).u64(.dragOperations, operation.rawValue))
  }

  private static func withReplacement(_ fields: WireEncoder, _ range: NSRange?) -> WireEncoder {
    guard let range, range.location != NSNotFound else { return fields }
    return fields
      .i64(.replaceStart, Int64(range.location))
      .i64(.replaceEnd, Int64(NSMaxRange(range)))
  }

  private static func commitFields(_ text: String, replacementRange: NSRange?) -> WireEncoder {
    withReplacement(WireEncoder().string(.text, text).i64(.cursorPosition, 0), replacementRange)
  }

  private static func dragFields(_ point: CGPoint, _ modifiers: NSEvent.ModifierFlags)
    -> WireEncoder
  {
    WireEncoder()
      .double(.X, point.x)
      .double(.Y, point.y)
      .u64(.modifiers, InputTranslator.modifiers(modifiers).rawValue)
  }

  private func sendUser(_ kind: OWLMessageKind, _ fields: WireEncoder = WireEncoder()) {
    guard let webView, webView.session.supportsBrowserUI else { return }
    webView.noteInput(owl_input_class(kind.rawValue, 0, 0, 0))
    webView.sendIfLive(kind, fields)
  }
}

extension WireEncoder {
  func eventTime(_ time: TimeInterval?) -> Self {
    guard let time, time.isFinite, time > 0 else { return self }
    return double(.eventTime, time)
  }
}

extension PointerInput {
  func encoded(origin: OWLInputOrigin, eventTime: TimeInterval? = nil) -> WireEncoder {
    WireEncoder()
      .u64(.inputOrigin, origin.rawValue)
      .u64(.mouseKind, kind.rawValue)
      .double(.X, location.x)
      .double(.Y, location.y)
      .u64(.button, button.rawValue)
      .u64(.clickCount, UInt64(max(1, clickCount)))
      .u64(.modifiers, modifiers.rawValue)
      .double(.deltaX, deltaX)
      .double(.deltaY, deltaY)
      .eventTime(eventTime)
  }
}

extension NativeKeyInput {
  func encoded(origin: OWLInputOrigin, eventTime: TimeInterval? = nil) -> WireEncoder {
    WireEncoder()
      .u64(.inputOrigin, origin.rawValue)
      .u64(.keyKind, kind.rawValue)
      .u64(.nativeKeyCode, UInt64(nativeKeyCode))
      .u64(.modifiers, modifiers.rawValue)
      .u64(.character, UInt64(character))
      .u64(.unmodifiedCharacter, UInt64(unmodifiedCharacter))
      .eventTime(eventTime)
  }
}

extension InputTranslator {
  static func unhandledKeyEvent(_ key: UnhandledKey, template: NSEvent?, windowNumber: Int)
    -> NSEvent?
  {
    let modifiers = key.modifiers
    var flags: NSEvent.ModifierFlags = []
    if modifiers.contains(.shift) { flags.insert(.shift) }
    if modifiers.contains(.control) { flags.insert(.control) }
    if modifiers.contains(.alt) { flags.insert(.option) }
    if modifiers.contains(.command) { flags.insert(.command) }
    if modifiers.contains(.capsLock) { flags.insert(.capsLock) }
    if template?.modifierFlags.contains(.function) == true { flags.insert(.function) }
    let characters =
      template?.characters ?? String(decoding: key.character == 0 ? [] : [key.character], as: UTF16.self)
    let unmodified =
      template?.charactersIgnoringModifiers
      ?? String(
        decoding: key.unmodifiedCharacter == 0 ? [] : [key.unmodifiedCharacter], as: UTF16.self)
    return NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: flags,
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber, context: nil,
      characters: characters, charactersIgnoringModifiers: unmodified,
      isARepeat: modifiers.contains(.isRepeat), keyCode: key.keyCode)
  }
}

nonisolated struct UnhandledKey: Equatable, Sendable {
  var keyCode: UInt16
  var modifiers: InputModifiers
  var character: UInt16
  var unmodifiedCharacter: UInt16
}

/// Keys an agent can press via ``WebContentRenderer/agentPress(_:modifiers:)``.
nonisolated public enum AgentKey: Sendable, Hashable {
  /// Return key.
  case enter
  /// Tab key.
  case tab
  /// Escape key.
  case escape
  /// Backward delete key.
  case backspace
  /// Forward delete key.
  case delete
  /// Left arrow key.
  case arrowLeft
  /// Right arrow key.
  case arrowRight
  /// Up arrow key.
  case arrowUp
  /// Down arrow key.
  case arrowDown
  /// Home key.
  case home
  /// End key.
  case end
  /// Page Up key.
  case pageUp
  /// Page Down key.
  case pageDown
  /// Printable character key.
  case character(Character)

  var nativeKeyCode: UInt16 {
    switch self {
    case .enter: 36
    case .tab: 48
    case .escape: 53
    case .backspace: 51
    case .delete: 117
    case .arrowLeft: 123
    case .arrowRight: 124
    case .arrowDown: 125
    case .arrowUp: 126
    case .home: 115
    case .end: 119
    case .pageUp: 116
    case .pageDown: 121
    case .character(let character): Self.keyCode(for: character) ?? 0
    }
  }

  var characterUnit: UInt16 {
    switch self {
    case .enter: 0x0D
    case .tab: 0x09
    case .escape: 0x1B
    case .backspace: 0x7F
    case .delete: 0xF728
    case .arrowLeft: 0xF702
    case .arrowRight: 0xF703
    case .arrowUp: 0xF700
    case .arrowDown: 0xF701
    case .home: 0xF729
    case .end: 0xF72B
    case .pageUp: 0xF72C
    case .pageDown: 0xF72D
    case .character(let character): character.utf16.first ?? 0
    }
  }

  static func keyCode(for character: Character) -> UInt16? {
    let table: [Character: UInt16] = [
      "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11,
      "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21,
      "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31,
      "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42,
      ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, " ": 49, "`": 50,
    ]
    return table[Character(character.lowercased())]
  }

  func keyInputs(modifiers: InputModifiers) -> [NativeKeyInput] {
    let unit = characterUnit
    let make: (KeyEventKind) -> NativeKeyInput = {
      NativeKeyInput(
        kind: $0, nativeKeyCode: nativeKeyCode, modifiers: modifiers, character: unit,
        unmodifiedCharacter: unit)
    }
    var inputs = [make(.rawKeyDown)]
    if !modifiers.contains(.command), InputTranslator.insertsText(unit) { inputs.append(make(.char)) }
    inputs.append(make(.keyUp))
    return inputs
  }
}

/// Filters declined page keys before offering them to AppKit menus and responders.
enum UnhandledKeyRouting {
  private static let chordFlags: NSEvent.ModifierFlags = [.command, .control, .option, .shift]

  /// Modifier-only keys rebuilt as keyDown have empty characters and would trigger unrelated menus.
  static func isModifierKey(_ event: NSEvent) -> Bool {
    InputTranslator.modifierFlag(forKeyCode: event.keyCode) != nil
  }

  /// Plain printable typing belongs to the page alone and is never an app shortcut.
  static func typesText(_ event: NSEvent) -> Bool {
    guard event.modifierFlags.isDisjoint(with: [.command, .control, .function]),
      let unit = event.characters?.utf16.first
    else { return false }
    return unit != 0x0D && InputTranslator.insertsText(unit)
  }

  /// Avoids matching Globe-key menu items when Globe was not held.
  static func mayOffer(_ event: NSEvent, to menu: NSMenu) -> Bool {
    event.modifierFlags.contains(.function) || !hasGlobeItem(in: menu, matching: event)
  }

  static func hasGlobeItem(in menu: NSMenu, matching event: NSEvent) -> Bool {
    guard let key = event.charactersIgnoringModifiers?.lowercased(), !key.isEmpty else {
      return false
    }
    return hasGlobeItem(in: menu, key: key, chord: event.modifierFlags.intersection(chordFlags))
  }

  private static func hasGlobeItem(in menu: NSMenu, key: String, chord: NSEvent.ModifierFlags)
    -> Bool
  {
    menu.items.contains { item in
      if let submenu = item.submenu, hasGlobeItem(in: submenu, key: key, chord: chord) {
        return true
      }
      let mask = item.keyEquivalentModifierMask
      return mask.contains(.function) && item.keyEquivalent.lowercased() == key
        && mask.intersection(chordFlags) == chord
    }
  }
}
