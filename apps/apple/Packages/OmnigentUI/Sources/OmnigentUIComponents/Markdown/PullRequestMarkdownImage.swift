public import Foundation
import Markdown
public import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

final class PullRequestImagePage {
  private var reader: PullRequestImageReader?
  private let cache: ScopedImageCache
  private var page: ScopedImageCache.Page?
  init(reader: PullRequestImageReader?, cache: ScopedImageCache = .shared) {
    self.cache = cache
    update(reader: reader)
  }
  isolated deinit { if let page { cache.release(page) } }
  func update(reader: PullRequestImageReader?) {
    self.reader = reader
    guard page?.scope != reader?.scope else { return }
    if let page { cache.release(page) }
    page = reader.map { cache.retain($0.scope) }
  }
  func context(_ parent: NativeViewContext) -> NativeViewContext {
    parent.setting(\.pullRequestImageReader, scopedReader)
  }
  private var scopedReader: PullRequestImageReader? {
    guard var result = reader else { return nil }
    guard let page, page.scope == result.scope else {
      result.read = { _ in throw CancellationError() }
      return result
    }
    let (original, cache) = (result, self.cache)
    result.generation = page.generation
    result.forget = { cache.forget($0, on: page) }
    result.read = { address in
      guard original.isCurrent() else { throw CancellationError() }
      let data = try await cache.image(address, on: page) {
        guard original.isCurrent() else { throw CancellationError() }
        let data = try await original.read(address)
        guard original.isCurrent() else { throw CancellationError() }
        return data
      }
      guard original.isCurrent() else { throw CancellationError() }
      return data
    }
    return result
  }
}

