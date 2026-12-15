public import Foundation
public import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Reads session images on demand without carrying their bytes in transcript rows.
@MainActor
public final class AttachmentPreviews {
  private let read: @MainActor (String) async throws -> Data
  private let cache = ScopedImageCache.shared
  private let page: ScopedImageCache.Page

  #if os(macOS)
    var geometry = BoundedCache<String, TranscriptAttachmentImage.Geometry>(limit: 256)
  #endif

  /// Previews over the owning session's authorized attachment reader.
  /// - Parameter read: The bytes of one attachment, by session file or message reference.
  public init(read: @escaping @MainActor (String) async throws -> Data) {
    self.read = read
    page = cache.retain(["message-attachments", UUID().uuidString])
  }

  isolated deinit { cache.release(page) }

  /// Stop pending reads and release the session’s cached bytes when its view goes away.
  public func invalidate() {
    cache.release(page)
    #if os(macOS)
      geometry.removeAll { _, _ in true }
    #endif
  }

  /// The bytes of the attachment `reference` names.
  func data(for reference: String) async throws -> Data {
    try await cache.image(reference, on: page) { [read] in try await read(reference) }
  }
}

extension Attachment {
  /// The session file or message-image reference a preview can read.
  var previewableImage: String? {
    guard kind == .image else { return nil }
    return reference
  }
}

extension NativeViewContext {
  /// Reads uploaded message images; `nil` shows every attachment as a chip.
  public var attachmentPreviews: AttachmentPreviews? {
    get { self[AttachmentPreviewsOption.self] }
    set { self[AttachmentPreviewsOption.self] = newValue }
  }

  private enum AttachmentPreviewsOption: NativeContextKey {
    static let defaultValue: AttachmentPreviews? = nil
  }
}

struct AttachmentStrip {
  let attachments: [Attachment]

  func makeView(in context: NativeViewContext) -> NativeView {
    #if os(macOS)
      if let view = MacMessageAccessory(.attachments(attachments), in: context) { return view }
    #endif
    let flow = FlowLayout(spacing: Theme.Spacing.small)
    for attachment in attachments {
      let chip = AttachmentChip(
        attachment: attachment, open: context.conversationActions.openAttachment)
      if let previews = context.attachmentPreviews, let reference = attachment.previewableImage {
        let image = LoadedImageView(
          id: reference, alt: attachment.title, suggestedName: attachment.title
        ) {
          try await previews.data(for: reference)
        } unavailable: { reason in
          let view = chip.makeView(in: context)
          view.explain(reason)
          return view
        }
        flow.addSubview(image.makeView(in: context))
      } else {
        flow.addSubview(chip.makeView(in: context))
      }
    }
    return flow
  }
}

private struct AttachmentChip {
  let attachment: Attachment
  let open: (@MainActor (Attachment) -> Void)?

  func makeView(in context: NativeViewContext) -> NativeView {
    let button = ContentAction(attachment.title, symbol: attachment.cardSymbol, in: context) {
      open?(attachment)
    }
    button.isEnabled = canOpen
    button.describeContent(attachment.cardLabel)
    button.explain(canOpen ? "Opens a preview" : attachment.reference ?? attachment.title)
    button.identify("attachment-\(attachment.id)")
    let stack = NativeStack(
      .vertical, insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small),
      alignment: .start)
    stack.backdrop = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.medium)
    stack.append(button)
    stack.append(
      contentLabel(
        attachment.cardSubtitle, font: context.font(.caption2), color: .secondaryText, lines: 1))
    guard let reference = attachment.copyableReference else { return stack }
    return ContentMenuHost(stack) { _ in
      [.action(.init(title: "Copy Reference", symbol: "doc.on.doc") { Pasteboard.copy(reference) })]
    }
  }

  private var canOpen: Bool { open != nil && attachment.copyableReference != nil }
}

extension Attachment {
  var cardLabel: String { "\(kind.rawValue.capitalized) attachment, \(title)" }
  var copyableReference: String? { isEmbedded ? nil : reference }

  var cardSubtitle: String {
    if isEmbedded { return "Embedded preview unavailable" }
    return mimeType ?? kind.rawValue.capitalized
  }

  var cardSymbol: String {
    switch kind {
    case .image: "photo"
    case .file: "doc"
    case .audio: "waveform"
    case .video: "film"
    }
  }
}
