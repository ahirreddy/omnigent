#if os(iOS)
  import OmnigentPlatform
  import SwiftUI
  import UIKit

  /// One live-tail shell execution. The closed row has only UIKit controls.
  final class TranscriptCollectionShellView: UIView, TranscriptCollectionFlashRow {
    let style: TranscriptCollectionTextStyle
    private let disclosures: TranscriptDisclosures
    let header = TranscriptCollectionShellHeader()
    private var entry: ToolEntry?
    private var presentation: TranscriptShellPresentation?
    private var diff: (summary: DiffSummary, isInput: Bool)?
    private var expanded = false
    private var styleSerial = -1
    private var clock: Task<Void, Never>?
    private var details: (any UIView & UIContentView)?
    private var detailsHeight: CGFloat = 0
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

    init(style: TranscriptCollectionTextStyle, disclosures: TranscriptDisclosures) {
      self.style = style
      self.disclosures = disclosures
      super.init(frame: .zero)
      header.addTarget(self, action: #selector(toggleDetails), for: .primaryActionTriggered)
      addSubview(header)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      guard let entry = row.shellExecution else { return }
      let next = TranscriptTableShown(id: row.id, version: version, width: width)
      let open = disclosures.madeChoice(entry.disclosureKey) ?? false
      guard shown != next || expanded != open || styleSerial != style.serial else { return }
      if shown?.id != row.id || shown?.version != version {
        self.entry = entry
        diff = entry.cardDiff
        presentation = TranscriptShellPresentation(entry, diff: diff?.summary)
        setCopyActions(entry)
      }
      shown = next
      expanded = open
      styleSerial = style.serial
      accessibilityIdentifier = "tool-\(entry.id)"
      header.accessibilityIdentifier = "tool-toggle-\(entry.id)"
      render()
      showFlash(style.environment.values?.transcriptFocus?.flashedRowID)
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
      let metrics = style.metrics(width: shown.width)
      header.show(presentation, style: style, expanded: expanded)
      header.setDuration(entry.executionTime(at: Date()))
      header.frame = CGRect(
        x: metrics.columnX, y: 0, width: metrics.columnWidth,
        height: header.idealHeight(width: metrics.columnWidth))
      if expanded {
        let root = TranscriptShellDetails(
          entry: entry, diff: diff, width: metrics.columnWidth,
          environment: style.environment, disclosures: disclosures)
        let configuration = UIHostingConfiguration {
          root.onGeometryChange(for: CGFloat.self) {
            $0.size.height
          } action: { [weak self] height in
            self?.detailsChanged(height, for: shown)
          }
          .frame(maxHeight: .infinity, alignment: .top)
        }
        .margins(.all, 0).minSize(width: 0, height: 0)
        let view: any UIView & UIContentView
        if let details {
          view = details
          view.configuration = configuration
        } else {
          view = configuration.makeContentView()
          details = view
          view.backgroundColor = .clear
          addSubview(view)
        }
        detailsHeight = ceil(
          view.systemLayoutSizeFitting(
            CGSize(width: metrics.columnWidth, height: 0),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel
          ).height)
      } else {
        details?.removeFromSuperview()
        details = nil
        detailsHeight = 0
      }
      placeDetails()
    }

    private func detailsChanged(_ newHeight: CGFloat, for content: TranscriptTableShown) {
      guard shown == content, expanded, details != nil, newHeight.isFinite,
        abs(detailsHeight - ceil(newHeight)) >= 0.5
      else { return }
      detailsHeight = ceil(newHeight)
      placeDetails()
      sizeChanged?(self)
    }

    private func placeDetails() {
      details?.frame = CGRect(
        x: header.frame.minX, y: header.frame.maxY,
        width: header.frame.width, height: detailsHeight)
      height = ceil(header.frame.maxY + detailsHeight + Theme.Spacing.row)
      if flashingRowID != nil { flashView?.frame = flashFrame }
    }

    private func setCopyActions(_ entry: ToolEntry) {
      let options = [
        (String(localized: "Copy Input"), entry.inputToCopy),
        (String(localized: "Copy Output"), entry.outputToCopy),
      ]
      header.menu = UIMenu(
        children: options.map { title, text in
          UIAction(
            title: title, image: UIImage(systemName: "doc.on.doc"),
            attributes: text == nil ? [.disabled] : []
          ) { _ in
            if let text { Pasteboard.copy(text) }
          }
        })
      header.accessibilityCustomActions = options.compactMap { title, text in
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