/// Authorized reader for images in one open pull request.
public struct PullRequestImageReader {
  let scope: [String]
  let readsThroughHost: Bool
  let isCurrent: @MainActor () -> Bool
  var generation: UUID?
  var forget: (@MainActor (String) -> Void)?
  var read: @MainActor (String) async throws -> Data
  /// Creates a reader scoped to the account, session, and displayed pull request.
  public init(
    server: String, user: String, session: String, pullRequest: String,
    readsThroughHost: Bool = true, isCurrent: @escaping @MainActor () -> Bool = { true },
    read: @escaping @MainActor (String) async throws -> Data
  ) {
    scope = [
      server, user, session, Self.pageURL(pullRequest), readsThroughHost ? "host" : "public",
    ]
    (self.readsThroughHost, self.isCurrent, self.read) = (readsThroughHost, isCurrent, read)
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

/// Validated provider attachment URL for a pull request image.
nonisolated public struct PullRequestMarkdownAttachment {
  let url: URL
  /// Canonical UUID identifying the attachment asset.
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
    (self.url, self.id) = (url, uuid)
  }
}
nonisolated private final class PullRequestAttachmentAttributes: NSObject, XMLParserDelegate {
  var source: String?
  var alt = ""
  func parser(
    _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
    qualifiedName: String?, attributes: [String: String]
  ) {
    for (name, value) in attributes {
      if name.lowercased() == "src" {
        source = value
      } else if name.lowercased() == "alt" {
        alt = value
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
    let parser = XMLParser(
      data: Data((tag.hasSuffix("/>") ? tag : String(tag.dropLast()) + "/>").utf8))
    let attributes = PullRequestAttachmentAttributes()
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
    let slot = NativeSlot(frame: .zero)
    func render() -> NativeView {
      func link() -> NativeView {
        ContentAction(alt.isEmpty ? "View attachment" : alt, in: context) {
          context.openURL(attachment.url)
        }
      }
      guard let reader, reader.isCurrent() else { return link() }
      let address = attachment.url.absoluteString
      let id =
        "\(address)|\(reader.scope.joined(separator: "\0"))|\(reader.generation?.uuidString ?? "")"
      return LoadedImageView(
        id: id, alt: alt, isCurrent: reader.isCurrent,
        load: { try await reader.read(address) },
        unavailable: { [weak slot] reason in
          let button = link()
          button.configureAccessibility(help: reason)
          button.setToolTip(reason)
          guard reader.readsThroughHost, reader.isCurrent() else { return button }
          let row = NativeStack(.horizontal, spacing: 8)
          row.append(button, share: 1)
          row.append(
            ContentAction("Try Again", in: context) { [weak slot] in
              reader.forget?(address)
              slot?.content = render()
            })
          return row
        }
      ).makeView(in: context)
    }
    slot.content = render()
    return slot
  }
}
#if os(macOS)
  struct MacPullRequestImage {
    let attachment: PullRequestMarkdownAttachment
    let alt: String
    var title: String { alt.isEmpty ? String(localized: "View attachment") : alt }
    static func unscoped(_ block: MarkdownBlock, style: TranscriptTableTextStyle) -> Self? {
      guard case .image(let source, let alt) = block,
        style.environment.values?.pullRequestImageReader == nil,
        let attachment = PullRequestMarkdownAttachment(source)
      else { return nil }
      return Self(attachment: attachment, alt: alt)
    }
    func linkSize(width: CGFloat, ramp: TypeRamp) -> CGSize {
      Self.textSize(title, width: width, ramp: ramp)
    }
    static func linkHeight(_ block: MarkdownBlock, width: CGFloat, style: TranscriptTableTextStyle)
      -> CGFloat?
    { unscoped(block, style: style)?.linkSize(width: width, ramp: style.ramp).height }
    static func textSize(_ text: String, width: CGFloat, ramp: TypeRamp) -> CGSize {
      let (font, lineHeight, room) = (
        NSFont.systemFont(ofSize: ramp.body), ceil(ramp.bodyLineHeight), max(0, width)
      )
      let natural = ceil(text.size(withAttributes: [.font: font]).width)
      if natural <= room || room == 0 {
        return CGSize(width: min(natural, room), height: lineHeight)
      }
      let rect = text.boundingRect(
        with: CGSize(width: room, height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
      return CGSize(
        width: room,
        height: max(1, (rect.height / NSLayoutManager().defaultLineHeight(for: font)).rounded())
          * lineHeight)
    }
    final class Card: NSView, TranscriptTableBlockSurface {
      var offeredWidth: CGFloat = 0
      var piece = -1
      var markdownTable: MarkdownTable? { nil }
      var sizeChanged: (() -> Void)?
      var idealHeight: CGFloat { size(width: offeredWidth).height }
      override var isFlipped: Bool { true }
      private let link = MacPressButton()
      private var content: MacPullRequestImage?
      private var openURL: ((URL) -> Void)?
      private var ramp = TypeRamp(body: TypeRamp.defaultBody)
      private var rightToLeft = false
      override init(frame: CGRect) {
        super.init(frame: frame)
        (link.cell, link.isBordered, link.target, link.action) = (
          MacPressButton.AccessibleCell(), false, self, #selector(openLink)
        )
        link.cell?.wraps = true
        link.cell?.lineBreakMode = .byWordWrapping
        link.setAccessibilityRole(.link)
        addSubview(link)
      }
      @available(*, unavailable) required init?(coder: NSCoder) { nil }
      func show(_ content: MacPullRequestImage, in values: NativeViewContext, ramp: TypeRamp) {
        let (rtl, tint) = (values.layoutDirection == .rightToLeft, Theme.link.resolve(in: values))
        (self.content, self.ramp, rightToLeft, link.isEnabled, link.alignment) = (
          content, ramp, rtl, values.isEnabled, rtl ? .right : .left
        )
        openURL = TranscriptTableTextCell.openURL(in: values)
        if link.title != content.title || link.font?.pointSize != ramp.body
          || link.contentTintColor != tint
        {
          (link.title, link.font, link.contentTintColor) = (
            content.title, .systemFont(ofSize: ramp.body), tint
          )
          link.setAccessibilityLabel(content.title)
        }
        needsLayout = true
      }
      private func size(width: CGFloat) -> CGSize {
        content?.linkSize(width: width, ramp: ramp) ?? .zero
      }
      override var intrinsicContentSize: CGSize {
        size(width: bounds.width > 0 ? bounds.width : .greatestFiniteMagnitude)
      }
      override func layout() {
        super.layout()
        let size = size(width: bounds.width)
        link.frame = CGRect(
          x: rightToLeft ? bounds.width - size.width : 0, y: 0, width: size.width,
          height: size.height)
      }
      @objc private func openLink() {
        if link.isEnabled, let address = content?.attachment.url { openURL?(address) }
      }
    }
  }
#endif

/// Pull-request link resolution scope for a chat session.
nonisolated public struct ChatPullRequestReferences: Hashable, Sendable {
  private var urls: [UInt64: URL] = [:]
  private var githubWorkspace: Bool
  /// Builds the scope from the workspace host and hash-numbered PR links.
  public init(workspaceHost: String? = nil, links: [(UInt64, String)] = []) {
    githubWorkspace = workspaceHost == "github.com"
    var identities: [UInt64: String] = [:]
    var ambiguous: Set<UInt64> = []
    for (number, raw) in links {
      guard var parts = URLComponents(string: raw), let url = parts.url,
        ["http", "https"].contains(parts.scheme?.lowercased() ?? ""), parts.host != nil,
        parts.user == nil, parts.password == nil
      else { continue }
      (parts.query, parts.fragment) = (nil, nil)
      let identity = (parts.string ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        .lowercased()
      if let known = identities[number] {
        if known != identity { ambiguous.insert(number) }
      } else {
        identities[number] = identity
        urls[number] = url
      }
    }
    for number in ambiguous { urls.removeValue(forKey: number) }
  }
  @MainActor func resolve(_ source: String) -> LinkedChatText? {
    guard githubWorkspace || !urls.isEmpty, source.contains("#") else { return nil }
    var markdown = ""
    var previous = source.startIndex
    var spans: [SourceTinting.Span] = []
    for candidate in ChatPullRequestScanner.references(in: source) {
      let url: URL? =
        if let repo = candidate.repository {
          githubWorkspace ? URL(string: "https://github.com/\(repo)/pull/\(candidate.number)") : nil
        } else { urls[candidate.number] }
      guard let url else { continue }
      let utf8 = source.utf8
      let start = utf8.index(utf8.startIndex, offsetBy: candidate.range.lowerBound)
      let end = utf8.index(start, offsetBy: candidate.range.count)
      markdown +=
        source[previous..<start] + "[" + source[start..<end] + "](<" + url.absoluteString + ">)"
      spans.append(.init(range: candidate.range, tint: .link, link: url))
      previous = end
    }
    guard !spans.isEmpty else { return nil }
    markdown += source[previous...]
    return LinkedChatText(markdown: markdown, spans: spans)
  }
}
nonisolated struct LinkedChatText: Hashable, Sendable {
  let markdown: String
  let spans: [SourceTinting.Span]
}
@MainActor
private enum ChatPullRequestScanner {
  struct Reference {
    let range: Range<Int>
    let number: UInt64
    let repository: String?
  }
  private static var cache = BoundedCache<String, [Reference]>(limit: 512)
  private static let nonOwners: Set<String> = [
    "origin", "upstream", "and", "or", "src", "lib", "doc", "docs", "test", "tests", "feature",
    "fix", "bugfix", "hotfix", "release", "chore",
  ]
  private static let unspaced =
    #"\p{script=Han}\p{script=Hiragana}\p{script=Katakana}\p{script=Hangul}"#
  private static let token = try? NSRegularExpression(
    pattern:
      "(^|[^\\p{L}\\p{N}\\p{M}_&/#.\\\\-]|[\(unspaced)])"
      + "((?:([A-Za-z0-9][A-Za-z0-9-]{0,38})/([A-Za-z0-9._-]{1,100}))?#([0-9]+))"
      + "(?!(?![\(unspaced)])[\\p{L}\\p{N}\\p{M}_]|\\.[\\p{L}\\p{N}])")
  private static let opaqueTag = #/<(/?)(a|code|pre|kbd|samp)(?=[\s/>])/#.ignoresCase()
  static func references(in source: String) -> [Reference] {
    cache.value(for: source) { scan(source) }
  }
  private static func scan(_ source: String) -> [Reference] {
    let lines = SourceTinting.lineStartOffsets(source[...])
    var references: [Reference] = []
    func visit(_ node: any Markup) {
      if node is Markdown.Link || node is Markdown.Image || node is InlineCode || node is CodeBlock
      {
        return
      }
      if node is Markdown.Text, let range = node.range,
        lines.indices.contains(range.lowerBound.line - 1),
        lines.indices.contains(range.upperBound.line - 1)
      {
        let start = lines[range.lowerBound.line - 1] + range.lowerBound.column - 1
        let end = lines[range.upperBound.line - 1] + range.upperBound.column - 1
        let bytes = source.utf8
        guard start >= 0, end > start, end <= bytes.count else { return }
        let lower = bytes.index(bytes.startIndex, offsetBy: start)
        let upper = bytes.index(lower, offsetBy: end - start)
        references += matches(String(source[lower..<upper]), base: start)
        return
      }
      var opaque: [String: Int] = [:]
      for child in node.children {
        if let html = child as? InlineHTML {
          for match in html.rawHTML.matches(of: opaqueTag) {
            let name = match.output.2.lowercased()
            opaque[name] = max(0, (opaque[name] ?? 0) + (match.output.1.isEmpty ? 1 : -1))
          }
        } else if !opaque.values.contains(where: { $0 > 0 }) {
          visit(child)
        }
      }
    }
    visit(Document(parsing: source, options: [.disableSmartOpts]))
    return references
  }
  private static func matches(_ text: String, base: Int) -> [Reference] {
    guard text.contains("#"), let token else { return [] }
    let addresses = MarkdownAutolink.addresses(in: text)
    return token.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
      match in
      guard let range = Range(match.range(at: 2), in: text),
        let digits = Range(match.range(at: 5), in: text),
        text[digits].first != "0", text[digits].count <= 10, let number = UInt64(text[digits]),
        !addresses.contains(where: { $0.range.overlaps(range) })
      else { return nil }
      if let prefix = Range(match.range(at: 1), in: text), let character = text[prefix].first,
        character.isLetter, followsPath(text[..<prefix.upperBound])
      {
        return nil
      }
      var repository: String?
      if let ownerRange = Range(match.range(at: 3), in: text),
        let repoRange = Range(match.range(at: 4), in: text)
      {
        let owner = text[ownerRange]
        let repo = text[repoRange]
        guard owner.last != "-", !owner.allSatisfy(\.isNumber),
          !nonOwners.contains(owner.lowercased()),
          repo != ".", repo != "..", repo.firstMatch(of: /[^.]\.[A-Za-z0-9]+$/) == nil
        else { return nil }
        repository = "\(owner)/\(repo)"
      }
      let start = base + text.utf8.distance(from: text.utf8.startIndex, to: range.lowerBound)
      return Reference(
        range: start..<start + text[range].utf8.count, number: number, repository: repository)
    }
  }
  private static func followsPath(_ prefix: Substring) -> Bool {
    prefix.firstMatch(of: #/[/\\][\p{Han}\p{Hiragana}\p{Katakana}\p{Hangul}]+$/#) != nil
  }
}
extension NativeViewContext {
  /// Session pull-request reference scope for side-question answers.
  public var chatPullRequestScope: ChatPullRequestReferences {
    get { self[ChatPullRequestScopeOption.self] }
    set { self[ChatPullRequestScopeOption.self] = newValue }
  }
  private enum ChatPullRequestScopeOption: NativeContextKey {
    static let defaultValue = ChatPullRequestReferences()
  }
}
struct SideAnswerMarkdown {
  let answer: String
  func makeView(in context: NativeViewContext) -> NativeView {
    MarkdownView(
      answer, isStreaming: false, linkedText: context.chatPullRequestScope.resolve(answer)
    ).makeView(in: context)
  }
}
