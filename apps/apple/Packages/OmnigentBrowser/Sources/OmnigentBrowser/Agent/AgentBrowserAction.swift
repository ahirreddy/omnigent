public import Foundation

/// A JSON value: action arguments as the server sent them, and result data as it expects them.
nonisolated public enum AgentJSONValue: Sendable, Hashable, Codable {
  /// `null`.
  case null
  /// A boolean.
  case bool(Bool)
  /// A number.
  case number(Double)
  /// A string.
  case string(String)
  /// An array.
  case array([Self])
  /// An object.
  case object([String: Self])

  /// Decodes any JSON value.
  public init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    if container.decodeNil() {
      self = .null
    } else if let bool = try? container.decode(Bool.self) {
      // `try?` probes the JSON type; a mismatch is not an error, the next type is tried.
      self = .bool(bool)
    } else if let number = try? container.decode(Double.self) {
      self = .number(number)
    } else if let string = try? container.decode(String.self) {
      self = .string(string)
    } else if let array = try? container.decode([Self].self) {
      self = .array(array)
    } else {
      self = .object(try container.decode([String: Self].self))
    }
  }

  /// Encodes the value.
  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    switch self {
    case .null: try container.encodeNil()
    case .bool(let value): try container.encode(value)
    case .number(let value): try container.encode(value)
    case .string(let value): try container.encode(value)
    case .array(let value): try container.encode(value)
    case .object(let value): try container.encode(value)
    }
  }

  /// The string, if this is one.
  public var stringValue: String? {
    if case .string(let value) = self { return value }
    return nil
  }

  /// The number, if this is one.
  public var numberValue: Double? {
    if case .number(let value) = self { return value }
    return nil
  }

  /// A script result as JSON. `undefined`, `NaN` and infinities become `null`.
  public init(_ value: BrowserScriptValue) {
    switch value {
    case .undefined, .null: self = .null
    case .bool(let bool): self = .bool(bool)
    case .number(let number): self = number.isFinite ? .number(number) : .null
    case .string(let string): self = .string(string)
    case .array(let array): self = .array(array.map(Self.init))
    case .object(let object): self = .object(object.mapValues(Self.init))
    }
  }
}

extension AgentJSONValue: ExpressibleByStringLiteral {
  /// A string value.
  public init(stringLiteral value: String) {
    self = .string(value)
  }
}

/// One `browser.action_request` from the server: run `action` with `args` in the agent browser
/// of `conversationID`. See OmnigentWebLayer/DESIGN.md, "Agent browser actions".
nonisolated public struct AgentBrowserActionRequest: Sendable, Hashable {
  /// The server's correlation ID, for example "baction_abc123". Echoed on claim and result.
  public let actionID: String
  /// The `browser_` tool name without the prefix: navigate, snapshot, click, type, screenshot,
  /// and the client extensions press, scroll, evaluate, wait_for_load.
  public let action: String
  /// The tool arguments.
  public let args: [String: AgentJSONValue]
  /// The session whose stream delivered the event; it owns the action.
  public let conversationID: String

  /// Creates a request.
  public init(
    actionID: String, action: String, args: [String: AgentJSONValue], conversationID: String
  ) {
    self.actionID = actionID
    self.action = action
    self.args = args
    self.conversationID = conversationID
  }

  /// Decodes the raw event object `{"type": "browser.action_request", "action_id", "action",
  /// "args"}`. A missing or null `args` is an empty object, as on the server.
  public init(eventJSON: Data, conversationID: String) throws(BrowserError) {
    let event: ActionRequestEvent
    do {
      event = try JSONDecoder().decode(ActionRequestEvent.self, from: eventJSON)
    } catch {
      throw .agentActionFailed("Malformed browser.action_request event: \(error)")
    }
    if let type = event.type, type != "browser.action_request" {
      throw .agentActionFailed("Expected a browser.action_request event, got \(type).")
    }
    guard !event.action.isEmpty, !event.actionID.isEmpty else {
      throw .agentActionFailed("browser.action_request needs a non-empty action and action_id.")
    }
    self.init(
      actionID: event.actionID, action: event.action, args: event.args,
      conversationID: conversationID)
  }
}

