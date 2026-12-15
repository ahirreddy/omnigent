import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The editor retains the text storage, delegate, undo stack, and selection across model updates.
final class CodeEditorPane: WorkspaceSurface {
  private var coordinator: CodeEditorTextView.Coordinator?
  private var language: SyntaxLanguage?
  #if os(macOS)
    private var document: NSScrollView?
  #else
    private var document: UITextView?
  #endif

  func show(_ next: CodeEditorTextView) {
    if coordinator?.editor !== next.editor || coordinator?.markdownBlock !== next.markdownBlock
      || coordinator?.markdownDocument !== next.markdownDocument || language != next.language
    {
      document?.removeFromSuperview()
      language = next.language
      let owner = next.makeCoordinator(scheme: context.colorScheme)
      coordinator = owner
      let view = next.makeEditor(owner)
      document = view
      view.place(in: bounds)
      addSubview(view)
    }
    guard let document, let coordinator else { return }
    next.sync(document, coordinator: coordinator, scheme: context.colorScheme)
  }

  override func placeContents() { document?.place(in: bounds) }
}
