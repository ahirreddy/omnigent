public import Foundation
public import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The detail controller owns this reader while any tab on the page can display its images.
final class PullRequestImagePage {
  private var reader: PullRequestImageReader?
  private let cache: ScopedImageCache
  private var page: ScopedImageCache.Page?

  init(reader: PullRequestImageReader?, cache: ScopedImageCache = .shared) {
    self.cache = cache
    update(reader: reader)
  }

  isolated deinit {
    if let page { cache.release(page) }
  }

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
    let original = result
    let cache = cache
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
    makePlatformView(in: context, reader: context.pullRequestImageReader)
  }
}

#if os(macOS)
  extension PullRequestMarkdownImage {
    fileprivate func makePlatformView(
      in context: NativeViewContext, reader: PullRequestImageReader?
    ) -> NativeView {
      MacPullRequestImage(attachment: attachment, alt: alt, reader: reader).makeView(in: context)
    }
  }

  /// A provider attachment is an ordinary link outside an authorized pull request page.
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
    {
      unscoped(block, style: style)?.linkSize(width: width, ramp: style.ramp).height
    }

    static func textSize(_ text: String, width: CGFloat, ramp: TypeRamp) -> CGSize {
      let font = NSFont.systemFont(ofSize: ramp.body)
      let lineHeight = ceil(ramp.bodyLineHeight)
      let room = max(0, width)
      let natural = ceil(text.size(withAttributes: [.font: font]).width)
      if natural <= room || room == 0 {
        return CGSize(width: min(natural, room), height: lineHeight)
      }
      let line = NSLayoutManager().defaultLineHeight(for: font)
      let rect = text.boundingRect(
        with: CGSize(width: room, height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
      return CGSize(width: room, height: max(1, (rect.height / line).rounded()) * lineHeight)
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
      case link, loading
      case failed(String)
      case ready
    }
  }

  extension MacPullRequestImage {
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
        link.cell = MacPressButton.AccessibleCell()
        link.isBordered = false
        link.cell?.wraps = true
        link.cell?.lineBreakMode = .byWordWrapping
        link.setAccessibilityRole(.link)
        link.target = self
        link.action = #selector(openLink)
        addSubview(link)
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

      func show(_ content: MacPullRequestImage, in values: NativeViewContext, ramp: TypeRamp) {
        let reader = content.reader
        let usable = reader?.isCurrent() == true
        let next = Identity(
          address: content.attachment.url, scope: usable ? reader?.scope ?? [] : [],
          generation: usable ? reader?.generation : nil)
        self.content = content
        self.ramp = ramp
        loadingFill = ThemeColor.hover.resolve(in: values)
        rightToLeft = values.layoutDirection == .rightToLeft
        enabled = values.isEnabled
        openURL = TranscriptTableTextCell.openURL(in: values)
        link.alignment = rightToLeft ? .right : .left
        let tint = Theme.link.resolve(in: values)
        if link.title != content.title || link.font?.pointSize != ramp.body
          || link.contentTintColor != tint
        {
          link.title = content.title
          link.font = .systemFont(ofSize: ramp.body)
          link.contentTintColor = tint
          link.setAccessibilityLabel(content.title)
        }
        if identity != next {
          reset()
          identity = next
          phase = usable ? .loading : .link
        }
        updateControls()
        readIfVisible()
      }

      func size(width: CGFloat) -> CGSize {
        guard let content else { return .zero }
        switch phase {
        case .ready:
          let geometry = photo?.photo.map {
            MacChatImageView.Geometry(natural: $0.image.size, canSave: $0.document != nil)
          }
          return MacChatImageView.size(geometry, width: width)
        case .loading:
          return MacChatImageView.size(nil, width: width)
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
        guard let retry, !retry.isHidden else { return 0 }
        return min(width, ceil(retry.intrinsicContentSize.width))
      }

      override func layout() {
        super.layout()
        let size = size(width: bounds.width)
        let edge = rightToLeft ? bounds.width - size.width : 0
        let reserved = retryWidth(size.width)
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
            in: CGRect(
              x: edge + (size.width - spinner.width) / 2, y: (size.height - spinner.height) / 2,
              width: spinner.width, height: spinner.height))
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
        let failure: String?
        switch phase {
        case .failed(let reason): failure = reason
        default: failure = nil
        }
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
        needsDisplay = true
        needsLayout = true
      }

      private func changed() {
        updateControls()
        invalidateIntrinsicContentSize()
        sizeChanged?()
      }

      @objc private func openLink() {
        guard enabled, let address = content?.attachment.url else { return }
        openURL?(address)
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
        identity = nil
        phase = .link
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
        content = nil
        identity = nil
        openURL = nil
      }
    }
  }
  extension MacPullRequestImage.Card {
    private func readIfVisible() {
      guard case .loading = phase, isAttachedToWindow, task == nil,
        let content, let reader = content.reader, reader.isCurrent(), let identity
      else { return }
      let indicator = progress ?? NativeSpinner(size: .small, spinning: false)
      if progress == nil {
        addSubview(indicator)
        progress = indicator
      }
      indicator.isHidden = false
      indicator.configureAccessibility(label: "Loading image \(content.alt)")
      indicator.isSpinning = true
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
          view.allowsPhotoAction = { [weak self] in self?.identity == identity && reader.isCurrent()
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
#else
  extension PullRequestMarkdownImage {
    fileprivate func makePlatformView(
      in context: NativeViewContext, reader: PullRequestImageReader?
    ) -> NativeView {
      let slot = NativeSlot(frame: .zero)
      slot.content = image(in: slot, context: context, reader: reader)
      return slot
    }

    private func image(
      in slot: NativeSlot, context: NativeViewContext, reader: PullRequestImageReader?
    ) -> NativeView {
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
                guard let slot else { return }
                reader.forget?(address)
                slot.content = image(in: slot, context: context, reader: reader)
              })
          }
          return row
        }
      ).makeView(in: context)
    }
  }
#endif
