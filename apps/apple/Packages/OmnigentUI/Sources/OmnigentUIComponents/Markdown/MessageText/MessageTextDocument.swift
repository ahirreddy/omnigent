import Foundation
import Synchronization

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

nonisolated extension NSAttributedString.Key {
  static let messageFileCitation = Self("omnigent.message.file-citation")
  /// The block a paragraph belongs to, for the layers and controls drawn with it.
  static let messageBlock = NSAttributedString.Key("omnigent.messageBlock")
  /// The quotes a paragraph sits in, for their bars.
  static let messageQuotes = NSAttributedString.Key("omnigent.messageQuotes")
  /// What a copy gives for this text instead (``MessageCopyText``): nothing for a list marker
  /// or a code header's line, the Unicode form for typeset math.
  static let messageCopy = NSAttributedString.Key("omnigent.messageCopy")
  /// Typeset inline math the layers draw over its clear attachment (``MessageMathMark``).
  static let messageMath = NSAttributedString.Key("omnigent.messageMath")
  /// What accessibility makes of a heading's text or a list marker
  /// (``MessageAccessibilityMark``).
  static let messageAccessibility = NSAttributedString.Key("omnigent.messageAccessibility")
}

/// The heading or list marker that VoiceOver announces.
nonisolated final class MessageAccessibilityMark: NSObject {
  enum Kind: Equatable {
    case heading(level: Int)
    /// An ordered list's number, read as text.
    case number(String)
    /// A task's checkbox, an image read by its label.
    case task(label: String)
    /// A bullet, which reads as nothing.
    case bullet
  }

  let kind: Kind

  init(_ kind: Kind) {
    self.kind = kind
  }
}

/// Typeset inline math: its image in the text's color, its size and its baseline from the top.
nonisolated final class MessageMathMark: NSObject, @unchecked Sendable {
  let image: CGImage
  let size: CGSize
  let baseline: CGFloat

  init(image: CGImage, size: CGSize, baseline: CGFloat) {
    self.image = image
    self.size = size
    self.baseline = baseline
  }
}

/// The text a copy gives for a range of message text. Each is its own object, so two pieces
/// side by side stay apart.
nonisolated final class MessageCopyText: NSObject {
  let text: String

  init(_ text: String) {
    self.text = text
  }

  /// Copies as nothing.
  static var omitted: MessageCopyText { MessageCopyText("") }
}

nonisolated extension NSAttributedString {
  /// Plain text without list markers or placeholder lines, with math converted to Unicode.
  func messageCopyText(in range: NSRange) -> String {
    let range = NSIntersectionRange(range, NSRange(location: 0, length: length))
    var copied = ""
    // The block's third argument is AppKit's stop pointer, unused here.
    unsafe enumerateAttribute(.messageCopy, in: range) { value, run, _ in
      if let replacement = value as? MessageCopyText {
        copied += replacement.text
      } else {
        copied += attributedSubstring(from: run).string.replacing("\u{FFFC}", with: "")
      }
    }
    return copied
  }
}

/// What one paragraph of message text is part of: a code block's header or line, a table row
/// or a rule. ``MessageTextLayersView`` draws them from the laid-out lines.
nonisolated final class MessageBlockMark: NSObject {
  enum Role {
    /// The band a code block's language label and Copy button sit on.
    case codeHeader
    case codeLine(isLast: Bool)
    case tableToolbar(MessageTableColors, rightToLeft: Bool)
    case tableRow(isHeader: Bool, isLast: Bool, width: CGFloat)
    case rule
  }

  let block: Int
  let role: Role
  /// The block's leading edge.
  let indent: CGFloat

  let tableColumns: MessageTableColumns?

  init(block: Int, role: Role, indent: CGFloat, tableColumns: MessageTableColumns? = nil) {
    self.tableColumns = tableColumns
    self.block = block
    self.role = role
    self.indent = indent
  }
}

/// The quotes around a paragraph, outermost first: each one's bar and its leading edge.
nonisolated final class MessageQuoteMarks: NSObject {
  let bars: [MessageQuoteBar]

  init(_ bars: [MessageQuoteBar]) {
    self.bars = bars
  }
}

/// One quote's bar.
nonisolated struct MessageQuoteBar: Hashable, Sendable {
  var id: Int
  var leading: CGFloat
}

/// A control drawn over a block: a code block's header or a table's Copy menu.
nonisolated enum MessageTextChrome: Sendable {
  case code(code: String, language: String?)
  case table(MarkdownTable)
}

