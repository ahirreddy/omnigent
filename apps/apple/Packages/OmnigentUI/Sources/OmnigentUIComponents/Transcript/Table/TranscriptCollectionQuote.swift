import OmnigentPlatform

#if os(iOS)
  import UIKit

  struct TranscriptQuoteAnchor {
    let text: String
    let selection: NSRange

    init(document: NSAttributedString, range: NSRange) {
      let prefix = document.messageCopyText(in: NSRange(location: 0, length: range.location))
      let picked = document.messageCopyText(in: range)
      text = document.messageCopyText(in: NSRange(location: 0, length: document.length))
      selection = NSRange(location: prefix.utf16.count, length: picked.utf16.count)
    }
  }

  struct SelectTranscriptMessages: Equatable {
    weak var controller: TranscriptCollectionController?
    let session: String

    func callAsFunction(_ rowID: String, _ anchor: TranscriptQuoteAnchor?) {
      guard let controller, controller.sessionID == session else { return }
      controller.selectAcrossMessages(rowID, selection: anchor)
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
      lhs.controller === rhs.controller && lhs.session == rhs.session
    }
  }

  extension NativeViewContext {
    var selectAcrossMessages: SelectTranscriptMessages? {
      get { self[SelectAcrossMessagesOption.self] }
      set { self[SelectAcrossMessagesOption.self] = newValue }
    }

    private enum SelectAcrossMessagesOption: NativeContextKey {
      static let defaultValue: SelectTranscriptMessages? = nil
    }
  }

  extension TranscriptCollectionController {
    func quoteEnvironment(_ original: NativeViewContext, session: String?, isCLI: Bool)
      -> NativeViewContext
    {
      var values = original
      values.selectAcrossMessages =
        isCLI ? nil : session.map { SelectTranscriptMessages(controller: self, session: $0) }
      return values
    }

    func selectAcrossMessages(_ rowID: String, selection: TranscriptQuoteAnchor?) {
      guard let index = model.index(of: rowID), let sessionID, quoteSheet == nil,
        collectionView.window != nil
      else { return }
      let start =
        selection.map { TranscriptQuotePicker.Message(id: rowID, text: $0.text) }
        ?? quoteMessage(at: index)
      guard let start else { return }
      let picker = TranscriptQuotePicker(start: start, selection: selection?.selection)
      picker.neighbor = { [weak self] id, earlier in
        guard let self, self.sessionID == sessionID, var index = self.model.index(of: id) else {
          return nil
        }
        let step = earlier ? -1 : 1
        index += step
        while self.model.rows.indices.contains(index) {
          if let row = self.quoteMessage(at: index) { return row }
          index += step
        }
        return nil
      }
      if actions.replyWithSelection != nil {
        picker.reply = { [weak self] in
          guard let self, self.sessionID == sessionID else { return }
          self.actions.replyWithSelection?($0)
        }
      }
      if actions.askInSideChat != nil {
        picker.ask = { [weak self] in
          guard let self, self.sessionID == sessionID else { return }
          self.actions.askInSideChat?($0)
        }
      }
      let navigation = UINavigationController(rootViewController: picker)
      navigation.setToolbarHidden(false, animated: false)
      quoteSheet = navigation
      collectionView.presentFromFront(navigation)
    }

    /// The text the message presents, with folded prompts, list markers and code chrome handled as in Copy.
    private func quoteMessage(at index: Int) -> TranscriptQuotePicker.Message? {
      let row = model.rows[index]
      guard let palette = textStyle.palette,
        let message = TranscriptTableTextMessage.make(
          row, ramp: textStyle.ramp, commands: textStyle.promptCommands)
      else { return nil }
      let parts = message.entries.compactMap { entry -> String? in
        switch entry {
        case .accessory(.collapsedOrigin(_, let preview)): return preview
        case .piece(let piece):
          switch piece.content {
          case .text(let blocks):
            var builder = MessageTextBuilder(palette: palette)
            let text = builder.document(blocks).text
            return text.messageCopyText(in: NSRange(location: 0, length: text.length))
          case .block(.table(let table)): return String(MarkdownTableText.tsv(table).dropLast())
          case .block: return nil
          }
        default: return nil
        }
      }
      let text = parts.filter { !$0.isEmpty }.joined(separator: "\n")
      return text.isEmpty ? nil : TranscriptQuotePicker.Message(id: row.id, text: text)
    }

    func dismissQuote() {
      quoteSheet?.dismiss(animated: false)
      quoteSheet = nil
    }
  }
#endif
