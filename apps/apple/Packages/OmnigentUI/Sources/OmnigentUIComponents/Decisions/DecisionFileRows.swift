import Foundation
public import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

#if os(macOS)
  typealias DecisionFilesBase = NSView
  typealias DecisionFileSymbol = NSImage
#else
  typealias DecisionFilesBase = UIView
  typealias DecisionFileSymbol = UIImage
#endif

/// One native accessibility element per changed path, sized by the enclosing request card.
struct DecisionFileRows {
  let files: [DecisionFileChange]
  let code: MessageCodeFont
}

#if os(macOS)
  extension DecisionFileRows: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = DecisionFilesView
    func makeControl(context: Context) -> DecisionFilesView { DecisionFilesView(frame: .zero) }
    func refresh(_ view: DecisionFilesView, context: Context) {
      view.update(files, style: DecisionFileStyle(context.environment, code: code))
    }
    func measure(_ proposal: ControlSizeLimit, control nsView: DecisionFilesView, context: Context)
      -> CGSize?
    {
      nsView.size(at: proposal.width)
    }
  }
#else
  extension DecisionFileRows: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = DecisionFilesView
    func makeControl(context: Context) -> DecisionFilesView { DecisionFilesView(frame: .zero) }
    func refresh(_ view: DecisionFilesView, context: Context) {
      view.update(files, style: DecisionFileStyle(context.environment, code: code))
    }
    func measure(_ proposal: ControlSizeLimit, control uiView: DecisionFilesView, context: Context)
      -> CGSize?
    {
      uiView.size(at: proposal.width)
    }
  }
#endif

struct DecisionFileStyle: Equatable {
  let name: PlatformFont
  let caption: PlatformFont
  let primary: PlatformColor
  let secondary: PlatformColor
  let added: PlatformColor
  let removed: PlatformColor
  let separator: PlatformColor
  let rtl: Bool
  let pixel: CGFloat

  init(_ environment: NativeViewContext, code: MessageCodeFont) {
    #if os(macOS)
      let base = NSFont.preferredFont(forTextStyle: .caption1)
      name = code.font(size: 12, weight: code.isHeavier ? .medium : .regular)
      separator = .separatorColor
    #else
      let traits = UITraitCollection(
        preferredContentSizeCategory: environment.dynamicTypeSize.category)
      let base = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traits)
      if environment.layoutWidth == .compact {
        let footnote = UIFont.preferredFont(forTextStyle: .footnote, compatibleWith: traits)
        name = .monospacedSystemFont(ofSize: footnote.pointSize, weight: .regular)
      } else {
        name = code.font(size: 12, weight: code.isHeavier ? .medium : .regular)
      }
      separator = .separator
    #endif
    caption = .monospacedDigitSystemFont(ofSize: base.pointSize, weight: .regular)
    primary = NativeColor.primaryText.resolved(in: environment)
    secondary = NativeColor.secondaryText.resolved(in: environment)
    added = ThemeColor.diffAdded.resolve(in: environment)
    removed = ThemeColor.diffRemoved.resolve(in: environment)
    rtl = environment.layoutDirection == .rightToLeft
    pixel = 1 / max(1, environment.displayScale)
  }

  func text(_ value: String, font: PlatformFont, color: PlatformColor, truncation: NSLineBreakMode)
    -> NSAttributedString
  {
    let paragraph = NSMutableParagraphStyle()
    paragraph.baseWritingDirection = rtl ? .rightToLeft : .leftToRight
    paragraph.alignment = rtl ? .right : .left
    paragraph.lineBreakMode = truncation
    return NSAttributedString(
      string: value, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
  }

  func symbol(_ kind: DecisionFileChange.Kind?) -> DecisionFileSymbol? {
    let symbol = FileChangeList.symbol(kind)
    #if os(macOS)
      return NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
        .withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [secondary]))
    #else
      return UIImage(systemName: symbol)?.withTintColor(secondary, renderingMode: .alwaysOriginal)
    #endif
  }
}

final class DecisionFilesView: DecisionFilesBase {
  private var rows: [DecisionFileRow] = []
  private var files: [DecisionFileChange] = []
  private var style: DecisionFileStyle?

