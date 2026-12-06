import Foundation

#if os(macOS)
  import AppKit
#elseif os(iOS)
  import UIKit
#endif

#if os(macOS) || os(iOS)
  /// The bottom spacer and the live working line share a cell as the answer starts and stops.
  final class TranscriptWorkingFooterView: TranscriptTurnStatusView {
    private(set) var shown: TranscriptTableShown?
    var kind: TranscriptTableCellKind? { .native(.footer) }
    private(set) var idealHeight: CGFloat = 1
    private var working: TranscriptTableFooter.Working?
    private var clock: Timer?
    #if os(macOS)
      var idealSizeChanged: ((any TranscriptTableCell) -> Void)?
    #else
      var sizeChanged: ((any TranscriptCollectionRowView) -> Void)?
    #endif

    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      guard case .footer(let footer) = row.content, footer.usesNativeWorkingLine else { return }
      shown = .init(id: row.id, version: version, width: width)
      working = footer.working
      if working == nil {
        showLine(nil, originX: 0, width: width)
        idealHeight = TranscriptTableFooterView.bottomPadding(
          isCLI: footer.isCLI, hasContent: false)
      } else {
        layoutWorkingLine()
      }
      updateClock()
    }

    private func layoutWorkingLine() {
      guard let working, let shown else { return }
      let column = style.metrics(width: shown.width)
      showLine(
        .working(TurnElapsed.label(since: working.startedAt, now: Date())),
        originX: column.columnX, width: column.columnWidth)
      let padding = TranscriptTableFooterView.bottomPadding(
        isCLI: false, hasContent: true, hasHinge: style.environment.values?.hasDeviceHinge ?? false)
      idealHeight = lineHeight + padding
    }

    override func lineHeightChanged() {
      let previous = idealHeight
      layoutWorkingLine()
      if idealHeight != previous {
        #if os(macOS)
          idealSizeChanged?(self)
        #else
          sizeChanged?(self)
        #endif
      }
    }

    private func updateClock() {
      guard isAttached, working?.startedAt != nil else {
        clock?.invalidate()
        clock = nil
        return
      }
      guard clock == nil else { return }
      let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated { self?.lineHeightChanged() }
      }
      timer.tolerance = 0.1
      RunLoop.main.add(timer, forMode: .common)
      clock = timer
    }

    override func attachmentChanged() {
      super.attachmentChanged()
      if isAttached { lineHeightChanged() }
      updateClock()
    }
  }
#endif

#if os(macOS)
  extension TranscriptWorkingFooterView: TranscriptTableCell {
    func settle() {}
  }
#elseif os(iOS)
  extension TranscriptWorkingFooterView: TranscriptCollectionRowView {
    var rowView: UIView { self }
    func idealHeight(at width: CGFloat) -> CGFloat { idealHeight }
    func didLeaveScreen() {}
  }
#endif