/// The wire form of `browser.action_request`.
nonisolated private struct ActionRequestEvent: Decodable {
  let type: String?
  let actionID: String
  let action: String
  let args: [String: AgentJSONValue]

  enum CodingKeys: String, CodingKey {
    case type
    case actionID = "action_id"
    case action
    case args
  }

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    type = try container.decodeIfPresent(String.self, forKey: .type)
    actionID = try container.decode(String.self, forKey: .actionID)
    action = try container.decode(String.self, forKey: .action)
    args = try container.decodeIfPresent([String: AgentJSONValue].self, forKey: .args) ?? [:]
  }
}

/// What the relay posts back as the action's `result`:
/// `{"ok": Bool, "error"?: String, "data"?: {...}, "data_url"?: String}`.
nonisolated public struct AgentBrowserActionResult: Sendable, Hashable, Encodable {
  /// Whether the action succeeded.
  public let ok: Bool
  /// Why it failed.
  public let error: String?
  /// Action data, for example the snapshot tree or the final URL. Empty data is not sent.
  public let data: [String: AgentJSONValue]
  /// `screenshot` only: "data:image/png;base64,...".
  public let dataURL: String?

  enum CodingKeys: String, CodingKey {
    case ok
    case error
    case data
    case dataURL = "data_url"
  }

  /// Creates a result.
  public init(
    ok: Bool, error: String? = nil, data: [String: AgentJSONValue] = [:], dataURL: String? = nil
  ) {
    self.ok = ok
    self.error = error
    self.data = data
    self.dataURL = dataURL
  }

  /// A success, with optional data.
  public static func success(_ data: [String: AgentJSONValue] = [:], dataURL: String? = nil)
    -> Self
  {
    Self(ok: true, data: data, dataURL: dataURL)
  }

  /// A failure.
  public static func failure(_ message: String) -> Self {
    Self(ok: false, error: message)
  }

  /// Omits absent keys, as the Electron relay does.
  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(ok, forKey: .ok)
    try container.encodeIfPresent(error, forKey: .error)
    if !data.isEmpty {
      try container.encode(data, forKey: .data)
    }
    try container.encodeIfPresent(dataURL, forKey: .dataURL)
  }

  /// The JSON body to post.
  public func jsonData() throws(BrowserError) -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    do {
      return try encoder.encode(self)
    } catch {
      throw .agentActionFailed("Encoding the action result failed: \(error)")
    }
  }

  /// A copy with `extra` merged into `data`.
  func merging(_ extra: [String: AgentJSONValue]) -> Self {
    guard !extra.isEmpty else { return self }
    var merged = data
    merged.merge(extra) { _, new in new }
    return Self(ok: ok, error: error, data: merged, dataURL: dataURL)
  }
}

