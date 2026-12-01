#if os(macOS)
  import AppKit
#elseif os(iOS)
  import UIKit
#endif

#if os(macOS) || os(iOS)
  import SwiftUI

  /// The native disclosure for a grouped tool row in regular chat.
  final class TranscriptToolSummaryCell: LoopingPlatformView {
    private(set) var shown: TranscriptTableShown?
    var kind: TranscriptTableCellKind? { .toolSummary }
    let style: TranscriptNativeTextStyle
    private let disclosures: TranscriptDisclosures
    private var entries: [ToolEntry] = []
    private var presentation: TranscriptShellPresentation?
    private var timing: ToolGroupTiming?
    private var key = ""
    private var expanded = false
    private var styleSerial = -1
    private var clock: Task<Void, Never>?
    private(set) var idealHeight: CGFloat = 0
    var flashView: LoopingPlatformView?
    var flashingRowID: String?
    var flashFading: Task<Void, Never>?
    #if os(macOS)
      let header = TranscriptTableShellHeader()
      private var content: TranscriptTablePieceView<TranscriptToolSummaryDetails>?
      var idealSizeChanged: ((any TranscriptTableCell) -> Void)?
      override var isFlipped: Bool { true }
    #else
      let header = TranscriptCollectionShellHeader()
      private let content = TranscriptCollectionDisclosureContent()
      var sizeChanged: ((any TranscriptCollectionRowView) -> Void)?
    #endif

    var flashFrame: CGRect {
      CGRect(
        x: header.frame.minX, y: 0, width: header.frame.width,
        height: max(0, idealHeight - Theme.Spacing.row)
      )
      .insetBy(dx: -Theme.Spacing.small, dy: -Theme.Spacing.small)
    }

    init(style: TranscriptNativeTextStyle, disclosures: TranscriptDisclosures) {
      self.style = style
      self.disclosures = disclosures
      super.init(frame: .zero)
      #if os(macOS)
        setAccessibilityRole(.group)
        header.toggle.target = self
        header.toggle.action = #selector(toggle)
      #else
        header.toggle.addTarget(self, action: #selector(toggle), for: .primaryActionTriggered)
      #endif
      addSubview(header)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      guard let group = row.toolGroup, let first = group.entries.first else { return }
      let entries = group.entries
      let next = TranscriptTableShown(id: row.id, version: version, width: width)
      if shown?.id != next.id || shown?.version != version {
        self.entries = entries
        presentation = .init(summary: entries, running: entries.contains(where: \.isRunning))
        timing = group.timing
        key = ToolGroupView.disclosureKey(entries)
        #if os(macOS)
          setAccessibilityIdentifier("tool-group-\(first.id)")
        #else
          accessibilityIdentifier = "tool-group-\(first.id)"
        #endif
      }
      let open = disclosures.madeChoice(key) ?? (presentation?.status == .running)
      guard next != shown || styleSerial != style.serial || expanded != open else { return }
      shown = next
      styleSerial = style.serial
      expanded = open
      render()
      showFlash(style.environment.values?.transcriptFocus?.flashedRowID)
      updateClock()
    }

    @objc private func toggle() {
      guard shown != nil else { return }
      expanded.toggle()
      disclosures.choice(key).isExpanded = expanded
      render()
      notifyHeight()
    }

    private func render() {
      guard let shown, let presentation, let first = entries.first else { return }
      let metrics = style.metrics(width: shown.width)
      let identifier = "tool-group-toggle-\(first.id)"
      #if os(macOS)
        header.show(
          presentation, style: style, expanded: expanded, identifier: identifier,
          tooltip: nil)
      #else
        header.show(presentation, style: style, expanded: expanded)
        header.toggle.accessibilityIdentifier = identifier
      #endif
      header.setDuration(timing?.label(at: Date()))
      #if os(macOS)
        let headerHeight = header.idealHeight
      #else
        let headerHeight = header.idealHeight(width: metrics.columnWidth)
      #endif
      header.frame = CGRect(
        x: metrics.columnX, y: 0, width: metrics.columnWidth, height: headerHeight)
      if expanded {
        showDetails(width: metrics.columnWidth)
      } else {
        #if os(macOS)
          content?.sizeChanged = nil
          content?.removeFromSuperview()
          content = nil
        #else
          content.close()
        #endif
      }
      placeDetails()
    }

    private func showDetails(width: CGFloat) {
      let root = TranscriptToolSummaryDetails(
        entries: entries, width: width,
        environment: style.environment, disclosures: disclosures)
      #if os(macOS)
        let host = content ?? TranscriptTablePieceView(rootView: root)
        if content == nil {
          content = host
          host.configure()
          addSubview(host)
          host.sizeChanged = { [weak self] in self?.detailsResized() }
        }
        host.present(root)
      #else
        content.show(root, in: self, width: width) { [weak self] in self?.detailsResized() }
      #endif
    }

    private func detailsResized() {
      let previous = idealHeight
      placeDetails()
      if idealHeight != previous { notifyHeight() }
    }

    private func placeDetails() {
      let origin = CGPoint(x: header.frame.minX, y: header.frame.maxY)
      #if os(macOS)
        let detailsHeight = content?.idealHeight ?? 0
        content?.frame = CGRect(
          origin: origin, size: CGSize(width: header.frame.width, height: detailsHeight))
      #else
        let detailsHeight = content.height
        content.place(at: origin, width: header.frame.width)
      #endif
      idealHeight = ceil(origin.y + detailsHeight + Theme.Spacing.row)
      if flashingRowID != nil { flashView?.frame = flashFrame }
    }

    private func notifyHeight() {
      #if os(macOS)
        idealSizeChanged?(self)
      #else
        sizeChanged?(self)
      #endif
    }

    private func updateClock() {
      #if os(macOS)
        let attached = unsafe window != nil
      #else
        let attached = window != nil
      #endif
      guard attached, timing?.runs == true else {
        clock?.cancel()
        clock = nil
        return
      }
      header.setDuration(timing?.label(at: Date()))
      guard clock == nil else { return }
      clock = Task { [weak self] in
        while !Task.isCancelled {
          do { try await Task.sleep(for: .seconds(1)) } catch { return }
          guard let self else { return }
          header.setDuration(timing?.label(at: Date()))
        }
      }
    }

    #if os(macOS)
      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateClock()
      }
    #else
      override func didMoveToWindow() {
        super.didMoveToWindow()
        updateClock()
      }
    #endif
  }
#endif

#if os(macOS)
  extension TranscriptToolSummaryCell: TranscriptTableFlashCell {
    func settle() {}
  }
#elseif os(iOS)
  extension TranscriptToolSummaryCell: TranscriptCollectionFlashRow {
    var rowView: UIView { self }
    func idealHeight(at width: CGFloat) -> CGFloat { idealHeight }
    func didLeaveScreen() { endFlash() }
  }
#endif
