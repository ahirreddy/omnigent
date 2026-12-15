import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension WorkspaceSurface {
  enum SaveChoice { case save, discard, cancel }

  @discardableResult
  func askToSave(
    _ title: String, message: String? = nil,
    answer: @escaping @MainActor (SaveChoice) -> Void
  ) -> Bool {
    #if os(macOS)
      guard let window = unsafe window else { return false }
      let alert = NSAlert()
      alert.messageText = title
      if let message { alert.informativeText = message }
      alert.addButton(withTitle: "Save")
      alert.addButton(withTitle: "Don't Save").hasDestructiveAction = true
      alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
      alert.beginSheetModal(for: window) { response in
        switch response {
        case .alertFirstButtonReturn: answer(.save)
        case .alertSecondButtonReturn: answer(.discard)
        default: answer(.cancel)
        }
      }
    #else
      guard let owner = containingController, owner.presentedViewController == nil else {
        return false
      }
      let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
      alert.addAction(UIAlertAction(title: "Save", style: .default) { _ in answer(.save) })
      alert.addAction(
        UIAlertAction(title: "Don't Save", style: .destructive) { _ in answer(.discard) })
      alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in answer(.cancel) })
      owner.present(alert, animated: WorkspaceTheme.animates)
    #endif
    return true
  }
}

struct WorkspaceSavePrompt {
  let title: String
  let message: String?
  let complete: @MainActor (WorkspaceSurface.SaveChoice) async -> Void

  init(_ request: WorkspaceBrowserModel.DocumentClose, browser: WorkspaceBrowserModel) {
    let count = request.edited.count
    if count > 1 {
      title = "Save changes to \(count) files?"
      message = request.edited.map(\.path).joined(separator: "\n")
    } else {
      let name = request.edited.first.map { WorkspacePaths.name(of: $0.path) } ?? "the file"
      title = "Save changes to \(name)?"
      message = "Your changes will be lost if you don't save them."
    }
    complete = { answer in
      if answer == .cancel {
        browser.pendingClose = nil
      } else {
        await browser.finishClose(request, saving: answer == .save)
      }
    }
  }

  init(_ visit: WorkspaceFileVisit, browser: WorkspaceBrowserModel) {
    title = "Save changes before leaving this file?"
    message = nil
    complete = { answer in
      if answer == .cancel {
        browser.pendingFileVisit = nil
      } else {
        await browser.finishVisit(visit, save: answer == .save)
      }
    }
  }
}
