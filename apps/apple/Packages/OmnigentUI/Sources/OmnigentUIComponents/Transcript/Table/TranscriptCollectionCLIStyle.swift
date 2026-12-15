#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

#if os(iOS)
  import OmnigentPlatform
  import Foundation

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
#endif
