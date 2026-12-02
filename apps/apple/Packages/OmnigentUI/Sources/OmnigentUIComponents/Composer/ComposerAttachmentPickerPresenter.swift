import Foundation
import PhotosUI
import UniformTypeIdentifiers

/// A request attaches to the window that owns its composer, including when several chats are open.
struct ComposerAttachmentPickerPresenter {
  enum Kind { case files, photos }

  let kind: Kind
  let files: (Result<[URL], any Error>) -> Void
  let photos: ([any PickedPhoto]) -> Void
  let dismiss: () -> Void

  static func makePhotoPicker() -> PHPickerViewController {
    var configuration = PHPickerConfiguration()
    configuration.selectionLimit = 0
    configuration.filter = .any(of: [.images, .videos])
    return PHPickerViewController(configuration: configuration)
  }

  func pickedMedia(_ providers: [NSItemProvider]) {
    if !providers.isEmpty { photos(providers.map(PickedMediaProvider.init)) }
  }
}

private struct PickedMediaProvider: PickedPhoto {
  let provider: NSItemProvider
  var supportedContentTypes: [UTType] {
    provider.registeredContentTypes.filter {
      $0.conforms(to: .image) || $0.conforms(to: .movie) || $0.conforms(to: .video)
    }
  }

  func loadData() async throws -> Data? {
    guard let type = supportedContentTypes.first else { return nil }
    return try await ItemProviderLoader.optionalData(from: provider, type: type)
  }
}
