#if os(iOS)
  import SwiftUI
  import UIKit

  final class TranscriptCollectionCLIFooter: UIView, TranscriptCollectionFlashRow {
    struct Style: Equatable {
      let text: CLITextStyle
      let rtl: Bool

      init?(_ values: EnvironmentValues, bodyScale: CGFloat) {
        let appearance = values.transcriptAppearance
        guard appearance.isCLI, values.messageTextRenderer == .textKit else { return nil }
        text = CLITextStyle(
          points: CGFloat(appearance.fontSize) * bodyScale,
          scale: max(1, values.displayScale), palette: values.cliPalette)
        rtl = values.layoutDirection == .rightToLeft
      }
    }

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
        let cli = style.cliFooter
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
        maxWidth: style.maxWidth, scale: cli.text.scale)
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
