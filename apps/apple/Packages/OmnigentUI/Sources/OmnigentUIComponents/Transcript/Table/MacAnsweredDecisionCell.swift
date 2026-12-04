#if os(macOS)
  import AppKit
  import SwiftUI

  /// A settled question or plan in the ordinary chat transcript.
  final class MacAnsweredDecisionCell: NSView, TranscriptTableFlashCell {
    let style: TranscriptTableTextStyle
    private let folds: TranscriptTableFolds
    private let card = FlippedView()
    private let symbol = NSImageView()
    private let title = NSTextField(wrappingLabelWithString: "")
    private let harness = NSTextField(wrappingLabelWithString: "")
    private var details: [MacAnsweredDecisionDetail] = []
    private var serial = -1
    private(set) var shown: TranscriptTableShown?
    private(set) var idealHeight: CGFloat = 0
    var kind: TranscriptTableCellKind? { .native(.activity) }
    var idealSizeChanged: ((any TranscriptTableCell) -> Void)?
    var flashView: NSView?
    var flashingRowID: String?
    var flashFading: Task<Void, Never>?
    var flashFrame: CGRect { card.frame }
    override var isFlipped: Bool { true }

    init(style: TranscriptTableTextStyle, folds: TranscriptTableFolds) {
      self.style = style
      self.folds = folds
      super.init(frame: .zero)
      addSubview(card)
      card.wantsLayer = true
      card.layer?.cornerRadius = Theme.Radius.medium
      card.layer?.cornerCurve = .continuous
      for view in [symbol, title, harness] { card.addSubview(view) }
      symbol.setAccessibilityElement(false)
      harness.font = .preferredFont(forTextStyle: .caption1)
      harness.textColor = .secondaryLabelColor
      card.setAccessibilityElement(true)
      card.setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      guard let entry = row.answeredDecision, let activity = entry.activity,
        let values = style.environment.values
      else { return }
      let next = TranscriptTableShown(id: row.id, version: version, width: width)
      let restyle = serial != style.serial
      guard shown != next || restyle else { return }
      if shown?.id != next.id || shown?.version != version || restyle {
        let reuse = shown?.id == next.id
        title.stringValue = activity.title
        let name = HarnessAppearance(harness: entry.agent)
        harness.stringValue = name.identifier == "fallback" ? "" : name.label
        let font = NSFont.preferredFont(forTextStyle: .callout)
        title.font = .systemFont(ofSize: font.pointSize, weight: .semibold)
        symbol.image = NSImage(
          systemSymbolName: activity.status == "declined" ? "xmark.circle" : "checkmark.circle",
          accessibilityDescription: nil)?
          .withSymbolConfiguration(.init(pointSize: font.pointSize, weight: .semibold))
        card.layer?.backgroundColor = NSColor(ThemeColor.surface.resolve(in: values)).cgColor
        card.layer?.borderColor = NSColor(ThemeColor.border.resolve(in: values)).cgColor
        card.layer?.borderWidth = values.colorSchemeContrast == .increased ? 1.5 : 0.5
        card.setAccessibilityIdentifier("answered-decision-\(entry.id)")
        while details.count > activity.details.count { details.removeLast().removeFromSuperview() }
        for (index, detail) in activity.details.enumerated() {
          if index == details.count {
            let view = MacAnsweredDecisionDetail(environment: style.environment, folds: folds)
            details.append(view)
            card.addSubview(view)
            view.sizeChanged = { [weak self] in self?.detailChanged() }
          }
          details[index].show(detail, rowID: entry.id, reusing: reuse, restyle: restyle)
        }
      }
      serial = style.serial
      shown = next
      place()
      showFlash(values.transcriptFocus?.flashedRowID)
    }

    private func detailChanged() {
      let old = idealHeight
      place()
      if old != idealHeight { idealSizeChanged?(self) }
    }

    private func place() {
      guard let shown else { return }
      let metrics = style.metrics(width: shown.width)
      let inset = Theme.Spacing.medium
      let gap = Theme.Spacing.small
      let inner = max(0, metrics.columnWidth - 2 * inset)
      let iconWidth = min(inner, symbol.image?.size.width ?? 0)
      let textX = min(inner, iconWidth + gap)
      let badgeLimit = max(0, (inner - gap) / 2)
      let badgeWidth = ceil(
        harness.attributedStringValue.boundingRect(
          with: CGSize(width: badgeLimit, height: .greatestFiniteMagnitude),
          options: [.usesLineFragmentOrigin, .usesFontLeading]
        ).width)
      let badgeHeight =
        harness.stringValue.isEmpty ? 0 : RoutingText.height(harness, width: badgeWidth + 4)
      let titleLimit = max(0, inner - textX - badgeWidth - (badgeWidth > 0 ? gap : 0))
      let titleWidth = min(titleLimit, ceil(title.cell?.cellSize.width ?? 0))
      // The selectable label cells inset their text two points on either side.
      let fieldWidth = titleWidth + 4
      let titleHeight = RoutingText.height(title, width: fieldWidth)
      let headerHeight = max(
        symbol.image?.size.height ?? 0, titleHeight, badgeHeight)
      symbol.frame = CGRect(x: inset, y: inset, width: iconWidth, height: headerHeight)
      title.frame = CGRect(
        x: inset + textX - 2, y: inset + (headerHeight - titleHeight) / 2, width: fieldWidth,
        height: titleHeight)
      harness.frame = CGRect(
        x: inset + textX + titleWidth + gap - 2,
        y: inset + (headerHeight - badgeHeight) / 2, width: badgeWidth + 4,
        height: badgeHeight)
      var bottom = inset + headerHeight
      for detail in details {
        bottom += gap
        let height = detail.fit(width: inner)
        detail.frame = CGRect(x: inset, y: bottom, width: inner, height: height)
        bottom += height
      }
      card.frame = CGRect(
        x: metrics.columnX, y: 0, width: metrics.columnWidth, height: ceil(bottom + inset))
      idealHeight = card.frame.height + Theme.Spacing.row
    }

    func settle() {}
    private final class FlippedView: NSView { override var isFlipped: Bool { true } }
  }

  extension TranscriptTableRow {
    var answeredDecision: Row? {
      guard case .segment(let entry) = content, case .item(.activity(let row)) = entry.segment,
        !row.isStreaming, row.activity?.kind == .answeredDecision
      else { return nil }
      return row
    }
  }
#endif
