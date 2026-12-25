public import Foundation
import Markdown
public import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
private typealias Reader = PullRequestImageReader
private typealias Attachment = PullRequestMarkdownAttachment
private typealias Refs = ChatPullRequestReferences

final class PullRequestImagePage {
  private var (reader, page) = (nil as Reader?, nil as ScopedImageCache.Page?)
  private let cache: ScopedImageCache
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
  func context(_ parent: TabCtx) -> TabCtx {
    parent.setting(\.pullRequestImageReader, scopedReader)
  }
  private var scopedReader: Reader? {
    guard var result = reader else { return nil }
    guard let page, page.scope == result.scope else {
      result.read = { _ in throw CancellationError() }
      return result
    }
    let (orig, cache) = (result, self.cache)
    func check() throws { if !orig.isCurrent() { throw CancellationError() } }
    (result.generation, result.forget) = (page.generation, { cache.forget($0, on: page) })
    result.read = { addr in
      try check()
      let data = try await cache.image(addr, on: page) {
        try check()
        let data = try await orig.read(addr)
        try check()
        return data
      }
      try check()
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
    get { self[TypeKey<Reader>.self] }
    set { self[TypeKey<Reader>.self] = newValue }
  }
  /// Session pull-request reference scope for side-question answers.
  public var chatPullRequestScope: ChatPullRequestReferences {
    get { self[TypeKey<Refs>.self] ?? Refs() }
    set { self[TypeKey<Refs>.self] = newValue }
  }
}
/// Validated provider attachment URL for a pull request image.
nonisolated public struct PullRequestMarkdownAttachment {
  let url: URL
  /// Canonical UUID identifying the attachment asset.
  public let id: UUID
  /// Accepts only the provider's canonical UUID asset route.
  public init?(_ source: String) {
    let (prefix, addr) = ("https://github.com/user-attachments/assets/", source.lowercased())
    guard source.utf8.count == prefix.utf8.count + 36, addr.hasPrefix(prefix) else { return nil }
    let rawID = String(addr.dropFirst(prefix.count))
    guard let uuid = UUID(uuidString: rawID), uuid.uuidString.lowercased() == rawID,
      let url = URL(string: addr)
    else { return nil }
    (self.url, self.id) = (url, uuid)
  }
}
nonisolated private final class PullRequestAttachmentAttributes: NSObject, XMLParserDelegate {
  var (source, alt) = (nil as String?, "")
  func parser(
    _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
    qualifiedName: String?, attributes: [String: String]
  ) {
    for (name, val) in attributes {
      let key = name.lowercased()
      if key == "src" { source = val } else if key == "alt" { alt = val }
    }
  }
}
nonisolated enum PullRequestAttachmentTag {
  static func block(_ html: String) -> MDBlock? {
    let tag = html.trimmed
    guard tag.prefix(4).lowercased() == "<img", tag.dropFirst(4).first?.isWhitespace == true,
      tag.last == ">", !tag.dropFirst().contains("<")
    else { return nil }
    let parser = XMLParser(
      data: Data((tag.hasSuffix("/>") ? tag : String(tag.dropLast()) + "/>").utf8))
    let attrs = PullRequestAttachmentAttributes()
    unsafe parser.delegate = attrs
    guard parser.parse(), let src = attrs.source, let att = Attachment(src) else { return nil }
    return .image(source: att.url.absoluteString, alt: attrs.alt)
  }
}
struct PullRequestMarkdownImage {
  let attachment: PullRequestMarkdownAttachment
  let alt: String
  func makeView(in ctx: TabCtx) -> NativeView {
    let (reader, slot) = (ctx.pullRequestImageReader, NativeSlot(frame: .zero))
    func render() -> NativeView {
      func link() -> NativeView {
        ContentAction(alt.nilIfEmpty ?? "View attachment", in: ctx) { ctx.openURL(attachment.url) }
      }
      guard let reader, reader.isCurrent() else { return link() }
      let addr = attachment.url.absoluteString
      let id =
        "\(addr)|\(reader.scope.joined(separator: "\0"))|\(reader.generation?.uuidString ?? "")"
      return LoadedImageView(
        id: id, alt: alt, isCurrent: reader.isCurrent, load: { try await reader.read(addr) },
        unavailable: { [weak slot] reason in
          let btn = link()
          btn.a11y(help: reason)
          btn.setToolTip(reason)
          guard reader.readsThroughHost, reader.isCurrent() else { return btn }
          return NativeStack.spread(
            btn,
            [
              ContentAction("Try Again", in: ctx) { [weak slot] in
                reader.forget?(addr)
                slot?.content = render()
              }
            ], spacing: 8)
        }
      ).makeView(in: ctx)
    }
    slot.content = render()
    return slot
  }
}
#if os(macOS)
  struct MacPullRequestImage {
    let attachment: PullRequestMarkdownAttachment
    let alt: String
    var title: String { alt.nilIfEmpty ?? String(localized: "View attachment") }
    static func unscoped(_ block: MDBlock, style: TTStyle) -> Self? {
      guard case .image(let src, let alt) = block,
        style.environment.values?.pullRequestImageReader == nil, let att = Attachment(src)
      else { return nil }
      return Self(attachment: att, alt: alt)
    }
    func linkSize(width: CGFloat, ramp: TypeRamp) -> CGSize {
      Self.textSize(title, width: width, ramp: ramp)
    }
    static func linkHeight(_ block: MDBlock, width: CGFloat, style: TTStyle) -> CGFloat? {
      unscoped(block, style: style)?.linkSize(width: width, ramp: style.ramp).height
    }
    static func textSize(_ text: String, width: CGFloat, ramp: TypeRamp) -> CGSize {
      let font = NSFont.systemFont(ofSize: ramp.body)
      let (lineH, room) = (ceil(ramp.bodyLineHeight), max(0, width))
      let nat = ceil(text.size(withAttributes: [.font: font]).width)
      if nat <= room || room == 0 { return cgSize(min(nat, room), lineH) }
      let rect = text.boundingRect(
        with: cgSize(room, .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
      return cgSize(
        room,
        max(1, (rect.height / NSLayoutManager().defaultLineHeight(for: font)).rounded()) * lineH)
    }
    final class Card: NativeLayoutView, TranscriptTableBlockSurface {
      var (offeredWidth, piece) = (CGFloat(0), -1)
      var markdownTable: MDTable? { nil }
      var sizeChanged: (() -> Void)?
      var idealHeight: CGFloat { size(width: offeredWidth).height }
      private let link = MacPressButton()
      private var (content, openURL) = (nil as MacPullRequestImage?, nil as ((URL) -> Void)?)
      private var (ramp, rightToLeft) = (TypeRamp(body: TypeRamp.defaultBody), false)
      override init(frame: CGRect) {
        super.init(frame: frame)
        (link.cell, link.isBordered) = (MacPressButton.AccessibleCell(), false)
        (link.target, link.action) = (self, #selector(openLink))
        link.cell?.wraps = true
        link.cell?.lineBreakMode = .byWordWrapping
        link.setAccessibilityRole(.link)
        addSubview(link)
      }
      func show(_ content: MacPullRequestImage, in values: TabCtx, ramp: TypeRamp) {
        let (rtl, tint) = (values.isRightToLeft, values.tint(.link))
        (self.content, self.ramp, rightToLeft) = (content, ramp, rtl)
        (link.isEnabled, link.alignment) = (values.isEnabled, rtl ? .right : .left)
        openURL = TranscriptTableTextCell.openURL(in: values)
        if link.title != content.title || link.font?.pointSize != ramp.body
          || link.contentTintColor != tint
        {
          (link.title, link.font, link.contentTintColor) = (
            content.title, .systemFont(ofSize: ramp.body), tint
          )
          link.setAccessibilityLabel(content.title)
        }
        requestLayout()
      }
      private func size(width: CGFloat) -> CGSize {
        content?.linkSize(width: width, ramp: ramp) ?? .zero
      }
      override func preferredSize(in limit: CtrlLimit) -> CGSize {
        size(width: limit.width ?? .greatestFiniteMagnitude)
      }
      override func arrange(in rect: CGRect) {
        let fit = size(width: rect.width)
        link.place(
          x: rightToLeft ? rect.width - fit.width : 0, y: 0, width: fit.width, height: fit.height)
      }
      @objc private func openLink() {
        if link.isEnabled, let addr = content?.attachment.url { openURL?(addr) }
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
    var (ids, ambiguous) = ([:] as [UInt64: String], Set<UInt64>())
    for (num, raw) in links {
      guard var parts = URLComponents(string: raw), let url = parts.url,
        ["http", "https"].contains(parts.scheme?.lowercased() ?? ""), parts.host != nil,
        parts.user == nil, parts.password == nil
      else { continue }
      (parts.query, parts.fragment) = (nil, nil)
      let key = (parts.string ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        .lowercased()
      if let known = ids[num] {
        if known != key { ambiguous.insert(num) }
      } else {
        (ids[num], urls[num]) = (key, url)
      }
    }
    for num in ambiguous { urls.removeValue(forKey: num) }
  }
  @MainActor func resolve(_ source: String) -> LinkedChatText? {
    guard githubWorkspace || !urls.isEmpty, source.contains("#") else { return nil }
    var (markdown, prev, spans) = ("", source.startIndex, [] as [SourceTinting.Span])
    for cand in ChatPullRequestScanner.references(in: source) {
      let url =
        cand.repository.flatMap {
          githubWorkspace ? URL(string: "https://github.com/\($0)/pull/\(cand.number)") : nil
        } ?? (cand.repository == nil ? urls[cand.number] : nil)
      guard let url else { continue }
      let utf8 = source.utf8
      let start = utf8.index(utf8.startIndex, offsetBy: cand.range.lowerBound)
      let end = utf8.index(start, offsetBy: cand.range.count)
      markdown +=
        source[prev..<start] + "[" + source[start..<end] + "](<" + url.absoluteString + ">)"
      spans.append(.init(range: cand.range, tint: .link, link: url))
      prev = end
    }
    return spans.isEmpty ? nil : LinkedChatText(markdown: markdown + source[prev...], spans: spans)
  }
}
nonisolated struct LinkedChatText: Hashable, Sendable {
  let markdown: String
  let spans: [SourceTinting.Span]
}
@MainActor private enum ChatPullRequestScanner {
  typealias Reference = (range: Range<Int>, number: UInt64, repository: String?)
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
    cache.value(for: source) {
      let lines = SourceTinting.lineStartOffsets(source[...])
      var refs: [Reference] = []
      @MainActor func visit(_ node: any Markup) {
        if node is Markdown.Link || node is Markdown.Image || node is InlineCode
          || node is CodeBlock
        {
          return
        }
        if node is Markdown.Text, let rng = node.range,
          lines.indices.contains(rng.lowerBound.line - 1),
          lines.indices.contains(rng.upperBound.line - 1)
        {
          let start = lines[rng.lowerBound.line - 1] + rng.lowerBound.column - 1
          let end = lines[rng.upperBound.line - 1] + rng.upperBound.column - 1
          let bytes = source.utf8
          guard start >= 0, end > start, end <= bytes.count else { return }
          let low = bytes.index(bytes.startIndex, offsetBy: start)
          refs += matches(
            String(source[low..<bytes.index(low, offsetBy: end - start)]), base: start)
          return
        }
        var opaque: [String: Int] = [:]
        for child in node.children {
          if let html = child as? InlineHTML {
            for hit in html.rawHTML.matches(of: opaqueTag) {
              let name = hit.output.2.lowercased()
              opaque[name] = max(0, (opaque[name] ?? 0) + (hit.output.1.isEmpty ? 1 : -1))
            }
          } else if !opaque.values.contains(where: { $0 > 0 }) {
            visit(child)
          }
        }
      }
      visit(Document(parsing: source, options: [.disableSmartOpts]))
      return refs
    }
  }
  private static func matches(_ text: String, base: Int) -> [Reference] {
    guard text.contains("#"), let token else { return [] }
    let addrs = MarkdownAutolink.addresses(in: text)
    return token.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { hit in
      guard let rng = Range(hit.range(at: 2), in: text),
        let digits = Range(hit.range(at: 5), in: text), text[digits].first != "0",
        text[digits].count <= 10, let num = UInt64(text[digits]),
        !addrs.contains(where: { $0.range.overlaps(rng) })
      else { return nil }
      if let pre = Range(hit.range(at: 1), in: text), let chr = text[pre].first, chr.isLetter,
        text[..<pre.upperBound].firstMatch(
          of: #/[/\\][\p{Han}\p{Hiragana}\p{Katakana}\p{Hangul}]+$/#) != nil
      {
        return nil
      }
      var repo: String?
      if let ownerRng = Range(hit.range(at: 3), in: text),
        let nameRng = Range(hit.range(at: 4), in: text)
      {
        let (owner, name) = (text[ownerRng], text[nameRng])
        guard owner.last != "-", !owner.allSatisfy(\.isNumber),
          !nonOwners.contains(owner.lowercased()), name != ".", name != "..",
          name.firstMatch(of: /[^.]\.[A-Za-z0-9]+$/) == nil
        else { return nil }
        repo = "\(owner)/\(name)"
      }
      let start = base + text.utf8.distance(from: text.utf8.startIndex, to: rng.lowerBound)
      return (start..<start + text[rng].utf8.count, num, repo)
    }
  }
}
struct SideAnswerMarkdown {
  let answer: String
  func makeView(in ctx: TabCtx) -> NativeView {
    MarkdownView(answer, isStreaming: false, linkedText: ctx.chatPullRequestScope.resolve(answer))
      .makeView(in: ctx)
  }
}
