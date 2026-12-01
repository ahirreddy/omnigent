#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import SwiftUI

  extension TranscriptTableRow {
    /// Standalone shell calls in the regular chat's stable execution tail.
    nonisolated var shellExecution: ToolEntry? {
      guard case .segment(let segment) = content,
        case .item(.toolFragment(.execution(let entry))) = segment.segment,
        let name = entry.call?.activity?.title, ToolRunSummary.category(of: name) == .shell
      else { return nil }
      return entry
    }
  }

  /// A shell command in the live execution tail. Only opening its rich output needs a host.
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
    private var entry: ToolEntry?
    private var diff: (summary: DiffSummary, isInput: Bool)?
    private var styleSerial = -1
    private var details: TranscriptTablePieceView<Details>?
    private var ticking: Task<Void, Never>?

    init(style: TranscriptTableTextStyle, folds: TranscriptTableFolds) {
      self.style = style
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
      let next = TranscriptTableShown(id: row.id, version: version, width: width)
      guard let entry = row.shellExecution else { return }
      let expanded = folds.isExpanded(entry.disclosureKey, isLive: false)
      guard shown != next || styleSerial != style.serial || expanded != header.expanded else {
        return
      }
      if shown?.version != version || shown?.id != row.id { diff = entry.cardDiff }
      self.entry = entry
      shown = next
      kind = .native(.tools)
      styleSerial = style.serial
      setAccessibilityIdentifier("tool-\(entry.id)")
      menu?.items.first?.isEnabled = entry.call != nil
      menu?.items.last?.isEnabled = entry.result != nil
      header.show(entry, diff: diff?.summary, style: style, expanded: expanded)
      updateTime()
      updateDetails()
      showFlash(style.environment.values?.transcriptFocus?.flashedRowID)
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
      guard let call = entry?.call else { return }
      Pasteboard.copy(call.activity?.summary ?? "")
    }

    @objc private func copyOutput() {
      guard let result = entry?.result else { return }
      Pasteboard.copy(result.activity?.detail("output") ?? result.text)
    }

    private struct Details: View {
      let entry: ToolEntry
      let diff: (summary: DiffSummary, isInput: Bool)?
      let width: CGFloat
      let environment: TranscriptTableEnvironment
      let disclosures: TranscriptDisclosures

      var body: some View {
        let choice = disclosures.choice("tool-raw-\(entry.id)")
        ToolRowDetails(
          entry: entry, found: diff,
          showsRaw: Binding(
            get: { choice.isExpanded ?? false },
            set: {
              choice.isExpanded = $0
              disclosures.changed()
            })
        )
        .id(entry.id)
        .frame(width: width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .transformEnvironment(\.self) { values in
          if let current = environment.values { values = current }
        }
      }
    }

    private func updateDetails() {
      guard let entry, let shown else { return }
      if header.expanded {
        let root = Details(
          entry: entry, diff: diff, width: style.metrics(width: shown.width).columnWidth,
          environment: style.environment, disclosures: folds.disclosures)
        let view = details ?? TranscriptTablePieceView(rootView: root)
        if details == nil {
          view.configure()
          addSubview(view)
          details = view
          view.sizeChanged = { [weak self] in
            guard let self else { return }
            let previous = idealHeight
            placeContent()
            if abs(idealHeight - previous) >= 0.5 { idealSizeChanged?(self) }
          }
        }
        view.present(root)
      } else if let details {
        details.sizeChanged = nil
        details.removeFromSuperview()
        self.details = nil
      }
      placeContent()
    }

    private func placeContent() {
      guard let shown else { return }
      let metrics = style.metrics(width: shown.width)
      header.frame = CGRect(
        x: metrics.columnX, y: 0, width: metrics.columnWidth, height: header.idealHeight)
      var bottom = header.frame.maxY
      if let details {
        details.frame = CGRect(
          x: metrics.columnX, y: bottom, width: metrics.columnWidth, height: details.idealHeight)
        bottom = details.frame.maxY
      }
      idealHeight = ceil(bottom + Theme.Spacing.row)
      if flashingRowID != nil { flashView?.frame = flashFrame }
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      updateClock()
    }

    private func updateTime() {
      guard let entry else { return }
      header.setDuration(
        ToolExecutionTime.duration(of: entry, now: Date()).map(ToolExecutionTime.label))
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
