import OmnigentPlatform

#if os(iOS)
  import UIKit

  extension TranscriptTableTextMessage {
    var promptToggle: (title: String, collapses: Bool)? {
      guard case .accessory(.promptToggle(let title, let collapses)) = entries.last else {
        return nil
      }
      return (title, collapses)
    }

    var supportsPromptFold: Bool {
      guard promptFold != nil, promptToggle != nil,
        supportsPromptStatus, !decoration.showsActions
      else { return false }
      if entries.count == 2, case .piece(let piece) = entries.first,
        case .text = piece.content
      {
        return true
      }
      return messageAccessory != nil
    }
  }

  extension TranscriptCollectionTextStyle {
    /// Cache both states once. Expanding a prompt must never switch to a collapsed hosted row.
    enum MessageContent {
      case single(TranscriptTableTextMessage)
      indirect case foldable(preview: TranscriptTableTextMessage, full: TranscriptTableTextMessage)
      indirect case adaptiveTable(
        inline: TranscriptTableTextMessage, scrolling: TranscriptTableTextMessage, minimum: CGFloat)

      func selected(in disclosures: TranscriptDisclosures, columnWidth: CGFloat)
        -> TranscriptTableTextMessage
      {
        switch self {
        case .single(let message): message
        case .adaptiveTable(let inline, let scrolling, let minimum):
          minimum > columnWidth + 0.5 ? scrolling : inline
        case .foldable(let preview, let full):
          disclosures.madeChoice(preview.row.id) == true ? full : preview
        }
      }
    }

    func foldablePrompt(_ preview: TranscriptTableTextMessage, row: TranscriptTableRow)
      -> MessageContent?
    {
      guard preview.supportsProseEditor,
        let full = TranscriptTableTextMessage.make(
          row, ramp: ramp, expandsPrompt: true, commands: promptCommands, awaitingPrompts: true),
        full.supportsProseEditor
      else { return nil }
      return .foldable(preview: preview, full: full)
    }

    func promptChanged(_ message: TranscriptTableTextMessage?) -> Bool {
      guard let message, let fold = message.promptFold else { return false }
      return (fold == .expanded) != (disclosures.madeChoice(message.row.id) == true)
    }
  }

  extension TranscriptCollectionTextView {
    /// Long prompts use selectable prose so the text can exceed a single bitmap's height.
    func placeLongPrompt(
      _ message: TranscriptTableTextMessage, editor: TranscriptCollectionLiveProse, width: CGFloat
    ) -> TranscriptCollectionTextFrames {
      let button = promptButton ?? makePromptButton()
      let toggle = message.promptToggle
      let rtl = style.layoutDirection == .rightToLeft
      button.isEnabled = style.environment.unobservedValues?.isEnabled ?? true
      button.accessibilityIdentifier = toggle?.collapses == false ? "user-prompt-show-more" : nil
      button.contentHorizontalAlignment = rtl ? .right : .left
      button.titleLabel?.textAlignment = rtl ? .right : .left
      button.titleLabel?.font = RoutingText.font(style)
      button.setTitle(toggle?.title, for: .normal)
      let textWidth = editor.bounds.width
      let proposal = CGSize(width: textWidth, height: .greatestFiniteMagnitude)
      let height = max(
        Theme.Control.target, ceil(button.titleLabel?.sizeThatFits(proposal).height ?? 0))
      let size = CGSize(
        width: textWidth, height: editor.bounds.height + Theme.Spacing.small + height)
      var frames = style.frames(of: message, runSize: size, width: width)
      frames.run.size = editor.bounds.size
      editor.frame = frames.run
      button.frame = CGRect(
        x: frames.run.minX, y: frames.run.maxY + Theme.Spacing.small,
        width: textWidth, height: height)
      placeBubble(message, frames: frames)
      placeMessageFooter(message, frames: &frames)
      updateAccessibilityOrder()
      return frames
    }

    private func makePromptButton() -> UIButton {
      let button = TouchPrimaryActionButton(type: .system)
      button.titleLabel?.numberOfLines = 0
      button.titleLabel?.lineBreakMode = .byWordWrapping
      button.addAction(
        UIAction { [weak self] _ in
          guard let self, let message, let fold = message.promptFold,
            style.environment.unobservedValues?.isEnabled != false
          else { return }
          style.disclosures.choice(message.row.id).isExpanded = fold == .collapsed
          style.disclosures.changed()
          showAgain()
        }, for: .primaryActionTriggered)
      addSubview(button)
      promptButton = button
      return button
    }

    func clearPromptButton() {
      guard let promptButton else { return }
      promptButton.removeFromSuperview()
      self.promptButton = nil
      accessibilityElements = nil
    }
  }
#endif
