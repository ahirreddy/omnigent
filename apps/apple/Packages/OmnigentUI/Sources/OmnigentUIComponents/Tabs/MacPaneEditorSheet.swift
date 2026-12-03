#if os(macOS)
  import AppKit
  import SwiftUI

  /// Presents the workspace editor on the initiating workspace window.
  struct MacPaneEditorSheet: View {
    let source: PaneArrangerButton
    let dismissed: () -> Void

    var body: some View {
      MacAttachedPanel<Panel> { dismiss in
        let panel = Panel()
        panel.editor.dismiss = dismiss
        return panel
      } update: { panel, environment in
        panel.editor.show(source, in: environment)
      } dismissed: {
        dismissed()
      }
    }

    final class Panel: NSPanel {
      let editor = MacPaneEditorContent()

      init() {
        super.init(
          contentRect: CGRect(x: 0, y: 0, width: 530, height: 445),
          styleMask: [.titled], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isRestorable = false
        contentView = editor
        defaultButtonCell = editor.done.cell as? NSButtonCell
        initialFirstResponder = editor.done
        setAccessibilityIdentifier("arrange-panes-sheet")
      }

      override func cancelOperation(_ sender: Any?) { sheetParent?.endSheet(self) }
    }
  }
#endif
