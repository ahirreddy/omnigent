#if os(iOS)
  import Foundation
  import OmnigentCoreFFI
  import OmnigentPlatform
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

  // MARK: - TranscriptCollectionCLIStyle

  struct TranscriptCollectionCLIStyle: Equatable {
    struct Version: Hashable {
      let id: String
      let version: Int
    }

    let text: CLITextStyle
    let rendering: OutputRendering
    let showsVoiceOverActions: Bool
    let rtl: Bool

    init?(_ values: NativeViewContext, bodyScale: CGFloat) {
      let appearance = values.transcriptAppearance
      guard appearance.isCLI else { return nil }
      rendering = appearance.outputRendering
      showsVoiceOverActions = values.accessibilityVoiceOverEnabled
      let accent = values.controlAccent.resolved(in: values).components
      text = CLITextStyle(
        points: CGFloat(appearance.fontSize) * bodyScale,
        scale: max(1, values.displayScale), palette: values.cliPalette,
        promptCommands: values.promptCommands,
        commandTint: SRGB(
          red: Double(accent.red), green: Double(accent.green), blue: Double(accent.blue)))
      rtl = values.layoutDirection == .rightToLeft
    }
  }

  extension TranscriptCollectionTextStyle {
    func cliMessage(_ row: TranscriptTableRow, version: Int) -> TranscriptTableCLIText? {
      guard let cli, !cli.showsVoiceOverActions, case .block(let entry) = row.content,
        case .segment(.item(.message(let message))) = entry.block
      else { return nil }
      let key = TranscriptCollectionCLIStyle.Version(id: row.id, version: version)
      if let cached = cliMessages.cached(key) { return cached }
      let decoration = entry.decorations[message.id] ?? MessageDecoration()
      let block = cli.message(message, decoration: decoration)
      cliMessages.store(block, for: key)
      return block
    }
  }

  /// The same CLI document and insets size an offscreen row and place its visible text.
  struct TranscriptCollectionCLIMessageLayout {
    let column: TranscriptTableCLIColumn
    let document: CLITextDocument
    let verticalPadding: CGFloat

    var height: CGFloat { ceil(document.height + 2 * verticalPadding + CLIMetrics.blockGap) }
  }

  extension TranscriptCollectionTextStyle {
    func cliLayout(for block: TranscriptTableCLIText, width: CGFloat)
      -> TranscriptCollectionCLIMessageLayout?
    {
      guard let cli, let palette, width > 0 else { return nil }
      let column = TranscriptTableCLIColumn(
        rowWidth: width, points: cli.text.points, layoutWidth: layoutWidth,
        maxWidth: maxWidth, scale: cli.text.scale, hasHinge: hasHinge)
      let key = CLITextKey(spec: block.spec, style: cli.text, width: max(1, column.width))
      return TranscriptCollectionCLIMessageLayout(
        column: column, document: CLITextDocuments.shared.document(for: key, palette: palette),
        verticalPadding: block.kind == .prompt ? CLIMetrics.bandPadding : 0)
    }
  }

  extension TranscriptCollectionCLIStyle {
    /// Historical prose with no extra controls or independently scrolling blocks.
    func message(_ row: Row, decoration: MessageDecoration) -> TranscriptTableCLIText? {
      guard !decoration.showsActions,
        let block = TranscriptTableCLIText.settledMessage(
          row, decoration: decoration, rendering: rendering)
      else { return nil }
      switch block.spec {
      case .prompt(let text):
        let runs = UserPrompt.runs(text)
        guard runs.count == 1, let run = runs.first, !run.isQuote, !run.isNote, !run.isQuestion
        else { return nil }
      case .styled(let text):
        guard
          MarkdownCache.shared.blocks(for: text).allSatisfy({ block in
            switch block {
            case .paragraph, .heading: true
            default: false
            }
          })
        else { return nil }
      case .plain, .linkedPlain: break
      case .blocks, .source, .footer, .work, .detail: return nil
      }
      return block
    }
  }

  // MARK: - TranscriptCollectionCLIFooter

  final class TranscriptCollectionCLIFooter: UIView, TranscriptCollectionFlashRow {
    let style: TranscriptCollectionTextStyle
    private let label = UILabel()
    private var styleSerial = -1
    private(set) var shown: TranscriptTableShown?
    var kind: TranscriptTableCellKind? { .native(.cliFooter) }
    var rowView: UIView { self }
    var flashView: UIView?
    var flashingRowID: String?
    var flashFading: Task<Void, Never>?
    var flashFrame: CGRect {
      CGRect(x: 0, y: 0, width: shown?.width ?? 0, height: label.frame.height)
    }

    init(style: TranscriptCollectionTextStyle) {
      self.style = style
      super.init(frame: .zero)
      label.numberOfLines = 0
      addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      guard case .block(let entry) = row.content, case .footer(_, let text) = entry.block,
        let cli = style.cli
      else { return }
      let next = TranscriptTableShown(id: row.id, version: version, width: width)
      guard next != shown || style.serial != styleSerial else { return }
      if next.id != shown?.id || next.version != shown?.version || style.serial != styleSerial {
        label.attributedText = CLITextBuilder.build(.footer(text), style: cli.text).text
        label.textAlignment = cli.rtl ? .right : .left
      }
      styleSerial = style.serial
      shown = next
      let column = TranscriptTableCLIColumn(
        rowWidth: width, points: cli.text.points, layoutWidth: style.layoutWidth,
        maxWidth: style.maxWidth, scale: cli.text.scale, hasHinge: style.hasHinge)
      let size = label.sizeThatFits(CGSize(width: column.width, height: .greatestFiniteMagnitude))
      label.frame = CGRect(
        x: cli.rtl ? width - column.leading - column.width : column.leading, y: 0,
        width: column.width, height: ceil(size.height))
      if flashingRowID != nil { flashView?.frame = flashFrame }
      showFlash(style.environment.values?.transcriptFocus?.flashedRowID)
    }

    func idealHeight(at width: CGFloat) -> CGFloat { label.frame.height + CLIMetrics.blockGap }
    func didLeaveScreen() { endFlash() }
  }
#endif
