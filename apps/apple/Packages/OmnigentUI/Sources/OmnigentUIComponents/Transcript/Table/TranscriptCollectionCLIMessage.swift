#if os(iOS)
  import SwiftUI
  import UIKit

  /// A settled CLI message in the collection. TextKit keeps its formatted text selectable.
  final class TranscriptCollectionCLIMessage: UIView, TranscriptCollectionFlashRow,
    TranscriptCollectionMessageActions, UITextViewDelegate, UIContextMenuInteractionDelegate
  {
    let style: TranscriptCollectionTextStyle
    let textView = MessageTextSelectionView(usingTextLayoutManager: true)
    let band = UIView()
    let marker = UILabel()
    var rowView: UIView { self }
    private(set) var kind: TranscriptTableCellKind?
    private(set) var shown: TranscriptTableShown?
    private(set) var actionRow: Row?
    private var document: CLITextDocument?
    var selectionDocument: NSAttributedString? { document?.text.text }
    private var styleSerial = -1
    private var height: CGFloat = 0
    var flashView: UIView?
    var flashingRowID: String?
    var flashFading: Task<Void, Never>?
    var flashFrame: CGRect { band.frame }

    init(style: TranscriptCollectionTextStyle) {
      self.style = style
      super.init(frame: .zero)
      accessibilityContainerType = .semanticGroup
      band.isUserInteractionEnabled = false
      marker.isAccessibilityElement = false
      textView.isEditable = false
      textView.isSelectable = true
      textView.isScrollEnabled = false
      textView.backgroundColor = .clear
      textView.textContainer.lineFragmentPadding = 0
      textView.linkTextAttributes = [:]
      textView.delegate = self
      addSubview(band)
      addSubview(marker)
      addSubview(textView)
      addInteraction(UIContextMenuInteraction(delegate: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      let next = TranscriptTableShown(id: row.id, version: version, width: width)
      guard next != shown || style.serial != styleSerial else { return }
      guard let cli = style.cli, let block = style.cliMessage(row, version: version),
        let message = block.message, let layout = style.cliLayout(for: block, width: width)
      else { return }
      let column = layout.column
      let nextDocument = layout.document
      let sameText = shown?.id == row.id && actionRow?.text == message.text
      let selection = textView.selectedRange
      if !sameText { endMessageSelection() }
      if document !== nextDocument {
        textView.attributedText = nextDocument.text.text
        if sameText, selection.length > 0, NSMaxRange(selection) <= textView.textStorage.length {
          textView.selectedRange = selection
        }
        document = nextDocument
      }
      shown = next
      styleSerial = style.serial
      kind = .cliText(row.kind)
      actionRow = message
      accessibilityIdentifier = "message-\(row.id)"
      textView.accessibilityIdentifier = "message-text-\(row.id)"
      let prompt = block.kind == .prompt
      accessibilityLabel =
        prompt
        ? (block.decoration.showsAvatar ? "\(message.author ?? "Someone") said" : "You said") : nil
      textView.accessibilityCustomActions = messageAccessibilityActions()
      let top = layout.verticalPadding
      let textX = cli.rtl ? width - column.leading - column.width : column.leading
      textView.textContainerInset = UIEdgeInsets(
        top: nextDocument.text.topInset, left: 0, bottom: 0, right: 0)
      textView.frame = CGRect(x: textX, y: top, width: column.width, height: nextDocument.height)
      let markerWidth = cli.text.metrics.character * CGFloat(CLIMetrics.markerColumns)
      let symbol = prompt ? "\u{203A}" : CLIBullet.glyph
      let color = prompt ? cli.text.palette.prompt : cli.text.palette.bullet
      marker.attributedText = CLITextBuilder.glyphs(symbol, lines: 1, color: color, style: cli.text)
      marker.textAlignment = cli.rtl ? .right : .left
      marker.frame = CGRect(
        x: cli.rtl ? textView.frame.maxX : textX - markerWidth,
        y: top, width: markerWidth, height: cli.text.metrics.lineHeight)
      band.backgroundColor = prompt ? cli.text.palette.band.platformColor : .clear
      band.frame = CGRect(x: 0, y: 0, width: width, height: nextDocument.height + 2 * top)
      height = layout.height
      if flashingRowID != nil { flashView?.frame = flashFrame }
      showFlash(style.environment.values?.transcriptFocus?.flashedRowID)
      if let flashView { insertSubview(flashView, aboveSubview: band) }
    }

    func idealHeight(at width: CGFloat) -> CGFloat { height }

    func endMessageSelection() {
      textView.selectedRange = NSRange(location: 0, length: 0)
      if textView.isFirstResponder { textView.resignFirstResponder() }
    }

    func didLeaveScreen() {
      endFlash()
      endMessageSelection()
    }

    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction,
      configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
      guard actionRow != nil, !textView.frame.contains(location) else { return nil }
      return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
        UIMenu(children: self?.messageMenu() ?? [])
      }
    }

    func textView(
      _ textView: UITextView, primaryActionFor textItem: UITextItem,
      defaultAction: UIAction
    ) -> UIAction? {
      guard case .link(let url) = textItem.content else { return defaultAction }
      return UIAction { [weak self] _ in self?.openLink(url) }
    }

    func textView(
      _ textView: UITextView, editMenuForTextIn range: NSRange,
      suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
      guard let selectionDocument, range.length > 0 else { return nil }
      let selected = selectionDocument.messageCopyText(in: range)
      let custom = selectionMenu(for: selected, range: range)
      guard !custom.isEmpty else { return nil }
      return UIMenu(
        children: Array(suggestedActions.prefix(1)) + [
          UIMenu(options: .displayInline, children: custom)
        ] + suggestedActions.dropFirst())
    }
  }
#endif
