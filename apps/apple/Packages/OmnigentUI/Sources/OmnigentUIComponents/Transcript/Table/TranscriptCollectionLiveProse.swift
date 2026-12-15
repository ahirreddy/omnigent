#if os(iOS)
  import UIKit

  extension TranscriptTableTextMessage {
    var usesProseEditor: Bool {
      promptFold != nil || row.isStreaming
        || (role == .answer && decoration.showsActions && supportsProseEditor)
    }
    var isPreparing: Bool { row.isStreaming && row.text.isEmpty }

    /// UITextView draws prose directly. The rich renderer owns blocks with additional controls or layers.
    var supportsProseEditor: Bool {
      if isPreparing { return true }
      guard role == .user ? supportsPromptFold : (hasSingleTextBody || messageAccessory != nil),
        split.cited.isEmpty,
        runs.count == 1, let run = runs.first, run.inlineMath.isEmpty
      else { return false }
      return run.blocks.allSatisfy(\.isTranscriptProse)
    }
  }

  extension MessageTextSelectionView {
    func configureForTranscript(delegate: any UITextViewDelegate) {
      isEditable = false
      isSelectable = true
      isScrollEnabled = false
      backgroundColor = .clear
      textContainer.lineFragmentPadding = 0
      linkTextAttributes = [:]
      self.delegate = delegate
    }

    /// Replace the growing tail without moving a selection in the same message.
    func updateTranscript(
      _ next: MessageTextDocument, replacing previous: MessageTextDocument?, appends: Bool
    ) {
      guard previous !== next else { return }
      let selected = selectedRange
      let start =
        appends
        ? previous.map {
          MessageTextDocument.unchangedPrefix(of: $0, and: next, upTo: textStorage.length)
        } ?? 0 : 0
      let tail = NSRange(location: start, length: next.text.length - start)
      textStorage.replaceCharacters(
        in: NSRange(location: start, length: textStorage.length - start),
        with: next.text.attributedSubstring(from: tail))
      if previous != nil, selected.location != NSNotFound, selected.length > 0 {
        let start = min(selected.location, textStorage.length)
        selectedRange = NSRange(
          location: start, length: min(selected.length, textStorage.length - start))
      }
      let insets = UIEdgeInsets(top: next.topInset, left: 0, bottom: 0, right: 0)
      if insets != textContainerInset { textContainerInset = insets }
    }
  }

  /// A selectable TextKit surface for live replies, their final action rows and long prompts.
  final class TranscriptCollectionLiveProse: UIView, UITextViewDelegate {
    let textView = MessageTextSelectionView(usingTextLayoutManager: true)
    private weak var owner: TranscriptCollectionTextView?
    private var document: MessageTextDocument?
    private var actionFooter: TranscriptCollectionAnswerFooter?
    private var responding: TranscriptRespondingView?

    init(owner: TranscriptCollectionTextView) {
      self.owner = owner
      super.init(frame: .zero)
      textView.configureForTranscript(delegate: self)
      addSubview(textView)
    }

    required init?(coder: NSCoder) { nil }

    func show(
      _ message: TranscriptTableTextMessage, document next: MessageTextDocument?, width: CGFloat,
      sameAnswer: Bool, appends: Bool
    ) {
      guard let owner else { return }
      if !sameAnswer { endSelecting() }
      textView.isHidden = message.isPreparing
      guard let next else {
        endSelecting()
        document = nil
        textView.attributedText = nil
        textView.frame = .zero
        layoutFooter(message, owner: owner, width: width)
        return
      }
      textView.updateTranscript(next, replacing: sameAnswer ? document : nil, appends: appends)
      document = next
      textView.accessibilityIdentifier =
        message.role == .answer ? "message-text-\(message.row.id)" : nil
      textView.accessibilityCustomActions = owner.messageAccessibilityActions()
      let textHeight = ceil(
        textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
      textView.frame = CGRect(x: 0, y: 0, width: width, height: textHeight)
      if message.role == .user {
        responding?.removeFromSuperview()
        responding = nil
        actionFooter?.removeFromSuperview()
        actionFooter = nil
        accessibilityElements = nil
        frame.size = textView.frame.size
      } else {
        layoutFooter(message, owner: owner, width: width)
      }
    }

    private func layoutFooter(
      _ message: TranscriptTableTextMessage, owner: TranscriptCollectionTextView, width: CGFloat
    ) {
      let style = owner.style
      let footer: UIView?
      let height: CGFloat
      if message.row.isStreaming {
        actionFooter?.removeFromSuperview()
        actionFooter = nil
        let status = responding ?? TranscriptRespondingView(style: style)
        if responding == nil {
          responding = status
          addSubview(status)
          status.sizeChanged = { [weak self] in self?.owner?.showAgain() }
        }
        status.show(width: width, preparing: message.isPreparing)
        status.accessibilityCustomActions =
          message.isPreparing ? owner.messageAccessibilityActions() : nil
        footer = status
        height = status.lineHeight
      } else {
        responding?.removeFromSuperview()
        responding = nil
        if message.decoration.showsActions || message.decoration.workedFor != nil {
          let actions = actionFooter ?? TranscriptCollectionAnswerFooter(style: style)
          if actionFooter == nil {
            actionFooter = actions
            addSubview(actions)
            actions.sizeChanged = { [weak self] in self?.owner?.showAgain() }
          }
          height = actions.show(message.row, decoration: message.decoration, width: width)
        } else {
          actionFooter?.removeFromSuperview()
          actionFooter = nil
          height = 0
        }
        footer = actionFooter
      }
      let column = owner.placeProseFiles(message, in: self, column: textView.frame)
      let statusHeight = owner.placeStatus(message, in: self, column: column)
      if owner.fileCards != nil || owner.messageStatus != nil {
        let elements: [UIView?] = [textView, owner.fileCards, owner.messageStatus, footer]
        accessibilityElements = elements.compactMap { $0 }
      } else if accessibilityElements != nil {
        accessibilityElements = nil
      }
      let footerY =
        column.maxY + statusHeight
        + (height > 0 && !message.isPreparing ? Theme.Spacing.small : 0)
      footer?.frame = CGRect(x: 0, y: footerY, width: width, height: height)
      frame.size = CGSize(width: width, height: footerY + height)
    }

    func endSelecting() {
      textView.selectedRange = NSRange(location: 0, length: 0)
      if textView.isFirstResponder { textView.resignFirstResponder() }
    }

    func textView(
      _ textView: UITextView, primaryActionFor textItem: UITextItem,
      defaultAction: UIAction
    ) -> UIAction? {
      guard case .link(let url) = textItem.content else { return defaultAction }
      return UIAction { [weak self] _ in self?.owner?.openLink(url) }
    }

    func textView(
      _ textView: UITextView, editMenuForTextIn range: NSRange,
      suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
      guard let owner, let document, range.length > 0 else { return nil }
      let selected = document.text.messageCopyText(in: range)
      let actions = owner.selectionMenu(for: selected, range: range)
      guard !actions.isEmpty else { return nil }
      return UIMenu(
        children: Array(suggestedActions.prefix(1)) + [
          UIMenu(options: .displayInline, children: actions)
        ] + suggestedActions.dropFirst())
    }
  }
#endif