  func update(_ files: [DecisionFileChange], style: DecisionFileStyle) {
    guard files != self.files || style != self.style else { return }
    if !self.files.elementsEqual(files, by: { $0.id == $1.id }) {
      var available = Dictionary(grouping: zip(self.files, rows).reversed(), by: { $0.0.id })
      rows = files.map { file in
        if let previous = available[file.id]?.popLast() { return previous.1 }
        let row = DecisionFileRow(frame: .zero)
        addSubview(row)
        return row
      }
      for unused in available.values {
        for (_, row) in unused { row.removeFromSuperview() }
      }
    }
    self.files = files
    self.style = style
    for (index, row) in rows.enumerated() {
      row.update(files[index], style: style, divides: index > 0)
    }
    #if os(macOS)
      setAccessibilityChildren(rows)
      needsLayout = true
    #else
      accessibilityElements = rows
      setNeedsLayout()
    #endif
    invalidateIntrinsicContentSize()
  }

  func size(at proposed: CGFloat?) -> CGSize {
    let width =
      proposed.flatMap { $0.isFinite ? max(0, $0) : nil } ?? rows.map(\.idealWidth).max() ?? 0
    return CGSize(width: width, height: rows.reduce(0) { $0 + $1.height(at: width) })
  }

  private func placeRows() {
    var top: CGFloat = 0
    for row in rows {
      let height = row.height(at: bounds.width)
      row.frame = CGRect(x: 0, y: top, width: bounds.width, height: height)
      top += height
    }
  }

  #if os(macOS)
    override var isFlipped: Bool { true }
    override func layout() {
      super.layout()
      placeRows()
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      placeRows()
    }
  #endif
}

/// A changed path and its line counts, drawn together and read as a single file.
final class DecisionFileRow: DecisionFilesBase {
  private struct Content {
    let file: DecisionFileChange
    let style: DecisionFileStyle
    let name: NSAttributedString
    let directory: NSAttributedString?
    let suffix: [NSAttributedString]
    let symbol: DecisionFileSymbol?
    let symbolSize: CGFloat
    let nameHeight: CGFloat
    let idealWidth: CGFloat
    let directoryHeight: CGFloat
    let suffixSizes: [CGSize]
    let label: String

    init(_ file: DecisionFileChange, style: DecisionFileStyle) {
      self.file = file
      self.style = style
      let path = DecisionPath(file.path)
      name = style.text(
        path.name, font: style.name, color: style.primary, truncation: .byTruncatingMiddle)
      directory = path.directory.map {
        style.text($0, font: style.caption, color: style.secondary, truncation: .byTruncatingHead)
      }
      let kind = FileChangeList.kindLabel(file.kind)
      let added = file.shownAdded.map { "+\($0)" }
      let removed = file.shownRemoved.map { "−\($0)" }
      let details = [(kind, style.secondary), (added, style.added), (removed, style.removed)]
      suffix = details.compactMap { text, color in
        text.map {
          style.text($0, font: style.caption, color: color, truncation: .byTruncatingTail)
        }
      }
      symbol = style.symbol(file.kind)
      symbolSize = ceil(style.caption.pointSize)
      nameHeight = ceil(name.size().height)
      directoryHeight = ceil(directory?.size().height ?? 0)
      suffixSizes = suffix.map {
        CGSize(width: ceil($0.size().width), height: ceil($0.size().height))
      }
      let pathWidth = max(ceil(name.size().width), ceil(directory?.size().width ?? 0))
      idealWidth =
        Theme.Spacing.medium * 2 + symbolSize + Theme.Spacing.small + pathWidth
        + suffixSizes.reduce(0) { $0 + Theme.Spacing.small + $1.width }
      label = [
        file.path, kind, file.shownAdded.map { "\($0) lines added" },
        file.shownRemoved.map { "\($0) removed" },
      ]
      .compactMap(\.self).joined(separator: ", ")
    }
  }

  private struct Layout {
    var width: CGFloat
    var height: CGFloat = 0
    var symbol = CGRect.zero
    var name = CGRect.zero
    var directory = CGRect.zero
    var suffix = [CGRect]()