/// The upstream relay's optional tools, parsed before touching a page.
nonisolated enum AdvancedBrowserAction: Sendable, Hashable {
  enum History: String {
    case back = "go_back"
    case forward = "go_forward"
    case reload
  }
  enum Tabs: Hashable, Sendable {
    case list
    case new(URL?)
    case select(String)
    case close(String?)
  }
  enum Direction: String {
    case upwards = "up"
    case down, left, right
  }

  case history(History)
  case tabs(Tabs)
  case click(AgentElementTarget, BrowserAgentButton, count: Int)
  case hover(AgentElementTarget)
  case drag(AgentElementTarget, AgentElementTarget)
  case scroll(AgentElementTarget?, Direction, amount: Int?)
  case press(BrowserAgentKey, BrowserAgentModifiers, AgentElementTarget?)
  case select(AgentElementTarget, values: [String])
  case check(AgentElementTarget, checked: Bool)

  typealias Args = AgentAction.Args
  typealias Parser = @Sendable (Args) throws(BrowserError) -> Self

  static func parse(action: String, args: Args) throws(BrowserError) -> Self? {
    if let history = History(rawValue: action) {
      try validate(args, allowed: [])
      return .history(history)
    }
    if action == "click" && (args["button"] != nil || args["double_click"] != nil) {
      try validate(args, allowed: AgentAction.targetKeys + ["button", "double_click"])
      let name = try AgentAction.string(args, "button", maxLength: 6, required: false) ?? "left"
      guard let button = BrowserAgentButton(rawValue: name) else {
        throw .agentActionFailed("button must be left, right or middle.")
      }
      return .click(
        try AgentAction.requiredTarget(args), button,
        count: try flag(args, "double_click", default: false) ? 2 : 1)
    }
    if action == "scroll", args["direction"] == nil && args["amount"] == nil { return nil }
    guard let entry = grammar[action] else { return nil }
    try validate(args, allowed: entry.0)
    return try entry.1(args)
  }

  private static let grammar: [String: ([String], Parser)] = [
    "tabs": (["action", "tab_id", "url"], tabsAction),
    "hover": (
      AgentAction.targetKeys,
      { args throws(BrowserError) in
        .hover(try AgentAction.requiredTarget(args))
      }
    ),
    "drag": (
      ["start_ref", "start_selector", "end_ref", "end_selector", "snapshot_id"], dragAction
    ),
    "scroll": (AgentAction.targetKeys + ["direction", "amount"], scrollAction),
    "press_key": (AgentAction.targetKeys + ["key"], keyAction),
    "select_option": (AgentAction.targetKeys + ["values"], selectAction),
    "check": (
      AgentAction.targetKeys + ["checked"],
      { args throws(BrowserError) in
        .check(
          try AgentAction.requiredTarget(args), checked: try flag(args, "checked", default: true))
      }
    ),
  ]

  private static func validate(_ args: Args, allowed: [String]) throws(BrowserError) {
    if let unknown = args.keys.sorted().first(where: { !allowed.contains($0) }) {
      throw .agentActionFailed("Unsupported browser action argument \(unknown).")
    }
  }

  private static func flag(_ args: Args, _ key: String, default fallback: Bool) throws(BrowserError)
    -> Bool
  {
    guard let value = args[key] else { return fallback }
    guard case .bool(let enabled) = value else {
      throw .agentActionFailed("\(key) must be a boolean.")
    }
    return enabled
  }

  private static func tabsAction(_ args: Args) throws(BrowserError) -> Self {
    let id = try AgentAction.string(args, "tab_id", maxLength: 256, required: false)
    switch args["action"]?.stringValue {
    case "list": return .tabs(.list)
    case "new": return .tabs(.new(args["url"] == nil ? nil : try AgentAction.url(args)))
    case "select":
      guard let id, !id.isEmpty else {
        throw .agentActionFailed("tab_id is required to select a tab.")
      }
      return .tabs(.select(id))
    case "close": return .tabs(.close(id))
    default: throw .agentActionFailed("action must be list, new, select or close.")
    }
  }

  private static func dragAction(_ args: Args) throws(BrowserError) -> Self {
    func target(_ prefix: String) throws(BrowserError) -> AgentElementTarget {
      var fields: Args = [:]
      fields["ref"] = args[prefix + "ref"]
      fields["selector"] = args[prefix + "selector"]
      fields["snapshot_id"] = args["snapshot_id"]
      return try AgentAction.requiredTarget(fields)
    }
    return .drag(try target("start_"), try target("end_"))
  }

  private static func keyAction(_ args: Args) throws(BrowserError) -> Self {
    let combo = try AgentAction.string(args, "key", maxLength: 64, required: true) ?? ""
    var parts = combo.components(separatedBy: "+")
    var keyName = parts.removeLast()
    if keyName.isEmpty && parts.last?.isEmpty == true {
      keyName = "+"
      parts.removeLast()
    }
    guard let key = BrowserAgentKey(name: keyName),
      let modifiers = BrowserAgentModifiers(names: parts)
    else {
      throw .agentActionFailed("Unknown key combination \(combo).")
    }
    return .press(key, modifiers, try AgentAction.target(args))
  }

  private static func scrollAction(_ args: Args) throws(BrowserError) -> Self {
    guard let raw = args["direction"]?.stringValue, let direction = Direction(rawValue: raw) else {
      throw .agentActionFailed("direction must be up, down, left or right.")
    }
    var amount: Int?
    if let value = args["amount"] {
      guard case .number(let pixels) = value, let exact = Int(exactly: pixels), exact > 0 else {
        throw .agentActionFailed("amount must be a positive integer.")
      }
      amount = exact
    }
    return .scroll(try AgentAction.target(args), direction, amount: amount)
  }

  private static func selectAction(_ args: Args) throws(BrowserError) -> Self {
    guard case .array(let items) = args["values"], (1...100).contains(items.count) else {
      throw .agentActionFailed("values must contain between 1 and 100 options.")
    }
    var values: [String] = []
    for item in items {
      guard case .string(let value) = item, value.count <= 4096 else {
        throw .agentActionFailed("Each option must be a string of at most 4096 characters.")
      }
      values.append(value)
    }
    return .select(try AgentAction.requiredTarget(args), values: values)
  }
}

