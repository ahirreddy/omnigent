#if os(iOS)
  import OmnigentPlatform
  import SwiftUI
  import UIKit

  /// A standalone tool call in live or historical chat. The closed row has only UIKit controls.
  final class TranscriptCollectionShellView: UIView, TranscriptCollectionFlashRow {
    let style: TranscriptCollectionTextStyle
    private let disclosures: TranscriptDisclosures
    let header = TranscriptCollectionShellHeader()
    private let grouped: Bool
    private var entry: ToolEntry?
    private var presentation: TranscriptShellPresentation?
    private var diff: (summary: DiffSummary, isInput: Bool)?
    private var expanded = false
    private var styleSerial = -1
    private var clock: Task<Void, Never>?
    private let details = TranscriptCollectionHostedContent()
    private var nativeDetails: MobileToolDetails?
    private enum DetailFace { case unresolved, native, hosted }
    private var detailFace = DetailFace.unresolved
    private var height: CGFloat = 0
    private(set) var shown: TranscriptTableShown?
    var kind: TranscriptTableCellKind? { .native(.tools) }
    var rowView: UIView { self }
    var sizeChanged: ((TranscriptCollectionShellView) -> Void)?
    var flashView: UIView?
    var flashingRowID: String?
    var flashFading: Task<Void, Never>?
    var flashFrame: CGRect {
      CGRect(
        x: header.frame.minX, y: 0, width: header.frame.width,
        height: max(0, height - Theme.Spacing.row)
      ).insetBy(dx: -Theme.Spacing.small, dy: -Theme.Spacing.small)
    }

    init(
      style: TranscriptCollectionTextStyle, disclosures: TranscriptDisclosures,
      grouped: Bool = false
    ) {
      self.style = style
      self.grouped = grouped
      self.disclosures = disclosures
      super.init(frame: .zero)
      header.toggle.addTarget(self, action: #selector(toggleDetails), for: .primaryActionTriggered)
      addSubview(header)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      guard let entry = row.toolExecution else { return }
      show(entry, as: .init(id: row.id, version: version, width: width))
    }

    func show(_ entry: ToolEntry, as next: TranscriptTableShown) {
      let open = disclosures.madeChoice(entry.disclosureKey) ?? false
      guard shown != next || expanded != open || styleSerial != style.serial else { return }
      if shown?.id != next.id
        || (shown?.version != next.version && (!grouped || self.entry != entry))
      {
        if self.entry?.id != entry.id { closeNativeDetails() }
        self.entry = entry
        detailFace = .unresolved
        diff = entry.cardDiff
        presentation = TranscriptShellPresentation(entry, diff: diff?.summary)
        setCopyActions(entry)
      }
      shown = next
      expanded = open
      styleSerial = style.serial
      accessibilityIdentifier = "tool-\(entry.id)"
      header.fileButton.accessibilityIdentifier = "tool-file-\(entry.id)"
      header.toggle.accessibilityIdentifier = "tool-toggle-\(entry.id)"
      render()
      if !grouped { showFlash(style.environment.values?.transcriptFocus?.flashedRowID) }
      updateClock()
    }

    @objc private func toggleDetails() {
      guard let entry else { return }
      expanded.toggle()
      disclosures.choice(entry.disclosureKey).isExpanded = expanded
      render()
      sizeChanged?(self)
    }

    private func render() {
      guard let entry, let presentation, let shown else { return }
      let metrics = style.toolCardMetrics(width: shown.width, grouped: grouped)
      header.show(presentation, style: style, expanded: expanded)
      header.setDuration(entry.executionTime(at: Date()))
      header.frame = CGRect(
        x: metrics.columnX, y: 0, width: metrics.columnWidth,
        height: header.idealHeight(width: metrics.columnWidth))
      if expanded {
        showDetails(entry, width: metrics.columnWidth)
      } else {
        nativeDetails?.removeFromSuperview()
        details.close()
      }
      placeDetails()
    }

    private func showDetails(_ entry: ToolEntry, width: CGFloat) {
      if detailFace == .unresolved {
        detailFace = entry.attachments.contains { $0.previewableImage != nil } ? .hosted : .native
      }
      if detailFace == .native, style.environment.values != nil {
        if nativeDetails == nil {
          details.close()
          let content = MobileToolDetails(style: style, disclosures: disclosures)
          content.sizeChanged = { [weak self] in self?.detailsChanged() }
          nativeDetails = content
        }
        if let nativeDetails {
          if nativeDetails.superview == nil { addSubview(nativeDetails) }
          nativeDetails.show(entry, diff: diff, width: width)
        }
      } else {
        closeNativeDetails()
        let root = TranscriptShellDetails(
          entry: entry, diff: diff, width: width, environment: style.environment,
          disclosures: disclosures)
        details.show(root, in: self, width: width) { [weak self] in self?.detailsChanged() }
      }
    }

    private func closeNativeDetails() {
      nativeDetails?.removeFromSuperview()
      nativeDetails = nil
    }

    private func detailsChanged() {
      placeDetails()
      sizeChanged?(self)
    }

    private func placeDetails() {
      let origin = CGPoint(x: header.frame.minX, y: header.frame.maxY)
      let detailsHeight = expanded ? nativeDetails?.idealHeight ?? details.height : 0
      if let nativeDetails {
        nativeDetails.frame = CGRect(
          origin: origin, size: CGSize(width: header.frame.width, height: detailsHeight))
      } else {
        details.place(at: origin, width: header.frame.width)
      }
      height = ceil(header.frame.maxY + detailsHeight + (grouped ? 0 : Theme.Spacing.row))
      if flashingRowID != nil { flashView?.frame = flashFrame }
    }

    private func setCopyActions(_ entry: ToolEntry) {
      let options = [
        (String(localized: "Copy Input"), entry.inputToCopy),
        (String(localized: "Copy Output"), entry.outputToCopy),
      ]
      header.toggle.menu = UIMenu(
        children: options.map { title, text in
          UIAction(
            title: title, image: UIImage(systemName: "doc.on.doc"),
            attributes: text == nil ? [.disabled] : []
          ) { _ in
            if let text { Pasteboard.copy(text) }
          }
        })
      header.fileButton.menu = header.toggle.menu
      header.toggle.accessibilityCustomActions = options.compactMap { title, text in
        guard let text else { return nil }
        return UIAccessibilityCustomAction(name: title) { _ in
          Pasteboard.copy(text)
          return true
        }
      }
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      updateClock()
    }

    private func updateClock() {
      guard window != nil, let entry, entry.isRunning, entry.call?.createdAt != nil else {
        clock?.cancel()
        clock = nil
        return
      }
      guard clock == nil else { return }
      header.setDuration(entry.executionTime(at: Date()))
      clock = Task { [weak self] in
        while !Task.isCancelled {
          do { try await Task.sleep(for: .seconds(1)) } catch { return }
          guard let self else { return }
          header.setDuration(self.entry?.executionTime(at: Date()))
        }
      }
    }

    func idealHeight(at width: CGFloat) -> CGFloat { height }
    func didLeaveScreen() { endFlash() }
  }
#endif
