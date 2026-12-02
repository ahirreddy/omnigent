#if os(macOS)
  import AppKit
  import SwiftUI

  /// A reopened run of tools within its Worked fold, inset from the leading rule.
  final class TranscriptTableFoldToolGroup: NSView {
    let group: TranscriptToolSummaryCell
    private let rule = TranscriptTableRuleView()

    init(style: TranscriptTableTextStyle, disclosures: TranscriptDisclosures) {
      group = TranscriptToolSummaryCell(style: style, disclosures: disclosures, inWorkedFold: true)
      super.init(frame: .zero)
      rule.setAccessibilityElement(false)
      addSubview(rule)
      addSubview(group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      let indent = min(width, Theme.Spacing.medium)
      group.show(row, version: version, width: width - indent)
      let height = group.idealHeight
      group.frame = CGRect(x: indent, y: 0, width: width - indent, height: height)
      rule.frame = CGRect(
        x: 0, y: 0, width: min(1, width), height: height)
    }
  }
#endif
