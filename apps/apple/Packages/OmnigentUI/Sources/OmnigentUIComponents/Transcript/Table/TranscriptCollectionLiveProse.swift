#if os(iOS)
  import SwiftUI
  import UIKit

  extension TranscriptTableTextMessage {
    var usesProseEditor: Bool { role == .answer && (row.isStreaming || decoration.showsActions) }

    /// UITextView draws prose directly. The rich renderer owns blocks with additional controls or layers.
    var supportsProseEditor: Bool {
      guard role == .answer, split.cited.isEmpty, entries.count == (row.isStreaming ? 2 : 1),
        runs.count == 1, let run = runs.first, run.inlineMath.isEmpty
      else { return false }
      func draws(_ block: MarkdownBlock) -> Bool {
        switch block {
        case .paragraph, .heading: true
        case .list(_, _, let items):
          items.allSatisfy { $0.task == .none && $0.blocks.allSatisfy(draws) }
        default: false
        }
      }
      return run.blocks.allSatisfy(draws)
    }
  }

  /// The mutable TextKit surface for a live answer and its final action row.
  final class TranscriptCollectionLiveProse: UIView, UITextViewDelegate {
    let textView = MessageTextSelectionView(usingTextLayoutManager: true)
    private weak var owner: TranscriptCollectionTextView?
    private var document: MessageTextDocument?
    private var actionFooter: (any UIView & UIContentView)?
    private var responding: TranscriptRespondingView?

    init(owner: TranscriptCollectionTextView) {
      self.owner = owner
      super.init(frame: .zero)
      textView.isEditable = false
      textView.isSelectable = true
      textView.isScrollEnabled = false
      textView.backgroundColor = .clear
      textView.textContainer.lineFragmentPadding = 0
      textView.linkTextAttributes = [:]
      textView.delegate = self
      addSubview(textView)
    }

    required init?(coder: NSCoder) { nil }

    func show(
      _ message: TranscriptTableTextMessage, document next: MessageTextDocument, width: CGFloat,
      sameAnswer: Bool, appends: Bool
    ) {
      guard let owner else { return }
      if !sameAnswer { endSelecting() }
      if document !== next {
        let selected = textView.selectedRange
        let storage = textView.textStorage
        let start =
          appends
          ? document.map {
            MessageTextDocument.unchangedPrefix(of: $0, and: next, upTo: storage.length)
          } ?? 0 : 0
        let tail = NSRange(location: start, length: next.text.length - start)
        storage.replaceCharacters(
          in: NSRange(location: start, length: storage.length - start),
          with: next.text.attributedSubstring(from: tail))
        if sameAnswer, selected.location != NSNotFound, selected.length > 0 {
          let start = min(selected.location, storage.length)
          textView.selectedRange = NSRange(
            location: start, length: min(selected.length, storage.length - start))
        }
        document = next
      }
      let insets = UIEdgeInsets(top: next.topInset, left: 0, bottom: 0, right: 0)
      if insets != textView.textContainerInset { textView.textContainerInset = insets }
      textView.accessibilityIdentifier = "message-text-\(message.row.id)"
      textView.accessibilityCustomActions = owner.messageAccessibilityActions()
      let textHeight = ceil(
        textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
      textView.frame = CGRect(x: 0, y: 0, width: width, height: textHeight)
      layoutFooter(message, style: owner.style, width: width, textHeight: textHeight)
    }

    private func layoutFooter(
      _ message: TranscriptTableTextMessage, style: TranscriptCollectionTextStyle, width: CGFloat,
      textHeight: CGFloat
    ) {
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
        status.show(width: width)
        footer = status
        height = status.lineHeight
      } else {
        responding?.removeFromSuperview()
        responding = nil
        height = setActionFooter(message, width: width, environment: style.environment)
        footer = actionFooter
      }
      let footerY = textHeight + (height > 0 ? Theme.Spacing.small : 0)
      footer?.frame = CGRect(x: 0, y: footerY, width: width, height: height)
      frame.size = CGSize(width: width, height: footerY + height)
    }

    func endSelecting() {
      textView.selectedRange = NSRange(location: 0, length: 0)
      if textView.isFirstResponder { textView.resignFirstResponder() }
    }

    private func setActionFooter(
      _ message: TranscriptTableTextMessage, width: CGFloat,
      environment: TranscriptTableEnvironment
    ) -> CGFloat {
      guard message.decoration.showsActions || message.decoration.workedFor != nil else {
        actionFooter?.removeFromSuperview()
        actionFooter = nil
        return 0
      }
      let configuration = UIHostingConfiguration {
        TranscriptCollectionAnswerFooter(message: message)
          .frame(width: width, alignment: .leading)
          .fixedSize(horizontal: false, vertical: true)
          .transformEnvironment(\.self) { values in
            if let current = environment.values { values = current }
          }
      }.margins(.all, 0).minSize(width: 0, height: 0)
      let content: any UIView & UIContentView
      if let actionFooter {
        content = actionFooter
        content.configuration = configuration
      } else {
        content = configuration.makeContentView()
        content.backgroundColor = .clear
        actionFooter = content
        addSubview(content)
      }
      return ceil(
        content.systemLayoutSizeFitting(
          CGSize(width: width, height: 0), withHorizontalFittingPriority: .required,
          verticalFittingPriority: .fittingSizeLevel
        ).height)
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

  private struct TranscriptCollectionAnswerFooter: View {
    let message: TranscriptTableTextMessage
    @Environment(\.conversationActions) private var actions
    @FocusState private var focused: Bool

    var body: some View {
      AssistantMessageFooter(
        row: message.row, decoration: message.decoration, actions: actions, focus: $focused
      )
      .environment(\.messageActionsRevealed, message.decoration.showsActions)
    }
  }
#endif