    init(width: CGFloat, content: Content, divides: Bool) {
      self.width = width
      let inset = Theme.Spacing.medium
      let gap = Theme.Spacing.small
      let top = gap + (divides ? content.style.pixel : 0)
      let trailing = max(inset, width - inset)
      let leading = min(trailing, inset + content.symbolSize + gap)
      func frame(_ offset: CGFloat, _ top: CGFloat, _ size: CGSize) -> CGRect {
        let position = content.style.rtl ? width - offset - size.width : offset
        return CGRect(origin: CGPoint(x: position, y: top), size: size)
      }
      let required = content.suffixSizes.reduce(0) { $0 + $1.width + gap }
      let below = required > 0 && trailing - leading - required < content.style.name.pointSize * 6
      let pathWidth = max(0, trailing - leading - (below ? 0 : required))
      let symbolWidth = min(content.symbolSize, max(0, trailing - inset))
      symbol = frame(inset, top, CGSize(width: symbolWidth, height: symbolWidth))
      name = frame(leading, top, CGSize(width: pathWidth, height: content.nameHeight))
      var bottom = max(name.maxY, symbol.maxY)
      if content.directory != nil {
        directory = frame(
          leading, name.maxY + Theme.Spacing.tiny,
          CGSize(width: pathWidth, height: content.directoryHeight))
        bottom = max(bottom, directory.maxY)
      }
      var offset = below ? leading : leading + pathWidth + gap
      var lineTop = below ? bottom + Theme.Spacing.tiny : top
      for size in content.suffixSizes {
        if below, offset > leading, offset + size.width > trailing {
          offset = leading
          lineTop = bottom + Theme.Spacing.tiny
        }
        let rect = frame(
          offset, lineTop,
          CGSize(width: min(size.width, max(0, trailing - offset)), height: size.height))
        suffix.append(rect)
        bottom = max(bottom, rect.maxY)
        offset += size.width + gap
      }
      height = ceil(bottom + gap)
    }
  }

  private var content: Content?
  private var metrics: Layout?
  private var divides = false

  func update(_ file: DecisionFileChange, style: DecisionFileStyle, divides: Bool) {
    let changed = content?.file != file || content?.style != style
    guard changed || self.divides != divides else { return }
    if changed { content = Content(file, style: style) }
    self.divides = divides
    metrics = nil
    #if os(macOS)
      setAccessibilityElement(true)
      setAccessibilityRole(.staticText)
      setAccessibilityLabel(content?.label)
      toolTip = file.path
      needsDisplay = true
    #else
      isOpaque = false
      contentMode = .redraw
      isAccessibilityElement = true
      accessibilityTraits = .staticText
      accessibilityLabel = content?.label
      setNeedsDisplay()
    #endif
  }

  private func layout(at width: CGFloat) -> Layout? {
    guard let content else { return nil }
    if let metrics, metrics.width == width { return metrics }
    let layout = Layout(width: width, content: content, divides: divides)
    metrics = layout
    return layout
  }

  var idealWidth: CGFloat { content?.idealWidth ?? 0 }

  func height(at width: CGFloat) -> CGFloat { layout(at: width)?.height ?? 0 }

  #if os(macOS)
    override var isFlipped: Bool { true }
    @objc var drawnText: String {
      guard let content else { return "" }
      return
        ([content.name.string, content.directory?.string].compactMap(\.self)
        + content.suffix.map(\.string))
        .joined(separator: "\n")
    }
  #endif

  override func draw(_ rect: CGRect) {
    guard let content, let layout = layout(at: bounds.width) else { return }
    #if os(macOS)
      let context = NSGraphicsContext.current?.cgContext
    #else
      let context = UIGraphicsGetCurrentContext()
    #endif
    if divides {
      context?.setFillColor(content.style.separator.cgColor)
      context?.fill(CGRect(x: 0, y: 0, width: bounds.width, height: content.style.pixel))
    }
    content.symbol?.draw(in: layout.symbol)
    content.name.draw(in: layout.name)
    content.directory?.draw(in: layout.directory)
    for (text, frame) in zip(content.suffix, layout.suffix) { text.draw(in: frame) }
  }
}

extension DecisionFileChange {
  /// Lines added, when known and not zero.
  var shownAdded: Int? { added.flatMap { $0 == 0 ? nil : $0 } }
  /// Lines removed, when known and not zero.
  var shownRemoved: Int? { removed.flatMap { $0 == 0 ? nil : $0 } }
}

/// A file path read basename first: "SessionRow.swift" in "Omni/iOS".
nonisolated struct DecisionPath: Hashable, Sendable {
  /// The last component.
  let name: String
  /// Everything before it, or `nil` for a bare name.
  let directory: String?

  init(_ path: String) {
    let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
    guard let slash = trimmed.lastIndex(of: "/") else {
      name = trimmed
      directory = nil
      return
    }
    name = String(trimmed[trimmed.index(after: slash)...])
    let parent = String(trimmed[..<slash])
    directory = parent.isEmpty ? "/" : parent
  }
}

