public import Foundation
public import SwiftUI

/// The authorized reader for one user's open pull request.
public struct PullRequestImageReader {
  let scope: [String]
  let readsThroughHost: Bool
  let read: @MainActor (String) async throws -> Data

  /// Creates a reader scoped to the account, session and currently displayed PR.
  public init(
    server: String, user: String, session: String, pullRequest: String,
    readsThroughHost: Bool = true, read: @escaping @MainActor (String) async throws -> Data
  ) {
    scope = [server, user, session, pullRequest, readsThroughHost ? "host" : "public"]
    self.readsThroughHost = readsThroughHost
    self.read = read
  }
}

extension EnvironmentValues {
  @Entry var pullRequestImageReader: PullRequestImageReader?
}

/// Only the provider's attachment route can request bytes from a private PR.
nonisolated public struct PullRequestMarkdownAttachment {
  let url: URL
  /// The validated asset the public provider can serve.
  public let id: UUID

  /// Accepts only the provider's canonical UUID asset route.
  public init?(_ source: String) {
    let prefix = "https://github.com/user-attachments/assets/"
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

struct PullRequestMarkdownImage: View {
  let attachment: PullRequestMarkdownAttachment
  let alt: String
  @Environment(\.pullRequestImageReader) private var reader

  @State private var attempt = 0

  var body: some View {
    if let reader {
      let address = attachment.url.absoluteString
      LoadedImageView(
        id: address, alt: alt, load: { try await reader.read(address) },
        unavailable: { reason in
          HStack {
            link.help(reason)
            if reader.readsThroughHost {
              Button("Try Again") { attempt += 1 }.buttonStyle(.borderless)
            }
          }
        }
      )
      .id(reader.scope + [address, String(attempt)])
    } else {
      link
    }
  }

  private var link: some View {
    Link(alt.isEmpty ? "View attachment" : alt, destination: attachment.url)
  }
}
