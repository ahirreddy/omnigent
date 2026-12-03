#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import SwiftUI

  /// A standalone tool call in live or historical chat. Only opening its rich output needs a host.
  final class TranscriptTableShellCell: NSView, TranscriptTableFlashCell {
    let header = TranscriptTableShellHeader()
    private(set) var shown: TranscriptTableShown?
    private(set) var kind: TranscriptTableCellKind?
    private(set) var idealHeight: CGFloat = 0
    var idealSizeChanged: ((any TranscriptTableCell) -> Void)?
    var flashView: NSView?
    var flashingRowID: String?
    var flashFading: Task<Void, Never>?
    var flashFrame: CGRect {
      let content = CGRect(
        x: header.frame.minX, y: 0, width: header.frame.width,
        height: max(0, idealHeight - Theme.Spacing.row))
      return content.insetBy(dx: -Theme.Spacing.small, dy: -Theme.Spacing.small)
    }
    let style: TranscriptTableTextStyle
    private let folds: TranscriptTableFolds
    private let grouped: Bool
    private var entry: ToolEntry?
    private var presentation: TranscriptShellPresentation?
    private var diff: (summary: DiffSummary, isInput: Bool)?
    private var styleSerial = -1
    private var details: TranscriptTablePieceView<TranscriptShellDetails>?
    private var nativeDetails: MacToolDetails?
    private var ticking: Task<Void, Never>?

    init(style: TranscriptTableTextStyle, folds: TranscriptTableFolds, grouped: Bool = false) {
      self.style = style
      self.grouped = grouped
      self.folds = folds
      super.init(frame: .zero)
      setAccessibilityRole(.group)
      header.toggle.target = self
      header.toggle.action = #selector(toggleDetails)
      addSubview(header)
      let menu = NSMenu()
      menu.autoenablesItems = false
      for (label, action) in [
        ("Copy Input", #selector(copyInput)), ("Copy Output", #selector(copyOutput)),
      ] {
        menu.addItem(withTitle: label, action: action, keyEquivalent: "").target = self
      }
      self.menu = menu
      header.toggle.menu = menu
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      guard let entry = row.toolExecution else { return }
      show(entry, as: .init(id: row.id, version: version, width: width))
    }

    func show(_ entry: ToolEntry, as next: TranscriptTableShown) {
      let expanded = folds.isExpanded(entry.disclosureKey, isLive: false)
      guard shown != next || styleSerial != style.serial || expanded != header.expanded else {
        return
      }
      if shown?.id != next.id
        || (shown?.version != next.version && (!grouped || self.entry != entry))
      {
        diff = entry.cardDiff
        presentation = TranscriptShellPresentation(entry, diff: diff?.summary)
      }
      guard let presentation else { return }
      if self.entry?.id != entry.id {
        nativeDetails?.removeFromSuperview()
        nativeDetails = nil
      }
      self.entry = entry
      shown = next
      kind = .native(.tools)
      styleSerial = style.serial
      setAccessibilityIdentifier("tool-\(entry.id)")
      menu?.items.first?.isEnabled = entry.call != nil
      menu?.items.last?.isEnabled = entry.result != nil
      header.fileIdentifier = "tool-file-\(entry.id)"
      header.show(
        presentation, style: style, expanded: expanded, identifier: "tool-toggle-\(entry.id)",
        tooltip: entry.primary?.activity?.title)
      updateTime()
      updateDetails()
      if !grouped { showFlash(style.environment.values?.transcriptFocus?.flashedRowID) }
      updateClock()
    }

    func settle() {}

    @objc private func toggleDetails() {
      guard let entry else { return }
      folds.setExpanded(!header.expanded, for: entry.disclosureKey)
      header.expanded.toggle()
      updateDetails()
      idealSizeChanged?(self)
    }

    @objc private func copyInput() {
      guard let input = entry?.inputToCopy else { return }
      Pasteboard.copy(input)
    }

    @objc private func copyOutput() {
      guard let output = entry?.outputToCopy else { return }
      Pasteboard.copy(output)
    }

    private func updateDetails() {
      guard let entry, let shown else { return }
      if header.expanded, entry.call?.attachments.isEmpty ?? true,
        entry.result?.attachments.isEmpty ?? true
      {
        removeHostedDetails()
        let view =
          nativeDetails
          ?? MacToolDetails(environment: style.environment, disclosures: folds.disclosures)
        if nativeDetails == nil {
          nativeDetails = view
          view.sizeChanged = { [weak self] in self?.resizeDetails() }
        }
        if unsafe view.superview == nil { addSubview(view) }
        view.show(
          entry, diff: diff,
          width: style.toolCardMetrics(width: shown.width, grouped: grouped).columnWidth,
          styleSerial: style.serial)
        placeContent()
        return
      }
      nativeDetails?.removeFromSuperview()
      if header.expanded {
        nativeDetails = nil
        let root = TranscriptShellDetails(
          entry: entry, diff: diff,
          width: style.toolCardMetrics(width: shown.width, grouped: grouped).columnWidth,
          environment: style.environment, disclosures: folds.disclosures)
        let view = details ?? TranscriptTablePieceView(rootView: root)
        if details == nil {
          view.configure()
          addSubview(view)
          details = view
          view.sizeChanged = { [weak self] in self?.resizeDetails() }
        }
        view.present(root)
      } else {
        removeHostedDetails()
      }
      placeContent()
    }

    private func removeHostedDetails() {
      details?.sizeChanged = nil
      details?.removeFromSuperview()
      details = nil
    }

    private func resizeDetails() {
      let previous = idealHeight
      placeContent()
      if abs(idealHeight - previous) >= 0.5 { idealSizeChanged?(self) }
    }

    private func placeContent() {
      guard let shown else { return }
      let metrics = style.toolCardMetrics(width: shown.width, grouped: grouped)
      header.frame = CGRect(
        x: metrics.columnX, y: 0, width: metrics.columnWidth,
        height: header.idealHeight + (grouped ? Theme.Spacing.tiny : 0))
      var bottom = header.frame.maxY
      if header.expanded, let nativeDetails {
        nativeDetails.frame = CGRect(
          x: metrics.columnX, y: bottom, width: metrics.columnWidth,
          height: nativeDetails.idealHeight)
        bottom = nativeDetails.frame.maxY
      } else if let details {
        details.frame = CGRect(
          x: metrics.columnX, y: bottom, width: metrics.columnWidth, height: details.idealHeight)
        bottom = details.frame.maxY
      }
      idealHeight = ceil(bottom + (grouped ? 0 : Theme.Spacing.row))
      if flashingRowID != nil { flashView?.frame = flashFrame }
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if unsafe window == nil, !header.expanded { nativeDetails = nil }
      updateClock()
    }

    private func updateTime() {
      guard let entry else { return }
      header.setDuration(entry.executionTime(at: Date()))
    }

    private func updateClock() {
      let attached = unsafe window != nil
      guard attached, let entry, entry.isRunning, entry.call?.createdAt != nil else {
        ticking?.cancel()
        ticking = nil
        return
      }
      guard ticking == nil else { return }
      updateTime()
      ticking = Task { [weak self] in
        while !Task.isCancelled {
          do { try await Task.sleep(for: .seconds(1)) } catch { return }
          guard let self else { return }
          updateTime()
        }
      }
    }
  }
#endif
