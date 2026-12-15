import Foundation
import OmnigentPlatform
import UniformTypeIdentifiers

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The delivery state above the composer: an uncertain send (blocking until acknowledged) or a
/// failed one. A failed message that could not return to the field, as the user had typed since,
/// is offered here: Restore puts it back and Discard drops it.
struct DeliveryBanner {
  let delivery: DeliveryState
  let acknowledge: (@MainActor () -> Void)?
  let dismiss: (@MainActor () -> Void)?
  /// Puts the offered message back in the field; `nil` when none is offered.
  var restore: (@MainActor () -> Void)?

  func makeView(in context: NativeViewContext) -> NativeView? {
    switch delivery {
    case .idle, .sending:
      return nil
    case .uncertain(let message):
      var banner = StatusBanner(
        kind: .uncertain, title: "Delivery uncertain", detail: message,
        identifier: "composer-uncertain")
      if let acknowledge {
        let button = ContentAction("Allow another send", in: context, action: acknowledge)
        button.explain("You checked the conversation and the composer can send again.")
        banner.actions.append(button.named("composer-acknowledge-uncertain"))
      }
      return banner.makeView(in: context)
    case .failed(let message):
      return ErrorBanner(
        message: message, title: "Message not sent", dismiss: dismiss, retry: restore,
        dismissTitle: restore == nil ? "Dismiss" : "Discard message",
        retryTitle: "Restore message", identifier: "composer-delivery-error"
      ).makeView(in: context)
    }
  }
}

/// A photo the system picker returned, which the app reads on demand.
protocol PickedPhoto {
  var supportedContentTypes: [UTType] { get }
  func loadData() async throws -> Data?
}

/// The composer's file importer and photo picker. What they return, read or not, goes to `loaded`.
struct ComposerAttachmentPickers {
  @NativeValue var isImporting: Bool
  @NativeValue var isPickingPhotos: Bool
  let loaded: @MainActor (AttachmentLoading.Result) -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    ObservedContent {
      guard isImporting || isPickingPhotos else { return nil }
      let files = isImporting
      return ComposerAttachmentPickerPresenter(
        kind: files ? .files : .photos, files: filesPicked, photos: photosPicked
      ) {
        if files { isImporting = false } else { isPickingPhotos = false }
      }.makeView(in: context)
    }
  }

  func filesPicked(_ result: Result<[URL], any Error>) {
    switch result {
    case .success(let urls):
      loaded(AttachmentLoading.Result(inputs: urls.map { .file(url: $0) }))
    case .failure(let error):
      let message = "Could not open the files: \(error.localizedDescription)"
      loaded(AttachmentLoading.Result(failures: [message]))
    }
  }

  private func photosPicked(_ items: [any PickedPhoto]) {
    guard !items.isEmpty else { return }
    Task { loaded(await AttachmentLoading.photos(items)) }
  }
}

/// Loads picked photos and pasted items into attachment inputs, collecting every failure.
enum AttachmentLoading {
  struct Result {
    var inputs: [ComposerAttachmentInput] = []
    var failures: [String] = []
  }

  static func photos(_ items: [any PickedPhoto]) async -> Result {
    var result = Result()
    for (offset, item) in items.enumerated() {
      let type = item.supportedContentTypes.first ?? .image
      do {
        guard let data = try await item.loadData() else {
          result.failures.append("Photo \(offset + 1) has no data this app can read.")
          continue
        }
        let name = "Photo \(offset + 1).\(type.preferredFilenameExtension ?? "dat")"
        result.inputs.append(.data(data, suggestedName: name, contentType: type))
      } catch {
        result.failures.append("Photo \(offset + 1): \(error.localizedDescription)")
      }
    }
    return result
  }

  /// Why a paste attached nothing: the composer takes no attachments now.
  static func unavailable(_ reason: String?) -> String {
    ["This conversation can't take attachments right now.", reason]
      .compactMap { $0 }.joined(separator: " ")
  }

  static func providers(_ providers: [NSItemProvider]) async -> Result {
    var result = Result()
    for (offset, provider) in providers.enumerated() {
      do {
        result.inputs.append(try await ItemProviderLoader.load(provider, index: offset))
      } catch {
        result.failures.append(error.localizedDescription)
      }
    }
    return result
  }
}
