public import Foundation
public import UniformTypeIdentifiers

/// Something the user added to the composer. The host reads, checks and stages it with the core's
/// attachment policy; the composer only collects it.
nonisolated public enum ComposerAttachmentInput: Hashable, Sendable {
  /// A file URL from the importer, a drop or a paste. Importer URLs are security scoped: the host
  /// must call `startAccessingSecurityScopedResource()` while it reads the file.
  case file(url: URL)
  /// Raw bytes from the photo picker or a pasted image.
  case data(Data, suggestedName: String, contentType: UTType)

  /// The name shown if reading the file fails.
  public var suggestedName: String {
    switch self {
    case .file(let url): url.lastPathComponent
    case .data(_, let name, _): name
    }
  }

  /// The bytes and name passed to the host's attachment policy.
  public struct Contents {
    /// Original filename.
    public let name: String
    /// MIME type reported by the system, when known.
    public let mediaType: String?
    /// The bytes to attach.
    public let data: Data
  }

  /// Reads a picked or pasted file under its security scope, or returns the supplied bytes.
  public func contents() throws -> Contents {
    switch self {
    case .file(let url):
      let accessing = url.startAccessingSecurityScopedResource()
      defer { if accessing { url.stopAccessingSecurityScopedResource() } }
      return Contents(
        name: url.lastPathComponent,
        mediaType: UTType(filenameExtension: url.pathExtension)?.preferredMIMEType,
        data: try Data(contentsOf: url))
    case .data(let data, let name, let type):
      return Contents(name: name, mediaType: type.preferredMIMEType, data: data)
    }
  }
}
