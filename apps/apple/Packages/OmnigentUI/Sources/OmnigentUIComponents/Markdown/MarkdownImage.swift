public import Foundation
import OmnigentPlatform
import OmnigentWorkspaceUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Workspace and embedded image sources. Private PR attachments have their own scoped reader.
nonisolated enum MarkdownImageSource: Hashable {
  /// A file in the session's workspace, as cited.
  case workspace(String)
  /// A `data:image/…;base64,` URL.
  case data(mimeType: String, base64: Substring)

  /// Largest image decoded from a `data:` URL.
  static let maxDataBytes = 10 * 1024 * 1024
  private static let rasterTypes: Set<String> = [
    "image/png", "image/jpeg", "image/jpg", "image/gif", "image/webp",
  ]

  init?(_ source: String) {
    if source.prefix(5).lowercased() == "data:" {
      guard let comma = source.firstIndex(of: ","),
        case let header = source[source.index(source.startIndex, offsetBy: 5)..<comma]
          .lowercased(),
        header.hasSuffix(";base64"), Self.rasterTypes.contains(String(header.dropLast(7)))
      else { return nil }
      self = .data(
        mimeType: String(header.dropLast(7)), base64: source[source.index(after: comma)...])
      return
    }
    guard let path = WorkspacePaths.linkedPath(source) else { return nil }
    self = .workspace(path)
  }

  @MainActor static func failureTarget(
    _ source: String, viewer: WorkspaceFileLinks?, reader: WorkspaceFileLinks?
  ) -> WorkspaceFileTarget? {
    guard let viewer, viewer === reader, let path = Self(source)?.suggestedName,
      WorkspacePaths.isFileDestination(source)
    else { return nil }
    return viewer.imageTarget(path)
  }

  /// The decoded bytes of a `data:` URL.
  @concurrent static func decode(_ base64: Substring) async throws -> Data {
    try Task.checkCancellation()
    guard base64.utf8.count <= ((maxDataBytes + 2) / 3) * 4 else {
      throw MarkdownImageError.tooLarge
    }
    guard let data = Data(base64Encoded: String(base64), options: .ignoreUnknownCharacters)
    else { throw MarkdownImageError.undecodable }
    guard data.count <= maxDataBytes else { throw MarkdownImageError.tooLarge }
    return data
  }
}

/// Why a markdown image could not be shown.
nonisolated public enum WorkspaceImageError: LocalizedError {
  /// The source is not a path inside the session's workspace.
  case notInWorkspace
  /// The file is not an image the platform decodes.
  case notAnImage

  /// What the image's placeholder says.
  public var errorDescription: String? {
    switch self {
    case .notInWorkspace: "The image is not a file in this session's workspace."
    case .notAnImage: "The file is not an image this app can show."
    }
  }
}

/// Why an inline image is not shown.
nonisolated enum MarkdownImageError: LocalizedError {
  case tooLarge
  case undecodable
  case unavailable

  var errorDescription: String? {
    switch self {
    case .tooLarge: "The image is larger than 10 MB."
    case .undecodable: "The image data could not be decoded."
    case .unavailable: "Workspace images are not available here."
    }
  }
}

/// Displays a supported Markdown image and exposes the reason a read failed.
struct MarkdownImageView {
  let source: String
  let alt: String
  var failure: String?

  func makeView(in context: NativeViewContext, reusing previous: NativeView? = nil) -> NativeView {
    if let failure { return unavailable(failure, in: context) }
    if let attachment = PullRequestMarkdownAttachment(source) {
      return PullRequestMarkdownImage(attachment: attachment, alt: alt).makeView(in: context)
    }
    let links = context.workspaceImageLinks
    return LoadedImageView(
      id: links?.imageKey(source) ?? source, alt: alt,
      suggestedName: MarkdownImageSource(source)?.suggestedName,
      load: { try await MarkdownImageSource.read(source, using: links) },
      unavailable: { unavailable($0, in: context) }
    ).makeView(in: context, reusing: previous)
  }

  private func unavailable(_ reason: String, in context: NativeViewContext) -> NativeView {
    let viewer = context.workspaceFileLinks
    let surface = NativeStack(
      .horizontal,
      insets: ContentInsets(
        horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small))
    surface.backdrop = ThemeBackdrop(.card(tint: .hover), in: context, radius: Theme.Radius.small)
    let description: String
    let message: NativeView
    if let target = MarkdownImageSource.failureTarget(
      source, viewer: viewer, reader: context.workspaceImageLinks), let viewer
    {
      message = ContentAction(
        URL(filePath: target.path).lastPathComponent, symbol: "photo",
        in: context
      ) { viewer.open(target) }
      message.identify("chat-image-open-file")
      description = "Open \(target.path)"
    } else {
      let title = alt.isEmpty ? "Image" : alt
      message = contentLabel(title, font: context.font(.callout), color: .secondaryText)
      description = "\(title), not shown: \(reason)"
    }
    #if os(macOS)
      message.setAccessibilityLabel(description)
      message.toolTip = reason
    #else
      message.accessibilityLabel = description
      message.accessibilityHint = reason
    #endif
    surface.append(message, share: 1)
    return surface
  }
}

