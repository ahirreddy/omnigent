#if os(iOS)
  import SwiftUI
  import UIKit

  struct TouchComposerTextEditor: UIViewRepresentable {
    @Binding var text: String
    let source: ComposerTokenSource
    let style: ComposerDraftStyle
    let placeholder: String
    let minLines: Int
    let maxLines: Int
    @Binding var focus: Bool
    let shortcut: (KeyEquivalent, EventModifiers, Bool, UndoManager?) -> KeyPress.Result
    @Environment(\.controlAccent) private var accent

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> Input {
      let input = Input()
      input.backgroundColor = .clear
      input.textContainerInset = UIEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
      input.textContainer.lineFragmentPadding = ComposerDraftStyle.horizontalPadding
      input.allowsEditingTextAttributes = false
      input.accessibilityIdentifier = "composer-input"
      input.accessibilityLabel = String(localized: "Message")
      input.installPlaceholder()
      input.delegate = context.coordinator
      input.owner = context.coordinator
      return input
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView input: Input, context: Context)
      -> CGSize?
    {
      let draft = input.composing ? input.text ?? text : text
      let size = input.measurement.size(
        of: draft, proposedWidth: proposal.width, style: style, minLines: minLines,
        maxLines: maxLines)
      return CGSize(
        width: size.width,
        height: size.height + input.textContainerInset.top + input.textContainerInset.bottom)
    }

    func updateUIView(_ input: Input, context: Context) {
      context.coordinator.parent = self
      context.coordinator.update(input, enabled: context.environment.isEnabled)
    }

    static func dismantleUIView(_ input: Input, coordinator: Coordinator) {
      input.delegate = nil
      input.owner = nil
    }

    final class Coordinator: NSObject, UITextViewDelegate {
      var parent: TouchComposerTextEditor
      private var lastModel: String?
      private var updating = false
      private var focusScheduled = false
      private var lastStyle: ComposerDraftStyle?
      private var lastSource: ComposerTokenSource?
      private var lastAccent: Color?
      private var styledText: String?
      private var hadTokens = false

      init(_ parent: TouchComposerTextEditor) { self.parent = parent }

      func update(_ input: Input, enabled: Bool) {
        if input.isEditable != enabled { input.isEditable = enabled }
        syncDraft(input)
        applyStyle(input)
        input.setPlaceholder(parent.placeholder, style: parent.style)
        syncFocus(input)
      }

      private func syncDraft(_ input: Input) {
        let draft = parent.text
        guard !input.composing, draft != lastModel else { return }
        lastModel = draft
        guard input.text != draft else { return }
        updating = true
        input.text = draft
        input.selectedRange = NSRange(location: draft.utf16.count, length: 0)
        input.undoManager?.removeAllActions()
        input.invalidateIntrinsicContentSize()
        lastStyle = nil
        styledText = nil
        updating = false
      }

      func textViewDidChange(_ textView: UITextView) {
        guard let input = textView as? Input else { return }
        input.updatePlaceholderVisibility()
        guard !updating, !input.composing else { return }
        if let lastModel, parent.text != lastModel {
          // A send, recall or completion changed the model during composition.
          syncDraft(input)
          applyStyle(input)
          return
        }
        let draft = input.text ?? ""
        if draft != parent.text {
          lastModel = draft
          parent.text = draft
          input.invalidateIntrinsicContentSize()
        }
        applyStyle(input)
      }

      func textViewDidBeginEditing(_ textView: UITextView) {
        if !parent.focus { parent.focus = true }
      }

      func textViewDidEndEditing(_ textView: UITextView) {
        if parent.focus { parent.focus = false }
      }

      func syncFocus(_ input: Input) {
        guard !focusScheduled, input.isFirstResponder != parent.focus else { return }
        focusScheduled = true
        MainRunLoop.perform { [weak self, weak input] in
          MainActor.assumeIsolated {
            guard let self else { return }
            self.focusScheduled = false
            guard let input, input.owner === self, input.window != nil else { return }
            if self.parent.focus, input.isEditable {
              input.becomeFirstResponder()
            } else if input.isFirstResponder {
              input.resignFirstResponder()
            }
          }
        }
      }

      private func applyStyle(_ input: Input) {
        guard !input.composing, !updating else { return }
        let draft = input.text ?? ""
        let style = parent.style
        let typographyChanged = lastStyle != style
        let styleChanged =
          typographyChanged || lastSource != parent.source || lastAccent != parent.accent
        guard styleChanged || styledText != draft else { return }
        updating = true
        defer { updating = false }
        let base = style.cli?.text.platformColor ?? UIColor.label
        if typographyChanged {
          let font = style.nativeFont
          let paragraph = NSMutableParagraphStyle()
          paragraph.lineSpacing = style.leading
          input.font = font
          input.textColor = base
          let attributes: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: base, .paragraphStyle: paragraph,
          ]
          let storage = input.textStorage
          storage.addAttributes(attributes, range: NSRange(location: 0, length: storage.length))
          input.typingAttributes = attributes
        }
        let tokens = ComposerTokens(draft: draft, source: parent.source).tokens
        if hadTokens || !tokens.isEmpty || styleChanged {
          ComposerTextTint.apply(
            tokens, to: input.textStorage, accent: UIColor(parent.accent), base: base)
        }
        hadTokens = !tokens.isEmpty
        lastSource = parent.source
        lastAccent = parent.accent
        lastStyle = style
        styledText = draft
      }
    }
  }
#endif
