#if os(macOS)
  import AppKit
  import SwiftUI

  /// Presents the workspace editor on the initiating workspace window.
  struct MacPaneEditorSheet: NSViewRepresentable {
    let source: PaneArrangerButton
    let dismissed: () -> Void

    func makeNSView(context: Context) -> Anchor {
      let view = Anchor()
      view.setAccessibilityElement(false)
      return view
    }

    func updateNSView(_ view: Anchor, context: Context) {
      view.show(self, in: context.environment)
    }

    static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.stop() }

    final class Anchor: NSView {
      private var request: MacPaneEditorSheet?
      private var environment = EnvironmentValues()
      private var scheduled = false
      private var panel: Panel?
      private var afterDismiss: (() -> Void)?

      override func hitTest(_ point: CGPoint) -> NSView? { nil }

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        schedule()
      }

      fileprivate func show(_ request: MacPaneEditorSheet, in environment: EnvironmentValues) {
        self.request = request
        self.environment = environment
        if let panel {
          panel.editor.show(request.source, in: environment)
        } else {
          schedule()
        }
      }

      private func schedule() {
        guard request != nil, panel == nil, !scheduled, unsafe window != nil else { return }
        scheduled = true
        MainRunLoop.perform { [weak self] in MainActor.assumeIsolated { self?.present() } }
      }

      private func present() {
        scheduled = false
        guard let request, panel == nil, let owner = unsafe window else { return }
        let panel = Panel()
        self.panel = panel
        panel.editor.dismiss = { [weak self] action in
          self?.afterDismiss = action
          if let sheet = self?.panel { sheet.sheetParent?.endSheet(sheet) }
        }
        panel.editor.show(request.source, in: environment)
        owner.beginSheet(panel) { [weak self, weak panel] _ in
          guard let self, let panel, self.panel === panel else { return }
          let action = afterDismiss
          afterDismiss = nil
          self.panel = nil
          self.request?.dismissed()
          self.request = nil
          action?()
        }
      }

      fileprivate func stop() {
        request = nil
        afterDismiss = nil
        if let panel {
          self.panel = nil
          panel.sheetParent?.endSheet(panel)
        }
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