/// Reads the core's tool-input preview (`name({...})`, pretty JSON with escaped strings): the
/// edits it carries as one unified diff, or the JSON with its strings unescaped.
nonisolated enum ToolInputPreview {
  /// The diff the input carries: `apply_patch` changes and patches, unified diffs in any string
  /// value, and `Edit`/`MultiEdit` `old_string`/`new_string` pairs. `nil` when there is none.
  static func diff(in preview: String) -> DiffSummary? {
    guard let object = json(in: preview) else { return DiffSummary.parse(preview) }
    let texts = diffTexts(in: object, path: nil)
    guard !texts.isEmpty else { return nil }
    return DiffSummary.parse(texts.joined(separator: "\n"))
  }

  /// The preview with JSON string escapes (`\n`, `\t`, `\"`, `\\`, `\uXXXX`) turned into the
  /// characters they stand for. Structure, order and indentation are kept.
  static func unescaped(_ preview: String) -> String {
    var output = ""
    var inString = false
    var characters = preview.makeIterator()
    while let character = characters.next() {
      guard inString else {
        if character == "\"" { inString = true }
        output.append(character)
        continue
      }
      switch character {
      case "\"":
        inString = false
        output.append(character)
      case "\\":
        guard let escaped = characters.next() else {
          output.append(character)
          break
        }
        output.append(contentsOf: unescape(escaped, rest: &characters))
      default:
        output.append(character)
      }
    }
    return output
  }

  private static func unescape(_ escaped: Character, rest: inout String.Iterator) -> String {
    switch escaped {
    case "n": return "\n"
    case "t": return "\t"
    case "r": return ""
    case "u":
      let digits = String((0..<4).compactMap { _ in rest.next() })
      guard digits.count == 4, let value = UInt32(digits, radix: 16),
        let scalar = Unicode.Scalar(value)
      else { return "\\u" + digits }
      return String(Character(scalar))
    default: return String(escaped)
    }
  }

  /// The JSON value of a `{...}` or `name({...})` preview, or `nil` when it is not JSON.
  private static func json(in preview: String) -> Any? {
    var body = Substring(preview.trimmingCharacters(in: .whitespacesAndNewlines))
    if let open = body.firstIndex(of: "("), body.first != "{", body.first != "[" {
      body = body[body.index(after: open)...]
      if body.last == ")" { body = body.dropLast() }
    }
    guard body.first == "{" || body.first == "[", let data = String(body).data(using: .utf8)
    else { return nil }
    do {
      return try JSONSerialization.jsonObject(with: data)
    } catch {
      // A truncated or non-JSON preview: shown as text, unescaped.
      return nil
    }
  }

  private static let pathKeys = ["path", "file_path", "filePath", "file", "filename"]

  /// Unified diff texts found in `value`, each with file headers when the path is known.
  private static func diffTexts(in value: Any, path: String?) -> [String] {
    if let array = value as? [Any] {
      return array.flatMap { diffTexts(in: $0, path: path) }
    }
    guard let dictionary = value as? [String: Any] else {
      guard let text = value as? String, let diff = DiffSummary.parse(text) else { return [] }
      return [diff.files.isEmpty ? headed(text, path: path) : text]
    }
    let path = pathKeys.lazy.compactMap { dictionary[$0] as? String }.first ?? path
    if let old = string(dictionary, oldKeys), let new = string(dictionary, newKeys) {
      guard old != new else { return [] }
      let body = pairLines(old: old, new: new).joined(separator: "\n")
      // Without a path, a hunk marker still marks the text as a diff.
      return [path == nil ? "@@ edit @@\n" + body : headed(body, path: path)]
    }
    return dictionary.keys.sorted().flatMap { key in
      dictionary[key].map { diffTexts(in: $0, path: path) } ?? []
    }
  }

  /// Each harness's key for an edit's old and new text (Claude, Pi, OpenCode).
  private static let oldKeys = ["old_string", "oldText", "oldString"]
  private static let newKeys = ["new_string", "newText", "newString"]
  /// Unchanged lines kept around a change, as the web's edit diff.
  private static let contextLines = 2

  private static func string(_ dictionary: [String: Any], _ keys: [String]) -> String? {
    keys.lazy.compactMap { dictionary[$0] as? String }.first
  }

  /// One replacement as diff lines: lines both sides share at the start and end are context
  /// (the nearest few kept), the rest removed then added.
  static func pairLines(old: String, new: String) -> [String] {
    let before = old.isEmpty ? [] : old.components(separatedBy: "\n")
    let after = new.isEmpty ? [] : new.components(separatedBy: "\n")
    var prefix = 0
    while prefix < min(before.count, after.count), before[prefix] == after[prefix] { prefix += 1 }
    var suffix = 0
    while suffix < min(before.count, after.count) - prefix,
      before[before.count - 1 - suffix] == after[after.count - 1 - suffix]
    {
      suffix += 1
    }
    let leading = before[max(0, prefix - contextLines)..<prefix].map { " " + $0 }
    let removed = before[prefix..<(before.count - suffix)].map { "-" + $0 }
    let added = after[prefix..<(after.count - suffix)].map { "+" + $0 }
    let trailingEnd = min(before.count, before.count - suffix + contextLines)
    let trailing = before[(before.count - suffix)..<trailingEnd].map { " " + $0 }
    return leading + removed + added + trailing
  }

  private static func headed(_ text: String, path: String?) -> String {
    guard let path else { return text }
    return "--- a/\(path)\n+++ b/\(path)\n" + text
  }
}

