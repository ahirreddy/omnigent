import Foundation

#if os(macOS)
  import AppKit
  import UniformTypeIdentifiers

  /// Images on a Mac pasteboard, for ⌘V in the composer: its editor is plain text and cannot
  /// paste an image, so the composer attaches one instead.
  enum PasteboardImages {
    /// Whether ⌘V should attach rather than paste text: some item holds an image, and any text
    /// is no more than a link (Safari copies an image with its address).
    static func shouldAttach(_ pasteboard: NSPasteboard) -> Bool {
      let items = pasteboard.pasteboardItems ?? []
      guard items.contains(where: { !imageTypes($0).isEmpty }) else { return false }
      let text = pasteboard.string(forType: .string)?.trimmingCharacters(
        in: .whitespacesAndNewlines)
      guard let text, !text.isEmpty else { return true }
      return URL(string: text)?.scheme != nil && !text.contains(where: \.isWhitespace)
    }

    /// One provider per item holding an image, offering its image representations as read now.
    /// One another app promised but did not give fails to load, naming its format.
    static func providers(_ pasteboard: NSPasteboard) -> [NSItemProvider] {
      (pasteboard.pasteboardItems ?? []).compactMap { item in
        let types = imageTypes(item)
        guard !types.isEmpty else { return nil }
        let provider = NSItemProvider()
        for (pasteboardType, type) in types {
          let data = item.data(forType: pasteboardType)
          provider.registerDataRepresentation(for: type, visibility: .all) { completion in
            if let data {
              completion(data, nil)
            } else {
              completion(nil, MissingRepresentation(format: type.identifier))
            }
            return nil
          }
        }
        return provider
      }
    }

    struct MissingRepresentation: LocalizedError {
      let format: String
      var errorDescription: String? { "the pasteboard did not give its \(format) data" }
    }

    private static func imageTypes(
      _ item: NSPasteboardItem
    ) -> [(NSPasteboard.PasteboardType, UTType)] {
      item.types.compactMap { pasteboardType in
        guard let type = UTType(pasteboardType.rawValue), type.conforms(to: .image) else {
          return nil
        }
        return (pasteboardType, type)
      }
    }

    static func handlePaste(
      from pasteboard: NSPasteboard, paste: ([NSItemProvider]) -> Void, pasteText: (String) -> Bool
    ) -> Bool {
      let files = (pasteboard.pasteboardItems ?? []).compactMap { item -> NSItemProvider? in
        guard let value = item.string(forType: .fileURL), let url = URL(string: value),
          url.isFileURL
        else { return nil }
        let provider = NSItemProvider()
        provider.registerDataRepresentation(for: .fileURL, visibility: .all) { completion in
          completion(url.dataRepresentation, nil)
          return nil
        }
        return provider
      }
      if !files.isEmpty {
        paste(files)
        return true
      }
      if Self.shouldAttach(pasteboard) {
        paste(Self.providers(pasteboard))
        return true
      }

      guard let text = pasteboard.string(forType: .string) else { return false }
      return pasteText(text)
    }
  }

  extension ComposerDraftInput {
    func paste(from pasteboard: NSPasteboard) -> Bool {
      PasteboardImages.handlePaste(from: pasteboard, paste: pasteProviders) { text in
        guard state.acceptsAttachments,
          let file = PastedTextAttachment(
            text, names: actions.extras.pasteTarget == nil ? state.attachments.map(\.title) : [])
        else { return false }
        if let target = actions.extras.pasteTarget {
          return pasted.stage(
            [.data(file.data, suggestedName: file.filename, contentType: .plainText)],
            at: pasted.caret(), target: target, state: state, largeText: true
          ).isEmpty
        }
        return actions.extras.stagePastedText?(file.filename, file.data) == true

      }
    }
  }
#endif
