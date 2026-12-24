public import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A design-tool message read back from the `[Design Mode — …]` block the web's Browser tools
/// (design mode, Annotate, Draw) append, so the transcript shows it as a compact card instead
/// of raw Markdown. What the agent received is unchanged.
nonisolated struct DesignRequest: Hashable, Sendable {
  enum Kind: Hashable, Sendable {
    /// A picked element and what should change about it.
    case element
    /// A marked-up screenshot of the page and a note.
    case drawing
  }

  var kind: Kind
  /// What the user typed.
  var request: String
  /// The picked element, as `p#blurb`; element requests only.
  var element: String?
  /// The component the picker named, as `CheckoutButton`; element requests only.
  var component: String?
  /// The element's text; element requests only.
  var elementText: String?
  /// The element's accessible label and role; element requests only.
  var ariaLabel: String?
  var role: String?
  /// The page's host, as `localhost:5173`.
  var page: String?
  /// The block says no screenshot was attached; element requests only.
  var noScreenshot = false

  /// A card's note when the agent got the request without its screenshot.
  static let noScreenshotNote = "Sent without a screenshot (it couldn't be taken)."

  private static let opening = "\n\n---\n[Design Mode \u{2014} "
  private static let closing = "\n---"
  private static let elementHeader = "modify this element in the browser preview"
  private static let drawingHeader = "marked-up screenshot of the browser preview"

  /// The request `text` carries, or `nil` for an ordinary message. Only the block a tool
  /// appends at the very end counts, so one the user quoted above stays words.
  static func parse(_ text: String) -> Self? {
    let message = text.trimmingSuffix(while: \.isWhitespace)
    guard message.hasSuffix(closing),
      let start = message.range(of: opening, options: .backwards)
    else { return nil }
    let blockEnd = message.index(message.endIndex, offsetBy: -closing.count)
    guard start.upperBound <= blockEnd else { return nil }
    let block = message[start.upperBound..<blockEnd]
    guard let headerEnd = block.range(of: "]\n") else { return nil }
    let header = block[..<headerEnd.lowerBound]
    let lines = block[headerEnd.upperBound...].split(
      separator: "\n", omittingEmptySubsequences: false)
    let request = message[..<start.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
    switch header {
    case elementHeader: return elementRequest(request, Fields(lines: lines))
    case drawingHeader: return drawingRequest(request, Fields(lines: lines))
    default: return nil
    }
  }

  /// What the request was about, as one line: the element and its text, or the page.
  var subject: String {
    guard kind == .element else { return page.map { "Drawing on \($0)" } ?? "Drawing" }
    var parts = [component.map { "<\($0)>" }, element ?? "element"].compactMap(\.self)
    if let elementText { parts.append("\"\(elementText)\"") }
    // An icon-only control is told apart by its accessible name.
    if let ariaLabel, ariaLabel != elementText { parts.append("aria-label \"\(ariaLabel)\"") }
    if let role { parts.append("role \(role)") }
    if let page { parts.append("on \(page)") }
    return parts.joined(separator: " ")
  }

  /// The request as a collapsed prompt shows it: at most `limit` characters of its words and
  /// element text in all, so the card's size is bounded however much the message carries.
  func clipped(to limit: Int) -> Self {
    var clipped = self
    clipped.request = String(request.prefix(limit))
    let left = max(limit - clipped.request.count, 0)
    guard let elementText, elementText.count > left else { return clipped }
    // A cut text ends in "…"; a label matching the whole text stays hidden, as unclipped.
    clipped.elementText = String(elementText.prefix(max(left - 1, 0))) + "\u{2026}"
    if ariaLabel == elementText { clipped.ariaLabel = nil }
    return clipped
  }

  /// A block's `Name: value` lines.
  private struct Fields {
    let lines: [Substring]

    subscript(_ name: String) -> String? {
      let prefix = "\(name): "
      return lines.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
    }
  }

  private static func elementRequest(_ request: String, _ fields: Fields) -> Self? {
    guard let selector = fields["CSS selector"], let name = fields["Element"] else { return nil }
    // `<element>` is the prompt's stand-in for an element whose tag wasn't known.
    let bare = name == "<element>" ? "" : name.replacing(/^<|>$/, with: "")
    // An HTML tag as the picker reports it (lowercase); anything else is a component's name.
    let tag = bare.wholeMatch(of: /[a-z][a-z0-9-]*/) != nil ? bare : ""
    // `p` and `#blurb` read as `p#blurb`; a component's name stays apart from the selector.
    let element = !selector.isEmpty && !selector.hasPrefix(tag) ? tag + selector : selector
    var parsed = Self(kind: .element, request: request)
    parsed.element = (element.isEmpty ? tag : element).nonEmpty
    parsed.component = tag.isEmpty ? bare.nonEmpty : nil
    parsed.elementText = unquoted(fields["Text"])
    parsed.ariaLabel = unquoted(fields["Aria-label"])
    parsed.role = fields["Role"]?.nonEmpty
    parsed.page = shownPage(fields["Page"])
    parsed.noScreenshot = fields["Screenshot"]?.hasPrefix("none") ?? false
    return parsed
  }

  private static func drawingRequest(_ request: String, _ fields: Fields) -> Self? {
    guard let page = fields["Page"] else { return nil }
    var parsed = Self(kind: .drawing, request: request)
    parsed.page = shownPage(page)
    return parsed
  }

  private static func unquoted(_ value: String?) -> String? {
    guard let value, !value.isEmpty else { return nil }
    guard value.count > 1, value.hasPrefix("\""), value.hasSuffix("\"") else { return value }
    return String(value.dropFirst().dropLast())
  }

  /// A block's `Page` as a card shows it: its host only, whatever an older message saved.
  private static func shownPage(_ page: String?) -> String? {
    guard let page, let url = URL(string: page), let scheme = url.scheme?.lowercased(),
      scheme == "http" || scheme == "https", let host = url.host(), !host.isEmpty
    else { return nil }
    return url.port.map { "\(host):\($0)" } ?? host
  }
}

nonisolated extension String {
  fileprivate var nonEmpty: String? { isEmpty ? nil : self }

  func trimmingSuffix(while drops: (Character) -> Bool) -> String {
    var end = endIndex
    while end > startIndex, drops(self[index(before: end)]) { end = index(before: end) }
    return String(self[..<end])
  }
}

// MARK: - DesignRequestViews

struct DesignRequestSubject {
  let request: DesignRequest

  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(.vertical, spacing: Theme.Spacing.tiny)
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .start)
    row.append(
      contentIcon(request.kind == .element ? "cursorarrow.click.2" : "pencil.and.scribble"))
    row.append(
      contentLabel(request.subject, font: context.font(.callout), color: .secondaryText), share: 1)
    stack.append(row)
    if request.noScreenshot {
      stack.append(
        contentLabel(
          DesignRequest.noScreenshotNote, font: context.font(.caption1), color: .secondaryText))
    }
    return stack.named("design-request-subject")
  }
}

