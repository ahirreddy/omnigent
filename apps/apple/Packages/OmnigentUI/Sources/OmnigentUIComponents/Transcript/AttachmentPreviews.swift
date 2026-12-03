public import Foundation
public import SwiftUI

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

extension EnvironmentValues {
  /// Reads uploaded message images; `nil` shows every attachment as a chip.
  @Entry public var attachmentPreviews: AttachmentPreviews?
}
