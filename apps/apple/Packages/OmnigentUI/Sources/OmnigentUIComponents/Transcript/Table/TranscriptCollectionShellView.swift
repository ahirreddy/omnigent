#if os(iOS)
  import OmnigentCoreFFI
  import OmnigentPlatform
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
      if style.environment.values != nil {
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
        details.show(root, in: self) { [weak self] in self?.detailsChanged() }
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

  // MARK: - TranscriptCollectionShellHeader

  /// One disclosure button. Its command stays on the first line when accessibility text needs
  /// a separate line for the elapsed time and status.
  final class TranscriptCollectionShellHeader: UIView {
    let toggle = TouchPrimaryActionButton(type: .custom)
    let fileButton = TranscriptToolFileButton(frame: .zero)
    private let column = UIStackView()
    private let commandLine = UIStackView()
    private let metadata = UIStackView()
    private let icon = UIImageView()
    private let command = UILabel()
    private let suffix = UILabel()
    private let elapsed = UILabel()
    private let added = UILabel()
    private let removed = UILabel()
    private let status = UIImageView()
    private let chevron = UIImageView()
    private let subtitle = UILabel()
    private var stateLabel = ""
    private(set) var expanded = false

    init() {
      super.init(frame: .zero)
      addSubview(toggle)
      column.axis = .vertical
      column.spacing = Theme.Spacing.tiny
      column.isAccessibilityElement = false
      addSubview(column)
      commandLine.alignment = .center
      commandLine.spacing = Theme.Spacing.extraSmall
      metadata.alignment = .center
      metadata.spacing = Theme.Spacing.small
      for field in [command, suffix, elapsed, added, removed, subtitle] {
        field.lineBreakMode = .byTruncatingTail
        field.textColor = .secondaryLabel
        field.setContentCompressionResistancePriority(.required, for: .horizontal)
      }
      command.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      subtitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      suffix.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
      for image in [icon, status, chevron] {
        image.contentMode = .scaleAspectFit
        image.setContentCompressionResistancePriority(.required, for: .horizontal)
      }
      chevron.tintColor = .tertiaryLabel
      for view in [elapsed, added, removed, status] { metadata.addArrangedSubview(view) }
      let spacer = UIView()
      spacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
      for view in [icon, command, fileButton, suffix, spacer, metadata, chevron] {
        commandLine.addArrangedSubview(view)
      }
      column.addArrangedSubview(commandLine)
      column.addArrangedSubview(subtitle)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(
      _ presentation: TranscriptShellPresentation, style: TranscriptCollectionTextStyle,
      expanded: Bool
    ) {
      let values = style.environment.values ?? NativeViewContext()
      let category = values.dynamicTypeSize.category
      let traits = UITraitCollection(preferredContentSizeCategory: category)
      let fontSize = UIFontMetrics(forTextStyle: .callout).scaledValue(
        for: 12, compatibleWith: traits)
      let code = style.style?.code ?? MessageCodeFont()
      let codeFont = code.font(size: fontSize, weight: code.isHeavier ? .medium : .regular)
      command.font =
        presentation.title.body.hasPrefix("$ ")
        ? codeFont : UIFont.preferredFont(forTextStyle: .callout, compatibleWith: traits)
      subtitle.font = codeFont
      suffix.font = style.captionFont
      for field in [elapsed, added, removed] {
        field.font = .monospacedDigitSystemFont(
          ofSize: style.captionFont.pointSize, weight: .regular)
      }
      suffix.text = presentation.title.lineCountLabel
      suffix.isHidden = presentation.title.lineCountLabel == nil
      subtitle.text = presentation.subtitle
      subtitle.isHidden = !expanded || presentation.subtitle.isEmpty
      added.text = presentation.added
      added.isHidden = presentation.added.isEmpty
      removed.text = presentation.failureCount ?? presentation.removed
      removed.isHidden = removed.text?.isEmpty != false
      func color(_ color: ThemeColor) -> UIColor {
        color.resolve(in: values)
      }
      added.textColor = color(.diffAdded)
      removed.textColor = color(presentation.failureCount == nil ? .diffRemoved : Theme.failure)
      icon.tintColor = presentation.status == .failed ? color(Theme.failure) : .secondaryLabel
      switch presentation.status {
      case .failed: status.tintColor = color(Theme.failure)
      case .completed: status.tintColor = .tertiaryLabel
      case .cancelled, .running: status.tintColor = .secondaryLabel
      }
      let config = UIImage.SymbolConfiguration(font: style.captionFont)
      icon.image = UIImage(systemName: presentation.symbol, withConfiguration: config)
      status.isHidden = presentation.failureCount != nil
      status.image = UIImage(systemName: presentation.status.symbol, withConfiguration: config)
      chevron.image = UIImage(
        systemName: expanded ? "chevron.down" : "chevron.forward", withConfiguration: config)
      placeMetadata(onSeparateLine: category.isAccessibilityCategory)
      self.expanded = expanded
      stateLabel =
        presentation.failureCount == nil ? String(localized: presentation.status.label) : ""
      semanticContentAttribute =
        values.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      showTitle(presentation.title, links: values.workspaceFileLinks)
      toggle.accessibilityHint = String(localized: "Shows details")
      setDuration(elapsed.text)
    }

    private func showTitle(_ title: ToolTitle, links: WorkspaceFileLinks?) {
      fileButton.show(title, links: links, font: command.font) { [weak self] file in
        guard let self else { return }
        command.text = file?.verb ?? title.body
        command.setContentCompressionResistancePriority(
          file == nil ? .defaultLow : .required, for: .horizontal)
        toggle.accessibilityLabel = file.map { "\($0.verb) \($0.path)" } ?? title.label
        accessibilityElements = file == nil ? [toggle] : [fileButton, toggle]
        setNeedsLayout()
      }
    }

    private func placeMetadata(onSeparateLine separate: Bool) {
      if separate, metadata.superview === commandLine {
        metadata.removeFromSuperview()
        column.insertArrangedSubview(metadata, at: 1)
      } else if !separate, metadata.superview === column {
        metadata.removeFromSuperview()
        commandLine.insertArrangedSubview(metadata, at: commandLine.arrangedSubviews.count - 1)
      }
    }

    func setDuration(_ duration: String?) {
      if elapsed.text != duration || elapsed.isHidden != (duration == nil) {
        elapsed.text = duration
        elapsed.isHidden = duration == nil
      }
      let description = [
        expanded ? String(localized: "Expanded") : String(localized: "Collapsed"), stateLabel,
        duration, added.text, removed.text,
      ]
      .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
      if toggle.accessibilityValue != description { toggle.accessibilityValue = description }
    }

    func idealHeight(width: CGFloat) -> CGFloat {
      let inset = Theme.Spacing.small
      let size = column.systemLayoutSizeFitting(
        CGSize(width: max(0, width - 2 * inset), height: 0),
        withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
      return max(44, ceil(size.height + 2 * inset))
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
      guard let hit = super.hitTest(point, with: event) else { return nil }
      if hit === fileButton || hit.isDescendant(of: fileButton) { return hit }
      return toggle
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      toggle.frame = bounds
      column.frame = bounds.insetBy(dx: Theme.Spacing.small, dy: Theme.Spacing.small)
    }
  }
#endif