/// The element an action targets: a ref from a snapshot, or a CSS selector.
nonisolated enum AgentElementTarget: Sendable, Hashable {
  /// A `[ref=N]` from `browser_snapshot`, optionally checked against its snapshot ID.
  case ref(Int, snapshotID: String?)
  /// A CSS selector.
  case selector(String)
}

/// In-page scripts for agent actions, ported from `web/electron/src/browserActionScript.mjs`
/// so refs, snapshot IDs and stale-ref errors behave as on the desktop app. Every script
/// returns a JSON string; failures come back as `{"error": "..."}` rather than exceptions, so
/// both engines report the same message.
nonisolated enum AgentBrowserScripts {
  /// A JavaScript literal for `value`.
  static func literal(_ value: String) throws(BrowserError) -> String {
    try jsonText(value, of: "a script's text")
  }

  /// JSON text for `value`, or a failure naming `subject`.
  static func jsonText(_ value: some Encodable, of subject: String) throws(BrowserError) -> String {
    let data: Data
    do {
      data = try JSONEncoder().encode(value)
    } catch {
      throw .storageFailed("Encoding \(subject) failed: \(error.localizedDescription)")
    }
    return try utf8Text(data, of: subject)
  }

  /// Encoded JSON as text, or a failure naming `subject`.
  static func utf8Text(_ data: Data, of subject: String) throws(BrowserError) -> String {
    guard let text = String(bytes: data, encoding: .utf8) else {
      throw .storageFailed("Encoding \(subject) did not produce UTF-8.")
    }
    return text
  }

  /// The accessibility-style tree with stable `[ref=N]` ids. Refs live in
  /// `window.__omni_refs__` under `window.__omni_snapshot_id__`; a new snapshot replaces them.
  /// Returns `{snapshot_id, url, title, tree}`.
  static let snapshot = #"""
    (() => {
      const snapshotId = (crypto && crypto.randomUUID) ? crypto.randomUUID()
        : ('snap-' + Date.now() + '-' + Math.random().toString(36).slice(2, 10));
      window.__omni_refs__ = new Map();
      window.__omni_snapshot_id__ = snapshotId;
      let nextRef = 0;
      const lines = [];
      const TAG_ROLE = {
        a: 'link', button: 'button', textarea: 'textbox', select: 'combobox',
        nav: 'navigation', main: 'main', header: 'banner', footer: 'contentinfo',
        form: 'form', section: 'region', article: 'article', aside: 'complementary',
        ul: 'list', ol: 'list', li: 'listitem', img: 'image', label: 'label',
        table: 'table', tr: 'row', td: 'cell', th: 'columnheader',
        dialog: 'dialog', summary: 'button', details: 'group',
      };
      const isInteractiveTag = (tag) => tag === 'a' || tag === 'button' || tag === 'input' ||
        tag === 'textarea' || tag === 'select' || tag === 'label' || tag === 'summary';
      const isHeading = (tag) => tag && tag.length === 2 && tag[0] === 'h' && tag[1] >= '1' &&
        tag[1] <= '6';
      function getRole(el) {
        const explicit = el.getAttribute && el.getAttribute('role');
        if (explicit) return explicit;
        const tag = el.tagName && el.tagName.toLowerCase();
        if (!tag) return null;
        if (tag === 'input') {
          const t = (el.type || 'text').toLowerCase();
          if (t === 'submit' || t === 'button' || t === 'reset') return 'button';
          if (t === 'checkbox') return 'checkbox';
          if (t === 'radio') return 'radio';
          if (t === 'range') return 'slider';
          if (t === 'hidden') return null;
          return 'textbox';
        }
        if (isHeading(tag)) return 'heading';
        if (TAG_ROLE[tag]) return TAG_ROLE[tag];
        if (el.hasAttribute && (el.hasAttribute('tabindex') || el.hasAttribute('onclick'))) {
          return 'generic';
        }
        return null;
      }
      function getName(el, depth = 0) {
        if (depth > 4) return '';
        if (el.getAttribute) {
          for (const attribute of ['aria-label', 'alt', 'placeholder', 'title']) {
            const value = el.getAttribute(attribute);
            if (value) return value;
          }
        }
        const tag = el.tagName && el.tagName.toLowerCase();
        if (tag === 'input' && el.value && el.type !== 'password') {
          return String(el.value).slice(0, 80);
        }
        let text = '';
        for (const node of el.childNodes) {
          if (node.nodeType === 3) text += node.textContent;
          else if (node.nodeType === 1) {
            const childTag = node.tagName && node.tagName.toLowerCase();
            if (depth === 0 && isInteractiveTag(childTag)) continue;
            text += getName(node, depth + 1);
          }
          if (text.length > 80) break;
        }
        return text.trim().replace(/\s+/g, ' ').slice(0, 80);
      }
      function isVisible(el) {
        if (!el.getBoundingClientRect) return false;
        const style = window.getComputedStyle(el);
        if (style.display === 'none' || style.visibility === 'hidden') return false;
        if (style.opacity === '0') return false;
        const rect = el.getBoundingClientRect();
        return rect.width > 0 && rect.height > 0;
      }
      function walk(el, depth) {
        if (!(el instanceof Element)) return;
        if (!isVisible(el)) return;
        const role = getRole(el);
        let childDepth = depth;
        if (role !== null && role !== 'generic') {
          const ref = ++nextRef;
          window.__omni_refs__.set(ref, new WeakRef(el));
          const name = getName(el);
          let line = '  '.repeat(depth) + '- ' + role;
          if (name) line += ' ' + JSON.stringify(name);
          line += ' [ref=' + ref + ']';
          lines.push(line);
          childDepth = depth + 1;
        }
        for (const child of el.children) walk(child, childDepth);
      }
      if (document.body) walk(document.body, 0);
      return JSON.stringify({
        snapshot_id: snapshotId, url: window.location.href, title: document.title,
        tree: lines.join('\n'),
      });
    })()
    """#

  /// Statements that set `el` to the target or throw the desktop app's precise error.
  static func findElement(_ target: AgentElementTarget) throws(BrowserError) -> String {
    switch target {
    case .ref(let ref, let snapshotID):
      var idCheck = ""
      if let snapshotID {
        let id = try literal(snapshotID)
        idCheck =
          "if (window.__omni_snapshot_id__ !== \(id)) throw new Error('snapshot ' + "
          + "\(id) + ' was superseded by ' + (window.__omni_snapshot_id__ || '(none)') "
          + "+ ' — call browser_snapshot again'); "
      }
      return idCheck
        + "if (!window.__omni_refs__) throw new Error('no snapshot in this page — call "
        + "browser_snapshot first'); "
        + "if (!window.__omni_refs__.has(\(ref))) throw new Error('ref ' + \(ref) + ' not in "
        + "snapshot — call browser_snapshot again'); "
        + "const el = window.__omni_refs__.get(\(ref)).deref(); "
        + "if (!el) throw new Error('ref ' + \(ref) + ' was garbage-collected — call "
        + "browser_snapshot again'); "
    case .selector(let selector):
      let quoted = try literal(selector)
      return "const el = document.querySelector(\(quoted)); "
        + "if (!el) throw new Error('selector not found: ' + \(quoted)); "
    }
  }

  /// Wraps statements that may throw so the script returns `{"error": message}` instead.
  static func guarded(_ body: String) -> String {
    "(() => { try { \(body) } catch (e) { return JSON.stringify({ error: String(e && "
      + "e.message || e) }); } })()"
  }

  /// Scrolls the target to the middle of the viewport and returns
  /// `{x, y, width, height, editable, tag}`, the center in viewport CSS pixels.
  static func locate(_ target: AgentElementTarget) throws(BrowserError) -> String {
    try guarded(
      findElement(target)
        + "el.scrollIntoView({ block: 'center', inline: 'center' }); "
        + "const r = el.getBoundingClientRect(); const tag = el.tagName.toLowerCase(); "
        + "const nonText = ['button', 'submit', 'reset', 'checkbox', 'radio', 'file', 'image', "
        + "'range', 'color', 'hidden']; "
        + "const editable = el.isContentEditable || tag === 'textarea' || (tag === 'input' && "
        + "!nonText.includes((el.type || 'text').toLowerCase())); "
        + "return JSON.stringify({ x: r.x + r.width / 2, y: r.y + r.height / 2, width: r.width, "
        + "height: r.height, editable, tag, inputType: el.type || null });")
  }

  /// Focuses the target and selects its contents, so typed text replaces them.
  static func focusAndSelect(_ target: AgentElementTarget) throws(BrowserError) -> String {
    try guarded(
      findElement(target)
        + "if (document.activeElement !== el && typeof el.focus === 'function') el.focus(); "
        + "if ((el.tagName === 'INPUT' || el.tagName === 'TEXTAREA') && "
        + "typeof el.select === 'function') { el.select(); } "
        + "else if (el.isContentEditable) { const range = document.createRange(); "
        + "range.selectNodeContents(el); const selection = getSelection(); "
        + "selection.removeAllRanges(); selection.addRange(range); } "
        + "return JSON.stringify({ focused: document.activeElement === el });")
  }

  /// Focuses the target without selecting.
  static func focus(_ target: AgentElementTarget) throws(BrowserError) -> String {
    try guarded(
      findElement(target)
        + "if (typeof el.focus === 'function') el.focus(); "
        + "return JSON.stringify({ focused: document.activeElement === el });")
  }

  /// The target's `value` (inputs) or text (other elements).
  static func value(_ target: AgentElementTarget) throws(BrowserError) -> String {
    try guarded(
      findElement(target)
        + "const value = ('value' in el) ? String(el.value) : String(el.textContent || ''); "
        + "return JSON.stringify({ value, hasValue: 'value' in el });")
  }

  /// The viewport center, `{x, y}`.
  static let viewportCenter =
    "JSON.stringify({ x: window.innerWidth / 2, y: window.innerHeight / 2 })"

  /// `{href, readyState, title}` of the current document.
  static let documentState =
    "JSON.stringify({ href: location.href, readyState: document.readyState, "
    + "title: document.title })"
}

extension AgentBrowserScripts {
  /// Measure both elements in the same layout, after scrolling, so the press lands on the source.
  static func dragPoints(from: AgentElementTarget, to: AgentElementTarget) throws(BrowserError)
    -> String
  {
    try guarded(
      """
      const source = (() => { \(findElement(from)) return el; })();
      const dest = (() => { \(findElement(to)) return el; })();
      dest.scrollIntoView({block:'nearest', inline:'nearest'});
      source.scrollIntoView({block:'nearest', inline:'nearest'});
      function center(node) {
        const rect = node.getBoundingClientRect(), x = rect.x + rect.width / 2, y = rect.y + rect.height / 2;
        if (!rect.width || !rect.height || !node.contains(document.elementFromPoint(x,y)))
          throw new Error('Both drag elements must be visible and uncovered.');
        return [x,y];
      }
      const [startX,startY] = center(source), [endX,endY] = center(dest);
      return JSON.stringify({startX,startY,endX,endY});
      """)
  }

  static func dropPoint(_ target: AgentElementTarget) throws(BrowserError) -> String {
    try guarded(
      """
      \(findElement(target))
      const rect = el.getBoundingClientRect(), x = rect.x + rect.width / 2, y = rect.y + rect.height / 2;
      if (!rect.width || !rect.height || !el.contains(document.elementFromPoint(x, y)))
        throw new Error('The drop target moved off screen or became covered.');
      return JSON.stringify({centerX:x, centerY:y});
      """)
  }

  static func setFieldValue(_ target: AgentElementTarget, text: String) throws(BrowserError)
    -> String
  {
    try guarded(
      findElement(target) + """
        if (el.disabled || el.readOnly) throw new Error('The field is not editable.');
        const text = \(literal(text)), previous = el.value;
        el.value = text;
        if (el.value !== text) { el.value = previous; throw new Error('The field did not accept that value.'); }
        for (const name of ['input','change']) el.dispatchEvent(new Event(name, {bubbles:true}));
        return JSON.stringify({value:el.value,hasValue:true});
        """)
  }

  /// Native selects use their DOM selection API and notify the page after all values validate.
  static func select(_ target: AgentElementTarget, values: [String]) throws(BrowserError) -> String
  {
    try guarded(
      findElement(target) + """
        if (el.tagName !== 'SELECT' || el.disabled) throw new Error('Expected an enabled native select.');
        const values = \(jsonText(values, of: "select values")), options = [...el.options];
        if (!el.multiple && values.length > 1) throw new Error('This select accepts one value.');
        const chosen = values.map(value => {
          const opt = options.find(o => o.value === value) || options.find(o => o.label.trim() === value);
          if (!opt || opt.disabled || opt.parentElement?.closest('optgroup[disabled]'))
            throw new Error('No enabled option matches ' + value);
          return opt;
        });
        for (const option of options) option.selected = chosen.includes(option);
        for (const name of ['input','change']) el.dispatchEvent(new Event(name,{bubbles:true}));
        return JSON.stringify({selected:[...el.selectedOptions].map(option => option.value)});
        """)
  }

  static func checkState(_ target: AgentElementTarget) throws(BrowserError) -> String {
    try guarded(
      findElement(target) + """
        const node = el.closest('label')?.control || el.closest('[role=checkbox],[role=radio],[role=switch],input') || el;
        const native = node.tagName === 'INPUT' && ['checkbox','radio'].includes(node.type);
        if (!native && !['checkbox','radio','switch'].includes(node.getAttribute('role')))
          throw new Error('Expected a checkbox, radio button or switch.');
        if (node.disabled || node.getAttribute('aria-disabled') === 'true') throw new Error('The control is disabled.');
        return JSON.stringify({checked:native ? node.checked : node.getAttribute('aria-checked') === 'true',
          radio: native ? node.type === 'radio' : node.getAttribute('role') === 'radio'});
        """)
  }

  static func scrollState(_ target: AgentElementTarget?, direction: AdvancedBrowserAction.Direction)
    throws(BrowserError) -> String
  {
    let start: String
    if let target {
      start = try findElement(target)
    } else {
      start = "const el = document.scrollingElement;"
    }
    let vertical = direction == .upwards || direction == .down
    let forward = direction == .right || direction == .down
    return guarded(
      start + """
        const vertical = \(vertical), root = document.scrollingElement;
        function scrollable(node) {
          const style = getComputedStyle(node), overflow = vertical ? style.overflowY : style.overflowX;
          return /(auto|scroll|overlay)/.test(overflow) && (vertical ? node.scrollHeight > node.clientHeight : node.scrollWidth > node.clientWidth);
        }
        let node = el;
        while (node && node !== root && !scrollable(node)) node = node.parentElement;
        node ||= root;
        const size = vertical ? node.clientHeight : node.clientWidth;
        const max = (vertical ? node.scrollHeight : node.scrollWidth) - size;
        const rtl = !vertical && getComputedStyle(node).direction === 'rtl', pos = vertical ? node.scrollTop : node.scrollLeft;
        const rect = el.getBoundingClientRect(), x = el === root ? innerWidth / 2 : rect.x + rect.width / 2;
        const y = el === root ? innerHeight / 2 : rect.y + rect.height / 2;
        return JSON.stringify({centerX:x,centerY:y,left:node.scrollLeft,top:node.scrollTop,extent:size,container:node === root ? 'page' : node.tagName.toLowerCase(),
          atEnd:\(forward) ? pos >= (rtl ? 0 : max) - 1 : pos <= (rtl ? -max : 0) + 1});
        """)
  }
}