/// A gated tool's input on an approval card: its edits as a tinted diff, or its JSON with
/// strings unescaped. Long input starts folded to a few lines, with Show all. On a phone the
/// code is 13 pt and wraps; the full-screen review unfolds it and can scroll lines instead.
struct PreviewBlock {
  let text: String

  func makeView(in context: NativeViewContext) -> NativeView {
    let width = context.layoutWidth
    let layout = context.decisionCodeLayout
    let foldedLines = width == .compact ? DecisionPayloadSize.compactLines : 12
    let wraps = layout.wraps(width)
    let code = DecisionCode.font(width)
    let host = NativeSlot(frame: .zero)
    if let diff = ToolInputPreview.diff(in: text) {
      let expanded = DiffView(diff: diff, codeFont: code, wrapsLines: wraps)
      if layout.isFullScreen { return expanded.makeView(in: context) }
      host.content = DiffView(
        diff: diff, maxLines: foldedLines,
        showAll: { [weak host] in
          guard let host, let panel = host.content as? BoundControl<DiffView> else { return }
          panel.apply(expanded, in: context)
          host.invalidateMeasurement()
        },
        codeFont: code, wrapsLines: wraps
      ).makeView(in: context)
      return host
    }
    let plain = ToolInputPreview.unescaped(text)
    let lines = plain.components(separatedBy: "\n")
    let folded = !layout.isFullScreen && lines.count > foldedLines
    func block(_ text: String) -> NativeView {
      let inner = NativeStack(
        insets: .init(Theme.Spacing.medium),
        views: [
          contentLabel(text, font: code, selectable: true)
        ])
      inner.backdrop = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.medium)
      if layout.isFullScreen && !wraps {
        return NativeScrollPane(content: inner, axis: .horizontal)
      }
      return inner
    }
    if folded {
      let button = ShowAllButton(hidden: lines.count - foldedLines) { [weak host] in
        host?.content = NativeScrollPane(content: block(plain), maximumHeight: 480)
      }
      host.content = NativeStack(views: [
        block(lines.prefix(foldedLines).joined(separator: "\n")), button.makeView(in: context),
      ])
    } else {
      host.content = block(plain)
    }
    return host
  }
}

enum DecisionCodeLayout: Hashable {
  /// Inline: wrap on a phone, scroll elsewhere.
  case automatic
  /// The full-screen review, wrapping or not.
  case fullScreen(wraps: Bool)

  var isFullScreen: Bool {
    if case .fullScreen = self { return true }
    return false
  }

  func wraps(_ width: LayoutWidth) -> Bool {
    switch self {
    case .automatic: width == .compact
    case .fullScreen(let wraps): wraps
    }
  }
}

extension NativeViewContext {
  var decisionCodeLayout: DecisionCodeLayout {
    get { self[DecisionCodeLayoutOption.self] }
    set { self[DecisionCodeLayoutOption.self] = newValue }
  }

  private enum DecisionCodeLayoutOption: NativeContextKey {
    static let defaultValue = DecisionCodeLayout.automatic
  }
}