// The session-scoped byte reader shared by Markdown documents and retained transcript images.
extension MarkdownImageSource {
  var suggestedName: String? {
    if case .workspace(let path) = self { return path }
    return nil
  }

  @MainActor static func read(_ source: String, using links: WorkspaceFileLinks?) async throws
    -> Data
  {
    switch Self(source) {
    case .data(_, let base64): return try await Self.decode(base64)
    case .workspace(let path):
      guard let links, links.readsImages else { throw MarkdownImageError.unavailable }
      return try await links.image(at: path)
    case nil: throw MarkdownImageError.undecodable
    }
  }
}

/// An inline image with an original-size preview and a caller-provided load failure view.
struct LoadedImageView {
  let id: String
  let alt: String
  var suggestedName: String?
  let load: @MainActor () async throws -> Data
  let unavailable: @MainActor (String) -> NativeView

  func makeView(in context: NativeViewContext, reusing previous: NativeView? = nil) -> NativeView {
    let slot = previous as? ImageSlot ?? ImageSlot(frame: .zero)
    slot.show(self, in: context)
    return slot
  }
}

private final class ImageSlot: NativeSlot {
  private struct Source: Equatable {
    let id: String
    let suggestedName: String?
    let reader: ObjectIdentifier?
    let scope: WorkspaceFileLinks.Scope?
    let attachments: ObjectIdentifier?
  }

  #if os(macOS)
    private typealias Photo = MacChatPhoto
  #else
    private typealias Photo = MobileChatPhoto
  #endif

  private var source: Source?
  private var request: Task<Void, Never>?
  private var image: LoadedImageView?
  private var context = NativeViewContext()
  private var photo: Photo?
  private var failure: String?
  isolated deinit { request?.cancel() }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    if photo == nil, failure == nil {
      return CGSize(width: min(limit.width ?? 160, 160), height: 120)
    }
    return super.preferredSize(in: limit)
  }

  func show(_ image: LoadedImageView, in context: NativeViewContext) {
    self.image = image
    self.context = context
    let key = Source(
      id: image.id, suggestedName: image.suggestedName,
      reader: context.workspaceImageLinks.map(ObjectIdentifier.init),
      scope: context.workspaceImageLinks?.scope,
      attachments: context.attachmentPreviews.map(ObjectIdentifier.init))
    guard source != key else {
      refresh()
      return
    }
    source = key
    request?.cancel()
    photo = nil
    failure = nil
    refresh()
    request = Task { [weak self] in
      do {
        let data = try await image.load()
        try Task.checkCancellation()
        #if os(macOS)
          let preview = try await MacChatPhoto.preview(from: data)
          try Task.checkCancellation()
          self?.photo = MacChatPhoto(data: data, image: preview, suggestedName: image.suggestedName)
        #else
          let photo = try MobileChatPhoto(
            data: data, suggestedName: image.suggestedName, scale: context.displayScale)
          self?.photo = photo
          self?.refresh()
          try await photo.preparePreview()
          try Task.checkCancellation()
        #endif
        self?.refresh()
      } catch is CancellationError {
        return
      } catch {
        guard !Task.isCancelled else { return }
        self?.failure = error.localizedDescription
        self?.refresh()
      }
    }
  }

  private func refresh() {
    guard let image else { return }
    if let failure {
      content = image.unavailable(failure)
      return
    }
    #if os(macOS)
      guard let photo else {
        content = LoadingCaptionView(title: "Loading image \(image.alt)")
        return
      }
      let value = MacMarkdownImagePreview(photo: photo, title: image.alt)
    #else
      let value = MobileMarkdownImagePreview(photo: photo, title: image.alt, image: photo?.preview)
    #endif
    install(value)
  }

  private func install<Preview: NativeControlConfiguration>(_ preview: Preview) {
    if let current = content as? BoundControl<Preview> {
      current.apply(preview, in: context)
      invalidateMeasurement()
    } else {
      content = preview.makeView(in: context)
    }
  }
}

nonisolated enum ChatImageZoom {
  static let minimum: CGFloat = 0.25
  static let maximum: CGFloat = 8

  static func clamped(_ value: CGFloat) -> CGFloat { min(max(value, minimum), maximum) }

  static func inlineSize(_ natural: CGSize, width: CGFloat, reserved: CGFloat) -> CGSize {
    let available = CGSize(width: min(max(width - reserved, 0), 560), height: 256)
    let image = fitted(natural, in: available)
    return CGSize(
      width: min(width, max(28, ceil(image.width)) + reserved),
      height: max(28, ceil(image.height)))
  }

  static func fitted(_ size: CGSize, in bounds: CGSize) -> CGSize {
    guard size.width > 0, size.height > 0 else { return bounds }
    let ratio = min(bounds.width / size.width, bounds.height / size.height, 1)
    return CGSize(width: size.width * ratio, height: size.height * ratio)
  }
}
