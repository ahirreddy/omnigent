public import AppKit
internal import OWLProtocol
internal import OmnigentInput
internal import os

/// Mouse buttons for agent input.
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

/// Modifier keys held during agent input.
nonisolated public struct AgentModifiers: OptionSet, Sendable, Hashable {
  /// Raw bits.
  public let rawValue: Int
  /// Creates modifiers from raw bits.
  public init(rawValue: Int) { self.rawValue = rawValue }

  /// Shift.
  public static let shift = Self(rawValue: 1 << 0)
  /// Control.
  public static let control = Self(rawValue: 1 << 1)
  /// Option.
  public static let option = Self(rawValue: 1 << 2)
  /// Command.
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

/// Forwards input into a view's renderer.
///
/// Two paths, kept apart on purpose (see DESIGN.md, "Agent input"):
/// - User input: NSEvents from the hosting view, translated here. Keys the page does not handle
///   come back and are re-dispatched to the app through `onUnhandledKeyEvent`.
/// - Agent input: synthetic events tagged as agent-originated. The host sends them straight to
///   the page's render widget; they never reach the app's menus or responders, browser-level
///   shortcuts, DevTools, or permission and dialog UI, and unhandled ones are dropped.
public final class WebContentRenderer {
  /// Receives re-synthesized NSEvents for user keys the page did not handle. `WebLayerView`
  /// sets this to dispatch them to the main menu and the responder chain.
  public var onUnhandledKeyEvent: ((NSEvent) -> Void)?

  weak var webView: WebView?
  private var lastKeyDown: [UInt16: NSEvent] = [:]

  init(webView: WebView) {
    self.webView = webView
  }

  // MARK: User input

  /// Forwards a mouse, drag or scroll event. `location` is in the view's top-left coordinates.
  public func forwardMouseEvent(_ event: NSEvent, location: CGPoint) {
    guard let input = InputTranslator.pointerInput(for: event, location: location) else { return }
    webView?.noteInputDelivery(happened: event.timestamp)
    webView?.noteInput(
      owl_input_class(OWLMessageKind.inputMouse.rawValue, input.kind.rawValue, 0, 0))
    webView?.sendIfLive(.inputMouse, input.encoded(origin: .user, eventTime: event.timestamp))
  }

  /// Forwards keyDown, keyUp and flagsChanged.
  public func forwardKeyEvent(_ event: NSEvent) {
    if event.type == .keyDown {
      lastKeyDown[event.keyCode] = event
    }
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

  /// Hands the rebuilt key to the view; AppKit may refuse to build one.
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

  /// Clicks at `point` (view coordinates, points, top-left origin).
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

  /// Moves the pointer to `point`.
  public func agentMove(to point: CGPoint, modifiers: AgentModifiers = []) throws(WebLayerError) {
    try sendAgentMessage(
      .inputMouse,
      PointerInput(kind: .move, location: point, modifiers: modifiers.wire).encoded(
        origin: .agent), as: .move)
  }

  /// Scrolls by the given deltas in points; positive `deltaY` scrolls up.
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

  /// Presses and releases one key.
  public func agentPress(_ key: AgentKey, modifiers: AgentModifiers = []) throws(WebLayerError) {
    for input in key.keyInputs(modifiers: modifiers.wire) {
      try sendAgentMessage(.inputKey, input.encoded(origin: .agent), as: Self.inputClass(of: input))
    }
  }

  /// How the freeze diagnostics count a key message: a press, or a release or bare modifier.
  private static func inputClass(of input: NativeKeyInput) -> OWLInputClass {
    owl_input_class(
      OWLMessageKind.inputKey.rawValue, 0, input.kind.rawValue, UInt64(input.nativeKeyCode))
  }

  private func sendAgentMessage(
    _ kind: OWLMessageKind, _ fields: WireEncoder, as input: OWLInputClass
  ) throws(WebLayerError) {
    guard let webView else { throw .viewClosed }
    webView.noteInput(input)
    switch webView.status {
    case .live:
      try webView.session.post(kind, target: webView.id, fields)
    case .closed:
      throw .viewClosed
    case .unavailable(let error):
      throw error
    case .waitingForHost, .creating:
      throw .notReady
    }
  }
}

/// What a drag carries between the app and the page (protocol 1.1).
nonisolated public struct WebDragData: Sendable, Hashable, Codable {
  /// Plain text.
  public var text: String?
  /// An HTML fragment.
  public var html: String?
  /// A link.
  public var url: String?
  /// The link's title.
  public var urlTitle: String?
  /// The name of a dragged virtual file (for example an image dragged out of the page).
  public var fileName: String?
  /// Absolute paths of dragged files; empty when none.
  public var paths: [String]

  private enum CodingKeys: String, CodingKey {
    case text, html, url, urlTitle, fileName, paths
  }

  /// Creates drag data.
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

  /// Decodes the DragData JSON; every key is optional.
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

/// Drag operations, matching Chromium's mask.
nonisolated public struct WebDragOperations: OptionSet, Sendable, Hashable {
  /// Raw bits.
  public let rawValue: UInt64
  /// Creates operations from raw bits.
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  /// Copy.
  public static let copy = Self(rawValue: OWLDragOperation.copy.rawValue)
  /// Link.
  public static let link = Self(rawValue: OWLDragOperation.link.rawValue)
  /// Generic (AppKit's default).
  public static let generic = Self(rawValue: OWLDragOperation.generic.rawValue)
  /// Move.
  public static let move = Self(rawValue: OWLDragOperation.move.rawValue)
  /// Delete.
  public static let delete = Self(rawValue: OWLDragOperation.delete.rawValue)

  /// The AppKit equivalent.
  public var dragOperation: NSDragOperation {
    var result: NSDragOperation = []
    if contains(.copy) { result.insert(.copy) }
    if contains(.link) { result.insert(.link) }
    if contains(.generic) { result.insert(.generic) }
    if contains(.move) { result.insert(.move) }
    if contains(.delete) { result.insert(.delete) }
    return result
  }

  /// From AppKit.
  public init(_ operation: NSDragOperation) {
    var result: Self = []
    if operation.contains(.copy) { result.insert(.copy) }
    if operation.contains(.link) { result.insert(.link) }
    if operation.contains(.generic) { result.insert(.generic) }
    if operation.contains(.move) { result.insert(.move) }
    if operation.contains(.delete) { result.insert(.delete) }
    self = result
  }
}

/// IME composition and drag and drop, in view points with a top-left origin. These are user
/// input; `agentInsertText` is the agent path. All need a 1.1 host (`Session.supportsBrowserUI`).
extension WebContentRenderer {
  /// Shows marked (composing) text. `selectedRange` is within `text`; `replacementRange`, in
  /// the field, is replaced by the composition.
  public func setComposition(_ text: String, selectedRange: NSRange, replacementRange: NSRange?) {
    var fields = WireEncoder()
      .string(.text, text)
      .i64(.rangeStart, Int64(selectedRange.location))
      .i64(.rangeEnd, Int64(NSMaxRange(selectedRange)))
    if let replacementRange, replacementRange.location != NSNotFound {
      fields = fields.i64(.replaceStart, Int64(replacementRange.location))
        .i64(.replaceEnd, Int64(NSMaxRange(replacementRange)))
    }
    sendUser(.imeSetComposition, fields)
  }

  /// Inserts committed text, ending any composition.
  public func commitText(_ text: String, replacementRange: NSRange?) {
    sendUser(.imeCommitText, Self.commitFields(text, replacementRange: replacementRange))
  }

  /// Commits the composition as it is.
  public func finishComposing(keepSelection: Bool) {
    sendUser(.imeFinishComposing, WireEncoder().bool(.keepSelection, keepSelection))
  }

  /// Discards the composition.
  public func cancelComposition() {
    sendUser(.imeCancelComposition)
  }

  /// Agent input: inserts `text` into the focused element as one input event, as an IME commit
  /// does. Faster than `agentType` for long text and fires the same `beforeinput` and `input`.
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

  /// A drag entered the page.
  public func dragEntered(
    _ data: WebDragData, at point: CGPoint, operations: WebDragOperations,
    modifiers: NSEvent.ModifierFlags = []
  ) {
    sendUser(
      .dragEnter,
      Self.dragFields(point, modifiers).u64(.dragOperations, operations.rawValue)
        .string(.dragData, WireJSON.encode(data)))
  }

  /// The drag moved over the page.
  public func dragUpdated(
    at point: CGPoint, operations: WebDragOperations, modifiers: NSEvent.ModifierFlags = []
  ) {
    sendUser(.dragOver, Self.dragFields(point, modifiers).u64(.dragOperations, operations.rawValue))
  }

  /// The drag left the page.
  public func dragExited() {
    sendUser(.dragLeave)
  }

  /// The drag was dropped on the page.
  public func performDrop(at point: CGPoint, modifiers: NSEvent.ModifierFlags = []) {
    sendUser(.dragDrop, Self.dragFields(point, modifiers))
  }

  /// A drag the page started ended at `point` with `operation`.
  public func dragSourceEnded(at point: CGPoint, operation: WebDragOperations) {
    sendUser(
      .dragSourceEnded, Self.dragFields(point, []).u64(.dragOperations, operation.rawValue))
  }

  private static func commitFields(_ text: String, replacementRange: NSRange?) -> WireEncoder {
    var fields = WireEncoder().string(.text, text).i64(.cursorPosition, 0)
    if let replacementRange, replacementRange.location != NSNotFound {
      fields = fields.i64(.replaceStart, Int64(replacementRange.location))
        .i64(.replaceEnd, Int64(NSMaxRange(replacementRange)))
    }
    return fields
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
  /// Adds when a user's event happened (`NSEvent.timestamp`). Agent input and events built
  /// without a time carry none, and the host stamps them with its own clock.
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

/// The NSEvent translation itself is shared with the remote browser in `OmnigentInput`.
extension InputTranslator {
  /// Rebuilds an NSEvent for a key the page did not handle, so the app's menus and responders
  /// see it. `template` supplies the characters when available.
  static func unhandledKeyEvent(_ key: UnhandledKey, template: NSEvent?, windowNumber: Int)
    -> NSEvent?
  {
    let modifiers = key.modifiers
    let character = key.character
    let unmodifiedCharacter = key.unmodifiedCharacter
    var flags: NSEvent.ModifierFlags = []
    if modifiers.contains(.shift) { flags.insert(.shift) }
    if modifiers.contains(.control) { flags.insert(.control) }
    if modifiers.contains(.alt) { flags.insert(.option) }
    if modifiers.contains(.command) { flags.insert(.command) }
    if modifiers.contains(.capsLock) { flags.insert(.capsLock) }
    // Globe is not on the wire; the key-down that was sent says whether it was held.
    if template?.modifierFlags.contains(.function) == true { flags.insert(.function) }
    let characters =
      template?.characters ?? String(decoding: character == 0 ? [] : [character], as: UTF16.self)
    let unmodified =
      template?.charactersIgnoringModifiers
      ?? String(
        decoding: unmodifiedCharacter == 0 ? [] : [unmodifiedCharacter], as: UTF16.self)
    return NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: flags,
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber, context: nil,
      characters: characters, charactersIgnoringModifiers: unmodified,
      isARepeat: modifiers.contains(.isRepeat), keyCode: key.keyCode)
  }
}

/// A key the page did not handle, as the host reports it.
nonisolated struct UnhandledKey: Equatable, Sendable {
  var keyCode: UInt16
  var modifiers: InputModifiers
  var character: UInt16
  var unmodifiedCharacter: UInt16
}

/// Keys an agent can press. See `WebContentRenderer.agentPress(_:modifiers:)`.
nonisolated public enum AgentKey: Sendable, Hashable {
  /// Return.
  case enter
  /// Tab.
  case tab
  /// Escape.
  case escape
  /// Delete backward.
  case backspace
  /// Forward delete.
  case delete
  /// Arrow left.
  case arrowLeft
  /// Arrow right.
  case arrowRight
  /// Arrow up.
  case arrowUp
  /// Arrow down.
  case arrowDown
  /// Home.
  case home
  /// End.
  case end
  /// Page up.
  case pageUp
  /// Page down.
  case pageDown
  /// A printable character.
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

  /// The UTF-16 unit AppKit reports for the key.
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

  /// US-layout virtual key codes, so keydown listeners see the right `event.code`.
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

  /// The key events for one press: RawKeyDown, Char when it inserts text, KeyUp.
  func keyInputs(modifiers: InputModifiers) -> [NativeKeyInput] {
    let unit = characterUnit
    var inputs = [
      NativeKeyInput(
        kind: .rawKeyDown, nativeKeyCode: nativeKeyCode, modifiers: modifiers, character: unit,
        unmodifiedCharacter: unit)
    ]
    if !modifiers.contains(.command), InputTranslator.insertsText(unit) {
      inputs.append(
        NativeKeyInput(
          kind: .char, nativeKeyCode: nativeKeyCode, modifiers: modifiers, character: unit,
          unmodifiedCharacter: unit))
    }
    inputs.append(
      NativeKeyInput(
        kind: .keyUp, nativeKeyCode: nativeKeyCode, modifiers: modifiers, character: unit,
        unmodifiedCharacter: unit))
    return inputs
  }
}

/// What a key the page declined may still do in the app. See DESIGN.md, "Unhandled keys".
enum UnhandledKeyRouting {
  private static let chordFlags: NSEvent.ModifierFlags = [.command, .control, .option, .shift]

  /// Whether `event` is a modifier key (Shift, Caps Lock, Command) going down by itself, which
  /// AppKit reports as flagsChanged and never as a key-down. Rebuilt as one it has no characters,
  /// and NSMenu runs its first item without a key equivalent for it: the app menu's About.
  static func isModifierKey(_ event: NSEvent) -> Bool {
    InputTranslator.modifierFlag(forKeyCode: event.keyCode) != nil
  }

  /// Whether `event` only types a character: a printable key without Command, Control or Globe.
  /// Typing belongs to the page alone and is never a shortcut.
  static func typesText(_ event: NSEvent) -> Bool {
    guard event.modifierFlags.isDisjoint(with: [.command, .control, .function]),
      let unit = event.characters?.utf16.first
    else { return false }
    return unit != 0x0D && InputTranslator.insertsText(unit)
  }

  /// Whether `menu` may be offered `event`. NSMenu runs a Globe-key item (Emoji & Symbols,
  /// Start Dictation, Enter Full Screen) for the same key pressed without Globe.
  static func mayOffer(_ event: NSEvent, to menu: NSMenu) -> Bool {
    event.modifierFlags.contains(.function) || !hasGlobeItem(in: menu, matching: event)
  }

  /// Whether an item in `menu` or its submenus has `event`'s key and modifiers plus Globe.
  static func hasGlobeItem(in menu: NSMenu, matching event: NSEvent) -> Bool {
    guard let key = event.charactersIgnoringModifiers?.lowercased(), !key.isEmpty else {
      return false
    }
    return hasGlobeItem(
      in: menu, key: key, chord: event.modifierFlags.intersection(chordFlags))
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
