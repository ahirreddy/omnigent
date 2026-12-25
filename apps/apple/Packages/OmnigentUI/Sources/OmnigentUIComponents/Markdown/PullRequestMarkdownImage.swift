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
      if name.lowercased() == "src" { source = value } else if name.lowercased() == "alt" {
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
    #if os(macOS)
      return MacPullRequestImage(attachment: attachment, alt: alt, reader: reader).makeView(
        in: context)
    #else
      let slot = NativeSlot(frame: .zero)
      func render() -> NativeView {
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
            button.configureAccessibility(help: reason)
            row.append(button, share: 1)
            if reader.readsThroughHost {
              row.append(
                ContentAction("Try Again", in: context) { [weak slot] in
                  reader.forget?(address)
                  slot?.content = render()
                })
            }
            return row
          }
        ).makeView(in: context)
      }
      slot.content = render()
      return slot
    #endif
  }
}

#if os(macOS)
  struct MacPullRequestImage: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = Card
    let attachment: PullRequestMarkdownAttachment
    let alt: String
    let reader: PullRequestImageReader?
    var title: String { alt.isEmpty ? String(localized: "View attachment") : alt }

    static func unscoped(_ block: MarkdownBlock, style: TranscriptTableTextStyle) -> Self? {
      guard case .image(let source, let alt) = block,
        style.environment.values?.pullRequestImageReader == nil,
        let attachment = PullRequestMarkdownAttachment(source)
      else { return nil }
      return Self(attachment: attachment, alt: alt, reader: nil)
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
      if natural <= room || room == 0 { return CGSize(width: min(natural, room), height: lineHeight) }
      let rect = text.boundingRect(
        with: CGSize(width: room, height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
      return CGSize(
        width: room,
        height: max(1, (rect.height / NSLayoutManager().defaultLineHeight(for: font)).rounded())
          * lineHeight)
    }

    func makeControl(context: Context) -> Card { Card(frame: .zero) }
    func refresh(_ view: Card, context: Context) {
      view.show(self, in: context.environment, ramp: context.environment.typeRamp)
    }
    func measure(_ proposal: ControlSizeLimit, control nsView: Card, context: Context) -> CGSize? {
      nsView.size(width: proposal.width ?? .greatestFiniteMagnitude)
    }
    static func releaseControl(_ nsView: Card, coordinator: Void) { nsView.retire() }

    private struct Identity: Equatable {
      let address: URL
      let scope: [String]
      let generation: UUID?
    }
    private enum Phase {
      case link, loading, ready
      case failed(String)
    }

    final class Card: NSView, TranscriptTableBlockSurface {
      var offeredWidth: CGFloat = 0
      var piece = -1
      var markdownTable: MarkdownTable? { nil }
      var sizeChanged: (() -> Void)?
      var idealHeight: CGFloat { size(width: offeredWidth).height }
      override var isFlipped: Bool { true }

      private let link = MacPressButton()
      private var progress: NativeSpinner?
      private var retry: MacPressButton?
      private var photo: MacChatImageView?
      private var task: Task<Void, Never>?
      private var identity: Identity?
      private var content: MacPullRequestImage?
      private var openURL: ((URL) -> Void)?
      private var phase = Phase.link
      private var ramp = TypeRamp(body: TypeRamp.defaultBody)
      private var loadingFill = NSColor.clear
      private var rightToLeft = false
      private var enabled = true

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
        let (reader, usable) = (content.reader, content.reader?.isCurrent() == true)
        let next = Identity(
          address: content.attachment.url, scope: usable ? reader?.scope ?? [] : [],
          generation: usable ? reader?.generation : nil)
        (self.content, self.ramp, loadingFill, rightToLeft, enabled, link.alignment) = (
          content, ramp, ThemeColor.hover.resolve(in: values),
          values.layoutDirection == .rightToLeft, values.isEnabled,
          values.layoutDirection == .rightToLeft ? .right : .left
        )
        openURL = TranscriptTableTextCell.openURL(in: values)
        let tint = Theme.link.resolve(in: values)
        if link.title != content.title || link.font?.pointSize != ramp.body
          || link.contentTintColor != tint
        {
          (link.title, link.font, link.contentTintColor) = (
            content.title, .systemFont(ofSize: ramp.body), tint
          )
          link.setAccessibilityLabel(content.title)
        }
        if identity != next {
          reset()
          (identity, phase) = (next, usable ? .loading : .link)
        }
        updateControls()
        readIfVisible()
      }

      func size(width: CGFloat) -> CGSize {
        guard let content else { return .zero }
        switch phase {
        case .ready:
          return MacChatImageView.size(
            photo?.photo.map { .init(natural: $0.image.size, canSave: $0.document != nil) },
            width: width)
        case .loading: return MacChatImageView.size(nil, width: width)
        case .link, .failed:
          let reserve = retryWidth(width) + retryGap
          let linkSize = content.linkSize(width: max(0, width - reserve), ramp: ramp)
          return CGSize(width: min(width, linkSize.width + reserve), height: linkSize.height)
        }
      }

      override var intrinsicContentSize: CGSize {
        size(width: bounds.width > 0 ? bounds.width : .greatestFiniteMagnitude)
      }
      private var retryGap: CGFloat { retry?.isHidden == false ? Theme.Spacing.small : 0 }
      private func retryWidth(_ width: CGFloat) -> CGFloat {
        retry.flatMap { $0.isHidden ? nil : min(width, ceil($0.intrinsicContentSize.width)) } ?? 0
      }

      override func layout() {
        super.layout()
        let size = size(width: bounds.width)
        let (edge, reserved) = (rightToLeft ? bounds.width - size.width : 0, retryWidth(size.width))
        let linkWidth = max(0, size.width - reserved - retryGap)
        link.frame = CGRect(
          x: rightToLeft ? edge + size.width - linkWidth : edge, y: 0, width: linkWidth,
          height: size.height)
        retry?.frame = CGRect(
          x: rightToLeft ? edge : edge + size.width - reserved, y: 0, width: reserved,
          height: size.height)
        photo?.frame = CGRect(origin: CGPoint(x: edge, y: 0), size: size)
        if let progress {
          let spinner = progress.intrinsicContentSize
          progress.place(
            x: edge + (size.width - spinner.width) / 2, y: (size.height - spinner.height) / 2,
            width: spinner.width, height: spinner.height)
        }
      }

      override func draw(_ dirtyRect: NSRect) {
        guard case .loading = phase else { return }
        loadingFill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: Theme.Radius.small, yRadius: Theme.Radius.small)
          .fill()
      }

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if !isAttachedToWindow {
          task?.cancel()
          task = nil
          progress?.isSpinning = false
          photo?.closePreview()
        } else if content?.reader?.isCurrent() == false {
          revoke()
        } else {
          readIfVisible()
        }
      }

      private func updateControls() {
        let failure: String? = if case .failed(let reason) = phase { reason } else { nil }
        let offersRetry = failure != nil && content?.reader?.readsThroughHost == true
        if offersRetry, retry == nil {
          let button = MacPressButton(
            title: String(localized: "Try Again"), target: self, action: #selector(tryAgain))
          button.isBordered = false
          button.configureAccessibility(label: button.title)
          addSubview(button)
          retry = button
        }
        retry?.isHidden = !offersRetry
        retry?.isEnabled = enabled
        switch phase {
        case .link, .failed: link.isHidden = false
        case .loading, .ready: link.isHidden = true
        }
        link.isEnabled = enabled
        link.setToolTip(failure)
        if !link.isHidden || photo?.photo != nil {
          progress?.isSpinning = false
          progress?.isHidden = true
        }
        photo?.rightToLeft = rightToLeft
        if let photo, let current = photo.photo {
          photo.show(current, title: content?.alt ?? "", enabled: enabled)
        }
        (needsDisplay, needsLayout) = (true, true)
      }

      private func changed() {
        updateControls()
        invalidateIntrinsicContentSize()
        sizeChanged?()
      }

      @objc private func openLink() {
        if enabled, let address = content?.attachment.url { openURL?(address) }
      }

      @objc private func tryAgain() {
        guard enabled, case .failed = phase, let content, let reader = content.reader,
          reader.readsThroughHost, reader.isCurrent()
        else { return }
        reader.forget?(content.attachment.url.absoluteString)
        phase = .loading
        changed()
        readIfVisible()
      }

      private func revoke() {
        reset()
        (identity, phase) = (nil, .link)
        changed()
      }

      private func reset() {
        task?.cancel()
        task = nil
        progress?.isSpinning = false
        photo?.show(nil, title: "", enabled: false)
      }

      func retire() {
        reset()
        (content, identity) = (nil, nil)
        openURL = nil
      }

      private func readIfVisible() {
        guard case .loading = phase, isAttachedToWindow, task == nil,
          let content, let reader = content.reader, reader.isCurrent(), let identity
        else { return }
        let indicator = progress ?? NativeSpinner(size: .small, spinning: false)
        if progress == nil {
          addSubview(indicator)
          progress = indicator
        }
        (indicator.isHidden, indicator.isSpinning) = (false, true)
        indicator.configureAccessibility(label: "Loading image \(content.alt)")
        task = Task { [weak self] in
          do {
            let bytes = try await reader.read(identity.address.absoluteString)
            try Task.checkCancellation()
            guard reader.isCurrent() else { throw CancellationError() }
            let raster = try await MacChatPhoto.preview(from: bytes)
            guard !Task.isCancelled, let self, self.identity == identity else { return }
            guard reader.isCurrent() else {
              revoke()
              return
            }
            let view = photo ?? MacChatImageView(frame: .zero)
            if photo == nil {
              addSubview(view)
              photo = view
            }
            view.allowsPhotoAction = { [weak self] in
              self?.identity == identity && reader.isCurrent()
            }
            view.show(
              MacChatPhoto(data: bytes, image: raster, suggestedName: nil),
              title: self.content?.alt ?? "", enabled: enabled)
            phase = .ready
          } catch {
            guard !Task.isCancelled, let self, self.identity == identity else { return }
            task = nil
            if !reader.isCurrent() {
              revoke()
              return
            }
            if error is CancellationError { return }
            phase = .failed(error.localizedDescription)
          }
          self?.task = nil
          self?.changed()
        }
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
      parts.query = nil
      parts.fragment = nil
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
        } else {
          urls[candidate.number]
        }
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
    )
    .makeView(in: context)
  }
}
