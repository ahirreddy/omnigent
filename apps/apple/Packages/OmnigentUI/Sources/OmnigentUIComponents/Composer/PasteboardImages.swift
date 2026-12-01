import Foundation
import SwiftUI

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
  }

  /// Turns ⌘V into `paste` while `isActive` (the composer's editor has focus in this window) and
  /// the pasteboard holds an image (``PasteboardImages/shouldAttach(_:)``).
  struct ImagePasteWatcher: NSViewRepresentable {
    let isActive: Bool
    let references: ComposerPasteReferences
    let owner: ObjectIdentifier?
    let paste: @MainActor ([NSItemProvider]) -> Void
    let pasteText: @MainActor (String) -> Bool

    func makeNSView(context: Context) -> WatcherView { WatcherView() }

    func updateNSView(_ view: WatcherView, context: Context) {
      references.host = view
      view.changed = { editor, undoing in references.edited(editor.string, isUndoOrRedo: undoing) }
      view.owner = owner
      view.backspace = references.backspace
      view.isActive = isActive
      view.paste = paste
      view.pasteText = pasteText
    }

    static func dismantleNSView(_ view: WatcherView, coordinator: ()) {
      view.stop()
      view.isActive = false
    }

    final class WatcherView: NSView {
      var owner: ObjectIdentifier?
      var backspace: (() -> Bool)?
      var changed: ((NSTextView, Bool) -> Void)?
      var isActive = false
      var paste: (@MainActor ([NSItemProvider]) -> Void)?
      var pasteText: (@MainActor (String) -> Bool)?
      private var monitor: Any?

      override func hitTest(_ point: NSPoint) -> NSView? { nil }

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stop()
        // AppKit declares `window` unowned(unsafe); it is only compared here, never retained.
        guard unsafe window != nil else { return }
        NotificationCenter.default.addObserver(
          self, selector: #selector(textChanged(_:)), name: NSText.didChangeNotification,
          object: nil)
        for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
          NotificationCenter.default.addObserver(
            self, selector: #selector(undoCompleted(_:)), name: name, object: nil)
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
          guard let self, unsafe event.window === self.window, self.handle(event) else {
            return event
          }
          return nil
        }
      }

      @objc private func textChanged(_ note: Notification) {
        guard isActive, let editor = note.object as? NSTextView,
          unsafe window?.firstResponder === editor
        else { return }
        changed?(
          editor, editor.undoManager?.isUndoing == true || editor.undoManager?.isRedoing == true)
      }

      @objc private func undoCompleted(_ note: Notification) {
        guard isActive, let editor = unsafe window?.firstResponder as? NSTextView,
          let manager = note.object as? UndoManager, manager === editor.undoManager
        else { return }
        changed?(editor, true)
      }

      func stop() {
        for name in [
          NSText.didChangeNotification, .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange,
        ] {
          NotificationCenter.default.removeObserver(self, name: name, object: nil)
        }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
      }

      private func handle(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if isActive, event.keyCode == 51, modifiers.isEmpty { return backspace?() == true }
        guard modifiers == .command,
          event.charactersIgnoringModifiers?.lowercased() == "v"
        else { return false }
        // A native text view receives text through its Paste action after this key event.
        let handlesText = unsafe window?.firstResponder is MacComposerTextEditor.Input
        return handlePaste(from: .general, includeText: !handlesText)
      }

      func handlePaste(from pasteboard: NSPasteboard, includeText: Bool = true) -> Bool {
        guard isActive, let paste else { return false }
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
        if PasteboardImages.shouldAttach(pasteboard) {
          paste(PasteboardImages.providers(pasteboard))
          return true
        }
        guard includeText, let text = pasteboard.string(forType: .string) else { return false }
        return pasteText?(text) == true
      }
    }
  }
#endif

extension View {
  /// On the Mac, ⌘V with an image on the pasteboard attaches it while `isActive` (the plain-text
  /// editor cannot paste images); elsewhere the Add menu's Paste does.
  func imagePaste(
    isActive: Bool, state: ComposerViewState, actions: ComposerActions,
    references: ComposerPasteReferences,
    paste: @escaping @MainActor ([NSItemProvider]) -> Void
  ) -> some View {
    #if os(macOS)
      background {
        ImagePasteWatcher(
          isActive: isActive, references: references, owner: actions.extras.pasteTarget?.owner,
          paste: paste
        ) { text in
          guard state.acceptsAttachments,
            let file = PastedTextAttachment(
              text, names: actions.extras.pasteTarget == nil ? state.attachments.map(\.title) : [])
          else { return false }
          if let target = actions.extras.pasteTarget {
            return references.stage(
              [.data(file.data, suggestedName: file.filename, contentType: .plainText)],
              at: references.caret(), target: target, state: state, largeText: true
            ).isEmpty
          }
          return actions.extras.stagePastedText?(file.filename, file.data) == true
        }
      }
      .onChange(of: state.attachments.map(\.id)) { _, ids in references.retainFiles(ids) }
      .onChange(of: actions.extras.pasteTarget?.owner) { references.reset() }
      .onDisappear { references.reset() }
    #else
      self
    #endif
  }
}