/// A run of a message's markdown as one attributed string, built once per text and style and
/// shared by every view that shows it (``MessageTextDocuments``). Built on or off the main
/// actor; nothing in it changes after, except a prepared layout handed over once.
nonisolated final class MessageTextDocument: @unchecked Sendable {
  /// Tells documents apart without hashing their text: views and heights are kept by it.
  let serial: UInt64
  let text: NSAttributedString
  let palette: MessageTextPalette
  /// Each block's control, by block.
  let chrome: [Int: MessageTextChrome]
  /// Each link and where it is.
  let links: [(range: NSRange, url: URL)]
  let fileCitations: [(range: NSRange, path: String)]
  /// Code blocks span the column, so a user's bubble holding one is as wide as it can be.
  let hasWideBlocks: Bool
  /// Space above the first line: TextKit drops a first paragraph's spacing, so the view adds it.
  let topInset: CGFloat
  /// Where the last block starts: a streaming answer's next text changes nothing before it.
  var tailStart: Int { closedPrefix.length }
  let closedPrefix: MessageTextClosedPrefix
  /// Its last block is still streaming, so its code is plain.
  let endsOpen: Bool

  private static let serials = Atomic<UInt64>(0)
  #if os(macOS)
    /// Its text laid out off the main actor, for the first view that shows it.
    private let prepared = Mutex<MessageTextPreparedLayout?>(nil)
  #endif

  init(
    text: NSAttributedString, palette: MessageTextPalette, chrome: [Int: MessageTextChrome],
    hasWideBlocks: Bool, topInset: CGFloat = 0, tailStart: Int = 0,
    endsOpen: Bool = false, prefixOrigin: MessageTextClosedPrefix.Origin? = nil
  ) {
    serial = Self.serials.add(1, ordering: .relaxed).newValue
    self.text = text
    self.palette = palette
    self.chrome = chrome
    self.hasWideBlocks = hasWideBlocks
    self.topInset = topInset
    closedPrefix = MessageTextClosedPrefix(
      length: max(0, min(tailStart, text.length)), origin: prefixOrigin)
    self.endsOpen = endsOpen
    links = Self.links(in: text)
    fileCitations = Self.citations(in: text)
  }

  static func citations(in text: NSAttributedString) -> [(range: NSRange, path: String)] {
    var cited: [(NSRange, String)] = []
    unsafe text.enumerateAttribute(
      .messageFileCitation, in: NSRange(location: 0, length: text.length)
    ) { value, range, _ in
      if let path = value as? String { cited.append((range, path)) }
    }
    return cited
  }

  /// Each link in `text` and where it is.
  static func links(in text: NSAttributedString) -> [(range: NSRange, url: URL)] {
    var links: [(range: NSRange, url: URL)] = []
    // The block's third argument is AppKit's stop pointer, unused here.
    let whole = NSRange(location: 0, length: text.length)
    unsafe text.enumerateAttribute(.link, in: whole) { value, range, _ in
      if let url = (value as? URL) ?? (value as? String).flatMap(URL.init(string:)) {
        links.append((range, url))
      }
    }
    return links
  }

  #if os(macOS)
    /// Keeps `layout` for the next view that shows this document.
    func offer(_ layout: MessageTextPreparedLayout) {
      prepared.withLock { $0 = layout }
    }

    /// The layout prepared off the main actor, once; a text container shows in one view.
    func takePreparedLayout() -> MessageTextPreparedLayout? {
      prepared.withLock { kept in
        defer { kept = nil }
        return kept
      }
    }
  #endif
}

/// What a document is built from: one text piece of a message, its style and which of the
/// workspace paths it cites link.
nonisolated struct MessageTextDocumentKey: Hashable, Sendable {
  var text: String
  var piece: Int
  var style: MessageTextStyle
  var linked: [URL?]
  /// The inline math typeset into it, by TeX; none in a document laid out ahead.
  var math: [String] = []
  /// A standalone text piece can exclude code or a table drawn inline in the transcript.
  var separatesControls = false
  /// A narrow answer can keep code inline and move its table to a scrolling grid.
  var separatesTable = false
}

/// Which piece of which message a text view shows.
nonisolated struct MessageTextSource: Hashable, Sendable {
  var text: String
  var piece: Int
  var separatesControls = false
}

/// Built documents, so a row scrolled back into view finds its text already built.
final class MessageTextDocuments {
  nonisolated static let shared = MessageTextDocuments(limit: 512)

  private nonisolated let entries: Mutex<BoundedCache<MessageTextDocumentKey, MessageTextDocument>>
  /// The look the last document was asked for in.
  private var style: MessageTextStyle?

  nonisolated init(limit: Int) {
    entries = Mutex(BoundedCache(limit: limit))
  }

  func document(
    for key: MessageTextDocumentKey, make: () -> MessageTextDocument
  ) -> MessageTextDocument {
    // A new theme, text size or code font leaves the old one's documents unused.
    if let style, !style.hasSameLook(as: key.style) {
      entries.withLock { $0.removeAll { kept, _ in !kept.style.hasSameLook(as: key.style) } }
    }
    style = key.style
    return prepare(for: key, make: make)
  }

  /// Build outside the lock. If a row and a worker race, both must use the same serial
  /// for their measurements and drawings.
  nonisolated func prepare(
    for key: MessageTextDocumentKey, forDisplay: Bool = false, make: () -> MessageTextDocument
  ) -> MessageTextDocument {
    // A queued drawing depends on this serial while background layout fills the cache.
    let existing = entries.withLock { forDisplay ? $0.renew(key) : $0.cached(key) }
    if let existing { return existing }
    let built = make()
    return entries.withLock { $0.value(for: key) { built } }
  }

  /// The document built for `key`, if one was.
  nonisolated func cached(_ key: MessageTextDocumentKey) -> MessageTextDocument? {
    entries.withLock { $0.cached(key) }
  }

  /// Documents kept, for tests.
  var count: Int { entries.withLock { $0.count } }
}