// MARK: - DesignToolPrompt

/// What a page's element picker reports about one element, for an Annotate message. Every
/// field comes from the page, so ``DesignToolPrompt`` sanitizes each one.
nonisolated public struct DesignPromptElement: Hashable, Sendable {
  /// The tag, lowercase (`p`).
  public var tag: String?
  /// The id with its `#` (`#blurb`).
  public var id: String?
  /// Up to four classes, each with its `.` (`.card.large`).
  public var classes: String?
  /// The element's text.
  public var text: String?
  /// Its `data-testid`.
  public var testID: String?
  /// Its `aria-label`.
  public var ariaLabel: String?
  /// Its `role`.
  public var role: String?
  /// A component name the picker found (`CheckoutButton`).
  public var component: String?

  /// Creates an element.
  /// - Parameters:
  ///   - tag: Tag.
  ///   - id: Id with `#`.
  ///   - classes: Classes with `.`.
  ///   - text: Text.
  ///   - testID: `data-testid`.
  ///   - ariaLabel: `aria-label`.
  ///   - role: `role`.
  ///   - component: Component name.
  public init(
    tag: String? = nil, id: String? = nil, classes: String? = nil, text: String? = nil,
    testID: String? = nil, ariaLabel: String? = nil, role: String? = nil,
    component: String? = nil
  ) {
    self.tag = tag
    self.id = id
    self.classes = classes
    self.text = text
    self.testID = testID
    self.ariaLabel = ariaLabel
    self.role = role
    self.component = component
  }
}

