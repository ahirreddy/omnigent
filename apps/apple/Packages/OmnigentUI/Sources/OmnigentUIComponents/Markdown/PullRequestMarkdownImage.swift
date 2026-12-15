public import Foundation
public import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The authorized reader for one user's open pull request.
public struct PullRequestImageReader {
  let scope: [String]
  let readsThroughHost: Bool
  let isCurrent: @MainActor () -> Bool
  var generation: UUID?
  var forget: (@MainActor (String) -> Void)?
  var read: @MainActor (String) async throws -> Data

  /// Creates a reader scoped to the account, session and currently displayed PR.
  public init(
    server: String, user: String, session: String, pullRequest: String,
    readsThroughHost: Bool = true, isCurrent: @escaping @MainActor () -> Bool = { true },
    read: @escaping @MainActor (String) async throws -> Data
  ) {
    scope = [
      server, user, session, Self.pageURL(pullRequest), readsThroughHost ? "host" : "public",
    ]
    self.readsThroughHost = readsThroughHost
    self.isCurrent = isCurrent
    self.read = read
  }
  private static func pageURL(_ address: String) -> String {
    guard let page = URLComponents(string: address), page.scheme?.lowercased() == "https",
      let host = page.host?.lowercased(), page.user == nil, page.password == nil,
      page.port == nil || page.port == 443
    else { return address }
    let path = page.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false)
    guard path.count >= 5, path[0].isEmpty, !path[1].isEmpty, !path[2].isEmpty, path[3] == "pull",
      !path[4].isEmpty, path[4].utf8.allSatisfy({ (48...57).contains($0) })
    else { return address }
    return "https://\(host)/\(path[1])/\(path[2])/pull/\(path[4])"
  }

}

extension NativeViewContext {
  var pullRequestImageReader: PullRequestImageReader? {
    get { self[PullRequestImageReaderOption.self] }
    set { self[PullRequestImageReaderOption.self] = newValue }
  }

  private enum PullRequestImageReaderOption: NativeContextKey {
    static let defaultValue: PullRequestImageReader? = nil
  }
}

/// Only the provider's attachment route can request bytes from a private PR.
nonisolated public struct PullRequestMarkdownAttachment {
  let url: URL
  /// The validated asset the public provider can serve.
  public let id: UUID

  /// Accepts only the provider's canonical UUID asset route.
  public init?(_ source: String) {
    let prefix = "https://github.com/user-attachments/assets/"
    guard source.utf8.count == prefix.utf8.count + 36 else { return nil }
    let address = source.lowercased()
    guard address.hasPrefix(prefix) else { return nil }
    let id = String(address.dropFirst(prefix.count))
    guard let uuid = UUID(uuidString: id), uuid.uuidString.lowercased() == id,
      let url = URL(string: address)
    else { return nil }
    self.url = url
    self.id = uuid
  }
}

/// Extracts a single quoted HTML image tag, as inserted by the provider's attachment editor.
nonisolated private final class PullRequestAttachmentAttributes: NSObject, XMLParserDelegate {
  var source: String?
  var alt = ""

  func parser(
    _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
    qualifiedName: String?, attributes: [String: String]
  ) {
    for (name, value) in attributes {
      switch name.lowercased() {
      case "src": source = value
      case "alt": alt = value
      default: break
      }
    }
  }
}

nonisolated enum PullRequestAttachmentTag {
  static func block(_ html: String) -> MarkdownBlock? {
    let tag = html.trimmingCharacters(in: .whitespacesAndNewlines)
    guard tag.prefix(4).lowercased() == "<img", tag.dropFirst(4).first?.isWhitespace == true,
      tag.last == ">", !tag.dropFirst().contains("<")
    else { return nil }
    let xml = tag.hasSuffix("/>") ? tag : String(tag.dropLast()) + "/>"
    let parser = XMLParser(data: Data(xml.utf8))
    let attributes = PullRequestAttachmentAttributes()
    // XMLParser borrows this delegate only during the synchronous parse below.
    unsafe parser.delegate = attributes
    guard parser.parse(), let source = attributes.source,
      let attachment = PullRequestMarkdownAttachment(source)
    else { return nil }
    return .image(source: attachment.url.absoluteString, alt: attributes.alt)
  }
}

struct PullRequestMarkdownImage {
  let attachment: PullRequestMarkdownAttachment
  let alt: String

  func makeView(in context: NativeViewContext) -> NativeView {
    let reader = context.pullRequestImageReader
    #if os(macOS)
      return MacPullRequestImage(attachment: attachment, alt: alt, reader: reader).makeView(
        in: context)
    #else
      let slot = NativeSlot(frame: .zero)
      slot.content = image(in: slot, context: context, reader: reader)
      return slot
    #endif
  }

  #if os(iOS)
    private func image(
      in slot: NativeSlot, context: NativeViewContext, reader: PullRequestImageReader?
    )
      -> NativeView
    {
      func link() -> NativeView {
        ContentAction(alt.isEmpty ? "View attachment" : alt, in: context) {
          context.openURL(attachment.url)
        }
      }
      guard let reader else { return link() }
      let address = attachment.url.absoluteString
      return LoadedImageView(
        id: address, alt: alt, load: { try await reader.read(address) },
        unavailable: { [weak slot] reason in
          let row = NativeStack(.horizontal, spacing: 8)
          let button = link()
          button.accessibilityHint = reason
          row.append(button, share: 1)
          if reader.readsThroughHost {
            row.append(
              ContentAction("Try Again", in: context) { [weak slot] in
                guard let slot else { return }
                reader.forget?(address)
                slot.content = image(in: slot, context: context, reader: reader)
              })
          }
          return row
        }
      ).makeView(in: context)
    }
  #endif
}
