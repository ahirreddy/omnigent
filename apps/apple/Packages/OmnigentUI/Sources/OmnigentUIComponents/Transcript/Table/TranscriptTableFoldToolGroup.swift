#if os(macOS)
  import AppKit
#elseif os(iOS)
  import UIKit
#endif

#if os(macOS) || os(iOS)
  /// A reopened run of tools within its Worked fold, inset from the leading rule.
  final class TranscriptTableFoldToolGroup: LoopingPlatformView {
    let group: TranscriptToolSummaryCell
    #if os(macOS)
      private let rule = TranscriptTableRuleView()
      override var isFlipped: Bool { true }
    #else
      private let rule = UIView()
    #endif

    init(style: TranscriptNativeTextStyle, disclosures: TranscriptDisclosures) {
      group = TranscriptToolSummaryCell(style: style, disclosures: disclosures, inWorkedFold: true)
      super.init(frame: .zero)
      #if os(macOS)
        rule.setAccessibilityElement(false)
      #else
        rule.backgroundColor = .separator
      #endif
      addSubview(rule)
      addSubview(group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat, rightToLeft: Bool = false) {
      let indent = min(width, Theme.Spacing.medium)
      group.show(row, version: version, width: width - indent)
      let height = group.idealHeight
      group.frame = CGRect(x: rightToLeft ? 0 : indent, y: 0, width: width - indent, height: height)
      let thickness = min(1, width)
      rule.frame = CGRect(
        x: rightToLeft ? width - thickness : 0, y: 0, width: thickness, height: height)
    }
  }
#endif
