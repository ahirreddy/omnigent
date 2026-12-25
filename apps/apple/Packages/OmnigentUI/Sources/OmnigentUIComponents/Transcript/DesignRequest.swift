public import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

nonisolated struct DesignRequest: Hashable, Sendable {
  enum Kind: Hashable, Sendable {
    case element
    case drawing
  }
  var kind: Kind
  var request: String
  var element: String?
  var component: String?
  var elementText: String?
  var ariaLabel: String?
  var role: String?
  var page: String?
  var noScreenshot = false
  static let noScreenshotNote = "Sent without a screenshot (it couldn't be taken)."
  private static let opening = "\n\n---\n[Design Mode \u{2014} "
  private static let closing = "\n---"
  private static let elementHeader = "modify this element in the browser preview"
  private static let drawingHeader = "marked-up screenshot of the browser preview"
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
  var subject: String {
    guard kind == .element else { return page.map { "Drawing on \($0)" } ?? "Drawing" }
    var parts = [component.map { "<\($0)>" }, element ?? "element"].compactMap(\.self)
    if let elementText { parts.append("\"\(elementText)\"") }
    if let ariaLabel, ariaLabel != elementText { parts.append("aria-label \"\(ariaLabel)\"") }
    if let role { parts.append("role \(role)") }
    if let page { parts.append("on \(page)") }
    return parts.joined(separator: " ")
  }
  func clipped(to limit: Int) -> Self {
    var clipped = self
    clipped.request = String(request.prefix(limit))
    let left = max(limit - clipped.request.count, 0)
    guard let elementText, elementText.count > left else { return clipped }
    clipped.elementText = String(elementText.prefix(max(left - 1, 0))) + "\u{2026}"
    if ariaLabel == elementText { clipped.ariaLabel = nil }
    return clipped
  }

  private struct Fields {
    let lines: [Substring]
    subscript(_ name: String) -> String? {
      let prefix = "\(name): "
      return lines.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
    }
  }
  private static func elementRequest(_ request: String, _ fields: Fields) -> Self? {
    guard let selector = fields["CSS selector"], let name = fields["Element"] else { return nil }
    let bare = name == "<element>" ? "" : name.replacing(/^<|>$/, with: "")
    let tag = bare.wholeMatch(of: /[a-z][a-z0-9-]*/) != nil ? bare : ""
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

/// DOM element metadata captured for a design annotation prompt.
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

  /// Creates a sanitized design prompt element description.
  public init(
    tag: String? = nil, id: String? = nil, classes: String? = nil, text: String? = nil,
    testID: String? = nil, ariaLabel: String? = nil, role: String? = nil,
    component: String? = nil
  ) {
    (self.tag, self.id, self.classes) = (tag, id, classes)
    self.text = text
    (self.testID, self.ariaLabel, self.role) = (testID, ariaLabel, role)
    self.component = component
  }
}

/// Formatting helpers for structured design-tool prompts.
nonisolated public enum DesignToolPrompt {
  static let fieldLimit = 200
  /// Annotate's line when its request goes without the element's screenshot.
  public static let noScreenshotLine = "Screenshot: none attached (it couldn't be taken)"
  /// Draw's words when the note is empty.
  public static let defaultDrawRequest = "Make the changes I marked on the attached screenshot."

  /// Builds an Annotate message containing the user's request and the picked element block.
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

  /// Builds a Draw message containing the note (or default request) and page origin.
  public static func draw(note: String, url: URL?) -> String {
    let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
    let request = trimmed.isEmpty ? defaultDrawRequest : trimmed
    return "\(request)\n\n---\n[Design Mode \u{2014} marked-up screenshot of the browser preview]\n"
      + "Page: \(pageAddress(url))\n"
      + "The attached screenshot shows the page with my marks drawn on it.\n---"
  }

  /// Formats the page's origin only (`https://example.test`, `file: page`, or `(unknown page)`).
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
  private static func isSpace(_ scalar: Unicode.Scalar) -> Bool {
    let value = scalar.value
    if value <= 0x1F || (0x7F...0x9F).contains(value) || value == 0x2028 || value == 0x2029 {
      return true
    }
    return scalar.properties.isWhitespace || value == 0xFEFF
  }
  private static func displayName(_ element: DesignPromptElement) -> String {
    let component = sanitized(element.component)
    if !component.isEmpty { return "<\(component)>" }
    let tag = sanitized(element.tag)
    return "<\(tag.isEmpty ? "element" : tag)>"
  }
  private static func selector(_ element: DesignPromptElement) -> String {
    let testID = sanitized(element.testID)
    if !testID.isEmpty { return "[data-testid=\"\(testID)\"]" }
    let id = sanitized(element.id)
    if !id.isEmpty { return id }
    return sanitized(element.tag) + sanitized(element.classes)
  }
}