/// The Browser design tools' chat messages, worded as the web's (`buildDesignModePrompt` and
/// `buildDrawPrompt`), so the web and ``DesignRequest`` both read them back.
nonisolated public enum DesignToolPrompt {
  /// The longest an element field may be, in UTF-16 units as the web counts.
  static let fieldLimit = 200
  /// Annotate's line when its request goes without the element's screenshot.
  public static let noScreenshotLine = "Screenshot: none attached (it couldn't be taken)"
  /// Draw's words when the note is empty.
  public static let defaultDrawRequest = "Make the changes I marked on the attached screenshot."

  /// Annotate's message: what the user asked, then the element's `[Design Mode — …]` block.
  /// - Parameters:
  ///   - element: The picked element (untrusted page data).
  ///   - request: What the user typed, sent as typed.
  ///   - screenshotAttached: `false` adds the line saying it goes without a screenshot.
  /// - Returns: The message.
  public static func annotate(
    element: DesignPromptElement, request: String, screenshotAttached: Bool = true
  ) -> String {
    let text = sanitized(element.text)
    let ariaLabel = sanitized(element.ariaLabel)
    let role = sanitized(element.role)
    let lines = [
      "[Design Mode \u{2014} modify this element in the browser preview]",
      "Element: \(displayName(element))",
      "CSS selector: \(selector(element))",
      text.isEmpty ? "" : "Text: \"\(text)\"",
      ariaLabel.isEmpty ? "" : "Aria-label: \"\(ariaLabel)\"",
      role.isEmpty ? "" : "Role: \(role)",
      screenshotAttached ? "" : noScreenshotLine,
    ].filter { !$0.isEmpty }
    return "\(request)\n\n---\n\(lines.joined(separator: "\n"))\n---"
  }

  /// Draw's message: the note (or ``defaultDrawRequest``) and what the screenshot shows.
  /// - Parameters:
  ///   - note: The user's note.
  ///   - url: The page drawn on.
  /// - Returns: The message.
  public static func draw(note: String, url: URL?) -> String {
    let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
    let request = trimmed.isEmpty ? defaultDrawRequest : trimmed
    return "\(request)\n\n---\n[Design Mode \u{2014} marked-up screenshot of the browser preview]\n"
      + "Page: \(pageAddress(url))\n"
      + "The attached screenshot shows the page with my marks drawn on it.\n---"
  }

  /// The page as the agent is told it: its origin only, since a path or query can carry a
  /// credential and the screenshot shows the page.
  /// - Parameter url: The page.
  /// - Returns: `https://example.test`, `file: page`, or `(unknown page)`.
  public static func pageAddress(_ url: URL?) -> String {
    guard let url, let scheme = url.scheme?.lowercased() else { return "(unknown page)" }
    guard scheme == "http" || scheme == "https" else { return "\(scheme): page" }
    guard let host = url.host(percentEncoded: true)?.lowercased(), !host.isEmpty else {
      return "(unknown page)"
    }
    let shownHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
    let defaultPort = scheme == "http" ? 80 : 443
    guard let port = url.port, port != defaultPort else { return "\(scheme)://\(shownHost)" }
    return "\(scheme)://\(shownHost):\(port)"
  }

  /// A page field made safe for the block: control characters and line separators become
  /// spaces, runs of space collapse, and it is trimmed, then clamped to ``fieldLimit``.
  static func sanitized(_ value: String?) -> String {
    guard let value else { return "" }
    var scalars = String.UnicodeScalarView()
    var pendingSpace = false
    for scalar in value.unicodeScalars {
      if isSpace(scalar) {
        pendingSpace = !scalars.isEmpty
        continue
      }
      if pendingSpace { scalars.append(" ") }
      pendingSpace = false
      scalars.append(scalar)
    }
    var clamped = String.UnicodeScalarView()
    var units = 0
    for scalar in scalars {
      units += scalar.utf16.count
      guard units <= fieldLimit else { break }
      clamped.append(scalar)
    }
    return String(clamped)
  }

  /// Whitespace as JavaScript's `\s` reads it, plus the control characters the web strips.
  private static func isSpace(_ scalar: Unicode.Scalar) -> Bool {
    let value = scalar.value
    if value <= 0x1F || (0x7F...0x9F).contains(value) || value == 0x2028 || value == 0x2029 {
      return true
    }
    return scalar.properties.isWhitespace || value == 0xFEFF
  }

  /// The element's name: the component the picker found, else its tag.
  private static func displayName(_ element: DesignPromptElement) -> String {
    let component = sanitized(element.component)
    if !component.isEmpty { return "<\(component)>" }
    let tag = sanitized(element.tag)
    return "<\(tag.isEmpty ? "element" : tag)>"
  }

  /// A selector for the element: its test id, else its id, else its tag and classes.
  private static func selector(_ element: DesignPromptElement) -> String {
    let testID = sanitized(element.testID)
    if !testID.isEmpty { return "[data-testid=\"\(testID)\"]" }
    let id = sanitized(element.id)
    if !id.isEmpty { return id }
    return sanitized(element.tag) + sanitized(element.classes)
  }
}