/// "Show all" under a folded preview, naming how many lines are hidden.
struct ShowAllButton {
  let hidden: Int
  let action: @MainActor () -> Void

  static func title(_ hidden: Int) -> String {
    String(localized: "Show all \u{00B7} \(hidden) more \(hidden == 1 ? "line" : "lines")")
  }

  func makeView(in context: NativeViewContext) -> NativeView {
    ContentAction(Self.title(hidden), in: context, action: action).named("preview-show-all")
  }
}

extension DecisionResponse {
  /// The card's local receipt until its confirmed transcript row arrives.
  public var answeredPhase: DecisionPhase {
    switch self {
    case .form(let values), .formWithNotes(let values, _):
      .answered(summary: summary, values: values)
    default: .answered(summary: summary)
    }
  }
}

struct SubmittedQuestionReceipt {
  let card: DecisionCard
  let phase: DecisionPhase
  private let fields: [FormField]
  private let values: [String: ElicitationValue]

  init?(card: DecisionCard, phase: DecisionPhase) {
    guard case .answered(_, let values) = phase, !values.isEmpty,
      case .form(let fields) = card.kind, DecisionQuestionTitle.asksQuestions(card)
    else { return nil }
    self.card = card
    self.phase = phase
    self.fields = fields.filter { !$0.isSecret }
    self.values = values
  }

  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(
      .vertical, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.medium))
    stack.backdrop = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.large)
    stack.append(DecisionFooter(card: card, phase: phase, isReadOnly: true).makeView(in: context))
    if card.isMirrored { stack.append(DecisionRequesterLine(card: card).makeView(in: context)) }
    for field in fields {
      if let value = values[field.key] {
        stack.append(
          contentLabel(field.title, font: context.font(.caption1), color: .secondaryText))
        stack.append(SubmittedAnswerText(values: answerStrings(value)).makeView(in: context))
      }
    }
    return stack
  }

  private func answerStrings(_ value: ElicitationValue) -> [String] {
    switch value {
    case .text(let text): [text]
    case .textList(let texts): texts
    case .integer(let number): [String(number)]
    case .number(let number): [String(number)]
    case .bool(let yes): [String(yes)]
    case .null: []
    }
  }
}

/// An answer's surrounding text stays literal. Only the tagged session opens on click.
struct SubmittedAnswerText {
  let values: [String]

  func makeView(in context: NativeViewContext) -> NativeView {
    let parts = values.map(AnswerSessionTag.splitSubmitted).joined(separator: [.text(", ")])
    if !parts.contains(where: { if case .session = $0 { true } else { false } }) {
      return contentLabel(
        values.joined(separator: ", "), font: context.font(.callout), selectable: true)
    }
    let flow = FlowLayout(spacing: 0)
    for part in parts {
      switch part {
      case .text(let text):
        flow.addSubview(contentLabel(text, font: context.font(.callout), selectable: true))
      case .session(let id, let title, let subagent):
        let symbol = subagent ? "arrow.triangle.branch" : "bubble.left"
        if let open = context.conversationActions.openSession {
          let button = ContentAction("@\(title)", symbol: symbol, in: context) { open(id) }
          button.explain(subagent ? "Open subagent" : "Open session")
          flow.addSubview(button.named("answered-session-\(id)"))
        } else {
          flow.addSubview(contentCaption("@\(title)", symbol: symbol, in: context))
        }
      }
    }
    return flow
  }
}

struct AnsweredApprovalLine {
  let card: DecisionCard
  let phase: DecisionPhase

  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(
      .vertical, spacing: Theme.Spacing.small,
      insets: .init(horizontal: Theme.Spacing.card, vertical: Theme.Spacing.medium))
    stack.backdrop = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.large)
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    row.append(DecisionStateGlyph(card: card, phase: phase).makeView(in: context))
    if case .answered(let summary, _) = phase {
      let label = contentLabel(
        "\(summary) · \(DecisionSummary(card).plain)", font: context.font(.callout), lines: 1)
      label.lineBreakMode = .byTruncatingMiddle
      row.append(label, share: 1)
    }
    row.append(
      contentLabel("Waiting for the server", font: context.font(.caption1), color: .secondaryText))
    stack.append(row.named("\(context.decisionIDPrefix)decision-status-\(card.id)"))
    if card.isMirrored { stack.append(DecisionRequesterLine(card: card).makeView(in: context)) }
    return stack
  }
}
