public import Foundation
import OmnigentWorkspaceUI
import SwiftUI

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
struct MarkdownImageView: View {
  let source: String
  let alt: String
  var failure: String?
  @Environment(\.workspaceFileLinks) private var viewer
  @Environment(\.workspaceImageLinks) private var links

  var body: some View {
    if let failure {
      unavailable(failure)
    } else if let attachment = PullRequestMarkdownAttachment(source) {
      PullRequestMarkdownImage(attachment: attachment, alt: alt)
    } else {
      localImage
    }
  }

  private var localImage: some View {
    LoadedImageView(
      id: links?.imageKey(source) ?? source, alt: alt,
      suggestedName: MarkdownImageSource(source)?.suggestedName,
      load: { try await MarkdownImageSource.read(source, using: links) }, unavailable: unavailable
    )
    .id(links.map(ObjectIdentifier.init))
  }

  @ViewBuilder private func unavailable(_ reason: String) -> some View {
    if let target = MarkdownImageSource.failureTarget(source, viewer: viewer, reader: links),
      let viewer
    {
      Button {
        viewer.open(target)
      } label: {
        imageLabel(URL(filePath: target.path).lastPathComponent)
      }
      .buttonStyle(.plain)
      .help(reason)
      .accessibilityLabel("Open \(target.path)")
      .accessibilityIdentifier("chat-image-open-file")
    } else {
      imageLabel(alt.isEmpty ? "Image" : alt)
        .help(reason)
        .accessibilityLabel("\(alt.isEmpty ? "Image" : alt), not shown: \(reason)")
    }
  }

  private func imageLabel(_ title: String) -> some View {
    Label(title, systemImage: "photo")
      .font(.callout)
      .foregroundStyle(.secondary)
      .padding(.horizontal, Theme.Spacing.medium)
      .padding(.vertical, Theme.Spacing.small)
      .background(ThemeColor.hover, in: .rect(cornerRadius: Theme.Radius.small))
  }

}

// The session-scoped byte reader shared by hosted Markdown and retained transcript images.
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
struct LoadedImageView<Unavailable: View>: View {
  /// Identifies the bytes: a new id loads again.
  let id: String
  let alt: String
  var suggestedName: String?
  let load: @MainActor () async throws -> Data
  @ViewBuilder let unavailable: (String) -> Unavailable
  @State private var result: (id: String, phase: Phase)?
  @Environment(\.displayScale) private var displayScale

  private enum Phase {
    #if os(macOS)
      case loaded(MacChatPhoto)
    #else
      case loaded(MobileChatPhoto)
    #endif
    case failed(String)
  }

  var body: some View {
    content
      .task(id: id) { await read() }
  }

  @ViewBuilder private var content: some View {
    #if os(iOS)
      let phase = result.flatMap { $0.id == id ? $0.phase : nil }
      if case .failed(let reason) = phase {
        unavailable(reason)
      } else {
        let photo: MobileChatPhoto? = if case .loaded(let photo) = phase { photo } else { nil }
        MobileMarkdownImagePreview(photo: photo, title: alt, image: photo?.preview)
      }
    #else
      if let result, result.id == id {
        switch result.phase {
        case .loaded(let photo): MacMarkdownImagePreview(photo: photo, title: alt)
        case .failed(let reason):
          unavailable(reason)
        }
      } else {
        RoundedRectangle(cornerRadius: Theme.Radius.small)
          .fill(ThemeColor.hover)
          .frame(width: 160, height: 120)
          .overlay { ProgressView().controlSize(.small) }
          .accessibilityLabel("Loading image \(alt)")
      }
    #endif
  }

  private func read() async {
    do {
      let data = try await load()
      try Task.checkCancellation()
      #if os(macOS)
        let image = try await MacChatPhoto.preview(from: data)
        try Task.checkCancellation()
        result = (id, .loaded(MacChatPhoto(data: data, image: image, suggestedName: suggestedName)))
      #else
        let photo = try MobileChatPhoto(
          data: data, suggestedName: suggestedName, scale: displayScale)
        try Task.checkCancellation()
        result = (id, .loaded(photo))
        try await photo.preparePreview()
      #endif
    } catch is CancellationError {
      // Scrolled away mid-read; the next appearance reads again.
    } catch {
      guard !Task.isCancelled else { return }
      result = (id, .failed(error.localizedDescription))
    }
  }
}

/// An image shown large, fitted to the window, with zoom.
struct ImageLightbox: View {
  let image: Image
  let size: CGSize
  let title: String
  var document: ChatImageExport?
  @Environment(\.dismiss) private var dismiss
  @State private var zoom: CGFloat = 1
  @GestureState(initialValue: 1) private var pinch: CGFloat

  var body: some View {
    NavigationStack {
      GeometryReader { geometry in
        let fitted = ChatImageZoom.fitted(size, in: geometry.size)
        ScrollView([.horizontal, .vertical]) {
          image.resizable().scaledToFit()
            .frame(width: fitted.width * scale, height: fitted.height * scale)
            .frame(minWidth: geometry.size.width, minHeight: geometry.size.height)
        }
        .gesture(
          MagnifyGesture()
            .updating($pinch) { value, state, _ in state = value.magnification }
            .onEnded { value in zoom = ChatImageZoom.clamped(zoom * value.magnification) })
      }
      .navigationTitle(title.isEmpty ? "Image" : title)
      .toolbar {
        ToolbarItemGroup {
          if let document { SaveChatImageButton(document: document) }
          Button("Zoom Out", systemImage: "minus.magnifyingglass") {
            zoom = ChatImageZoom.clamped(zoom / 1.5)
          }
          .keyboardShortcut("-", modifiers: .command)
          Button("Fit to Window", systemImage: "arrow.down.right.and.arrow.up.left") { zoom = 1 }
            .keyboardShortcut("0", modifiers: .command)
          Button("Zoom In", systemImage: "plus.magnifyingglass") {
            zoom = ChatImageZoom.clamped(zoom * 1.5)
          }
          .keyboardShortcut("=", modifiers: .command)
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }
            .accessibilityIdentifier("chat-image-done")
        }
      }
    }
    #if os(macOS)
      .frame(minWidth: 640, idealWidth: 960, minHeight: 480, idealHeight: 720)
    #endif
  }

  private var scale: CGFloat { ChatImageZoom.clamped(zoom * pinch) }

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
