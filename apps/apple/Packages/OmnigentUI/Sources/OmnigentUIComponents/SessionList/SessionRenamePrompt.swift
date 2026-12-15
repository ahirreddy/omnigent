public import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension NativeViewContext {
  /// Presents the title editor in the originating window. Return accepts a valid title.
  @discardableResult
  public func sessionRenamePrompt(
    _ renaming: NativeValue<SessionSummary?>, text: NativeValue<String>,
    rename: (@MainActor (SessionSummary, String) -> Void)?
  ) -> Bool {
    guard let session = renaming.value else { return false }
    let finish: @MainActor (Bool) -> Void = { accepted in
      guard renaming.value?.id == session.id else { return }
      renaming.value = nil
      if accepted, let value = Self.sessionTitle(text.value) { rename?(session, value) }
    }
    return showTitleEditor(text, finish: finish)
  }

  #if os(macOS)
    private func showTitleEditor(
      _ text: NativeValue<String>, finish: @escaping @MainActor (Bool) -> Void
    )
      -> Bool
    {
      let title = "Rename Session"
      guard let window = unsafe presentationAnchor?.window, window.attachedSheet == nil else {
        return false
      }
      let alert = NSAlert()
      alert.messageText = title
      let accept = alert.addButton(withTitle: "Rename")
      accept.isEnabled = Self.sessionTitle(text.value) != nil
      alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
      let edit = NativeValue(
        get: { text.value },
        set: { [weak accept] value in
          text.value = value
          accept?.isEnabled = Self.sessionTitle(value) != nil
        })
      let editor = ContentField("Title", text: edit, in: self)
      editor.frame = CGRect(x: 0, y: 0, width: 300, height: editor.intrinsicContentSize.height)
      editor.onSubmit = { [weak accept] in accept?.performClick(nil) }
      alert.accessoryView = editor
      alert.window.initialFirstResponder = editor.field
      alert.beginSheetModal(for: window) { finish($0 == .alertFirstButtonReturn) }
      if window.attachedSheet === alert.window {
        editor.focus()
        editor.field.selectText(nil)
      }
      return true
    }
  #else
    private func showTitleEditor(
      _ text: NativeValue<String>, finish: @escaping @MainActor (Bool) -> Void
    )
      -> Bool
    {
      let title = "Rename Session"
      guard let anchor = presentationAnchor, let window = anchor.window,
        let owner = anchor.containingController ?? window.rootViewController,
        owner.presentedViewController == nil
      else { return false }
      let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
      let accept = UIAlertAction(title: "Rename", style: .default) { _ in finish(true) }
      accept.isEnabled = Self.sessionTitle(text.value) != nil
      alert.addTextField { [weak accept] field in
        field.placeholder = "Title"
        field.text = text.value
        field.addAction(
          UIAction { [weak field, weak accept] _ in
            guard let field, field.markedTextRange == nil else { return }
            text.value = field.text ?? ""
            accept?.isEnabled = Self.sessionTitle(text.value) != nil
          }, for: .editingChanged)
      }
      alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in finish(false) })
      alert.addAction(accept)
      alert.preferredAction = accept
      owner.present(alert, animated: true) { [weak alert] in
        alert?.textFields?.first?.selectAll(nil)
      }
      return true
    }
  #endif

  private static func sessionTitle(_ text: String) -> String? {
    let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return !value.isEmpty && value.count <= SessionDialogs.maxTitleLength ? value : nil
  }
}
