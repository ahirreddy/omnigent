import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
  typealias TranscriptTableShellCell = TranscriptShellCell
  typealias TranscriptShellHeader = TranscriptTableShellHeader
#else
  import UIKit
  typealias TranscriptCollectionShellView = TranscriptShellCell
  typealias TranscriptShellHeader = TranscriptCollectionShellHeader
#endif

/// Standalone tool call cell in live or historical chat. The expanded body is retained across toggles.
final class TranscriptShellCell: TranscriptNativeCellView, TranscriptFlashRow {
  let style: TranscriptNativeTextStyle
  private let disclosures: TranscriptDisclosures
  let header = TranscriptShellHeader()
  private let grouped: Bool
  private var entry: ToolEntry?
  private var presentation: TranscriptShellPresentation?
  private var diff: (summary: DiffSummary, isInput: Bool)?
  private var styleSerial = -1
  private var nativeDetails: TranscriptToolDetails?
  private var clock: Task<Void, Never>?
  private(set) var shown: TranscriptTableShown?
  var kind: TranscriptTableCellKind? { .native(.tools) }
  var flashView: NativeView?
  var flashingRowID: String?
  var flashFading: Task<Void, Never>?
  var flashFrame: CGRect {
    CGRect(
      x: header.frame.minX, y: 0, width: header.frame.width,
      height: max(0, idealHeight - Theme.Spacing.row)
    ).insetBy(dx: -Theme.Spacing.small, dy: -Theme.Spacing.small)
  }

  #if os(iOS)
    private let details = TranscriptCollectionHostedContent()
  #endif

  init(
    style: TranscriptNativeTextStyle, disclosures: TranscriptDisclosures, grouped: Bool = false
  ) {
    self.style = style
    self.disclosures = disclosures
    self.grouped = grouped
    super.init(frame: .zero)
    configureAccessibility(role: .group)
    header.toggle.setPrimaryAction(target: self, action: #selector(toggleDetails))
    installCopyMenu()
    addSubview(header)
  }

  #if os(macOS)
    convenience init(
      style: TranscriptTableTextStyle, folds: TranscriptTableFolds, grouped: Bool = false
    ) {
      self.init(style: style, disclosures: folds.disclosures, grouped: grouped)
    }
  #endif

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
    guard let entry = row.toolExecution else { return }
    show(entry, as: .init(id: row.id, version: version, width: width))
  }

  func show(_ entry: ToolEntry, as next: TranscriptTableShown) {
    let open = disclosures.madeChoice(entry.disclosureKey) ?? false
    guard shown != next || styleSerial != style.serial || open != header.expanded else { return }
    if shown?.id != next.id
      || (shown?.version != next.version && (!grouped || self.entry != entry))
    {
      if self.entry?.id != entry.id { closeNativeDetails() }
      self.entry = entry
      diff = entry.cardDiff
      presentation = TranscriptShellPresentation(entry, diff: diff?.summary)
      updateCopyMenu(for: entry)
    }
    guard let presentation else { return }
    shown = next
    styleSerial = style.serial
    identify("tool-\(entry.id)")
    header.fileIdentifier = "tool-file-\(entry.id)"
    header.show(
      presentation, style: style, expanded: open, identifier: "tool-toggle-\(entry.id)",
      tooltip: entry.primary?.activity?.title)
    updateTime()
    updateDetails()
    if !grouped { showFlash(style.environment.values?.transcriptFocus?.flashedRowID) }
    updateClock()
  }

  @objc private func toggleDetails() {
    guard let entry else { return }
    let next = !header.expanded
    disclosures.choice(entry.disclosureKey).isExpanded = next
    header.expanded = next
    updateDetails()
    notifyRowSizeChanged()
  }

  private func updateDetails() {
    guard let entry, let shown else { return }
    let width = style.toolCardMetrics(width: shown.width, grouped: grouped).columnWidth
    if header.expanded {
      if showHostedDetailsIfNeeded(entry, width: width) {
        placeContent()
        return
      }
      let view = nativeDetails ?? TranscriptToolDetails(style: style, disclosures: disclosures)
      if nativeDetails == nil {
        nativeDetails = view
        view.sizeChanged = { [weak self] in self?.resizeDetails() }
      }
      if !view.isMountedInSuperview { addSubview(view) }
      view.show(entry, diff: diff, width: width, styleSerial: style.serial)
    } else {
      nativeDetails?.removeFromSuperview()
      closeHostedDetails()
    }
    placeContent()
  }

  private func closeNativeDetails() {
    nativeDetails?.removeFromSuperview()
    nativeDetails = nil
  }

  private func resizeDetails() {
    let previous = idealHeight
    placeContent()
    if abs(idealHeight - previous) >= 0.5 { notifyRowSizeChanged() }
  }

  private func placeContent() {
    guard let shown else { return }
    let metrics = style.toolCardMetrics(width: shown.width, grouped: grouped)
    let headerHeight = header.idealHeight(width: metrics.columnWidth) + headerBottomExtra
    header.frame = CGRect(
      x: metrics.columnX, y: 0, width: metrics.columnWidth, height: headerHeight)
    var bottom = header.frame.maxY
    if header.expanded {
      if let nativeDetails {
        nativeDetails.frame = CGRect(
          x: metrics.columnX, y: bottom, width: metrics.columnWidth,
          height: nativeDetails.idealHeight)
        bottom = nativeDetails.frame.maxY
      } else {
        bottom += placeHostedDetails(
          at: CGPoint(x: metrics.columnX, y: bottom), width: metrics.columnWidth)
      }
    }
    idealHeight = ceil(bottom + (grouped ? 0 : Theme.Spacing.row))
    if flashingRowID != nil { flashView?.frame = flashFrame }
  }

  override func attachmentChanged() {
    if !isAttachedToWindow, !header.expanded { nativeDetails = nil }
    updateClock()
  }

  private func updateTime() {
    guard let entry else { return }
    header.setDuration(entry.executionTime(at: Date()))
  }

  private func updateClock() {
    guard isAttachedToWindow, let entry, entry.isRunning, entry.call?.createdAt != nil else {
      clock?.cancel()
      clock = nil
      return
    }
    guard clock == nil else { return }
    updateTime()
    clock = Task { [weak self] in
      while !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(1)) } catch { return }
        self?.updateTime()
      }
    }
  }
}

#if os(macOS)
  extension TranscriptShellCell {
    fileprivate var headerBottomExtra: CGFloat { grouped ? Theme.Spacing.tiny : 0 }

    fileprivate func installCopyMenu() {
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

    fileprivate func updateCopyMenu(for entry: ToolEntry) {
      menu?.items.first?.isEnabled = entry.call != nil
      menu?.items.last?.isEnabled = entry.result != nil
    }

    @objc private func copyInput() {
      if let input = entry?.inputToCopy { Pasteboard.copy(input) }
    }

    @objc private func copyOutput() {
      if let output = entry?.outputToCopy { Pasteboard.copy(output) }
    }

    fileprivate func showHostedDetailsIfNeeded(_: ToolEntry, width _: CGFloat) -> Bool { false }
    fileprivate func closeHostedDetails() {}
    fileprivate func placeHostedDetails(at _: CGPoint, width _: CGFloat) -> CGFloat { 0 }
  }
#else
  extension TranscriptShellCell {
    fileprivate var headerBottomExtra: CGFloat { 0 }
    fileprivate func installCopyMenu() {}

    fileprivate func updateCopyMenu(for entry: ToolEntry) {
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

    fileprivate func showHostedDetailsIfNeeded(_ entry: ToolEntry, width: CGFloat) -> Bool {
      guard style.environment.values == nil else {
        details.close()
        return false
      }
      closeNativeDetails()
      let root = TranscriptShellDetails(
        entry: entry, diff: diff, width: width, environment: style.environment,
        disclosures: disclosures)
      details.show(root, in: self) { [weak self] in self?.resizeDetails() }
      return true
    }

    fileprivate func closeHostedDetails() { details.close() }

    fileprivate func placeHostedDetails(at origin: CGPoint, width: CGFloat) -> CGFloat {
      details.place(at: origin, width: width)
      return details.height
    }
  }
#endif

// MARK: - Platform Tool Headers

#if os(macOS)
  /// Timed macOS tool disclosure with lightweight cell-drawn metadata and an actionable file link.
  final class TranscriptTableShellHeader: TranscriptFlippedView {
    private var operand: TranscriptToolFileButton?
    var fileIdentifier: String? {
      didSet { operand?.identify(fileIdentifier) }
    }
    var fileButton: TranscriptToolFileButton {
      if let operand { return operand }
      let button = TranscriptToolFileButton(frame: .zero)
      button.identify(fileIdentifier)
      button.menu = toggle.menu
      addSubview(button)
      operand = button
      return button
    }
    private var rtl = false
    let toggle = TranscriptMessageActionButton()
    let command = TranscriptToolHeaderLabel(textCell: "")
    let elapsed = TranscriptToolHeaderLabel(textCell: "")
    private let icon = TranscriptToolHeaderSymbol(imageCell: nil)
    private let status = TranscriptToolHeaderSymbol(imageCell: nil)
    private let chevron = TranscriptToolHeaderSymbol(imageCell: nil)
    private var suffix: TranscriptToolHeaderLabel?
    private var added: TranscriptToolHeaderLabel?
    private var removed: TranscriptToolHeaderLabel?
    private var subtitle: TranscriptToolHeaderLabel?
    private var subtitleText = ""
    private var subtitleFont: NSFont = .systemFont(ofSize: 12)
    private var stateLabel = ""

    var expanded = false {
      didSet {
        subtitle = field(expanded ? subtitleText : "", reusing: subtitle, font: subtitleFont)
        toggle.setAccessibilityValue(expanded ? "Expanded" : "Collapsed")
        chevron.show(
          expanded ? "chevron.down" : (rtl ? "chevron.left" : "chevron.right"),
          tint: .tertiaryLabelColor)
        needsDisplay = true
        needsLayout = true
      }
    }

    init() {
      super.init(frame: .zero)
      for field in [command, elapsed] {
        field.textColor = .secondaryLabelColor
        field.lineBreakMode = .byTruncatingTail
        field.usesSingleLineMode = true
      }
      let caption = NSFont.preferredFont(forTextStyle: .caption1).pointSize
      elapsed.font = .monospacedDigitSystemFont(ofSize: caption, weight: .regular)
      toggle.title = ""
      toggle.isBordered = false
      addSubview(toggle)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func field(_ text: String, reusing existing: TranscriptToolHeaderLabel?, font: NSFont)
      -> TranscriptToolHeaderLabel?
    {
      guard !text.isEmpty else {
        existing?.stringValue = ""
        existing?.isHidden = true
        return existing
      }
      let field = existing ?? TranscriptToolHeaderLabel(textCell: "")
      if existing == nil {
        field.lineBreakMode = .byTruncatingTail
        field.usesSingleLineMode = true
        field.textColor = .secondaryLabelColor
      }
      field.isHidden = false
      field.stringValue = text
      field.font = font
      return field
    }

    func show(
      _ presentation: TranscriptShellPresentation, style: TranscriptTableTextStyle,
      expanded: Bool, identifier: String, tooltip: String?
    ) {
      let title = presentation.title
      let code = style.style?.code ?? MessageCodeFont()
      let codeFont = code.font(size: 12, weight: code.isHeavier ? .medium : .regular)
      command.font =
        title.body.hasPrefix("$ ")
        ? codeFont
        : .systemFont(
          ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize, weight: .medium)
      subtitleFont = codeFont
      subtitleText = presentation.subtitle
      let caption = NSFont.preferredFont(forTextStyle: .caption1).pointSize
      let digits = NSFont.monospacedDigitSystemFont(ofSize: caption, weight: .medium)
      suffix = field(
        title.lineCountLabel ?? "", reusing: suffix, font: .systemFont(ofSize: caption))
      added = field(presentation.added, reusing: added, font: digits)
      removed = field(
        presentation.failureCount ?? presentation.removed, reusing: removed, font: digits)
      let values = style.environment.values ?? NativeViewContext()
      showStatus(presentation, values: values)
      rtl = values.layoutDirection == .rightToLeft
      self.expanded = expanded
      toggle.hoverColor = style.palette?.hover
      toggle.toolTip = tooltip
      toggle.identify(identifier)
      let display: (ToolFileAction?) -> Void = { [weak self] file in
        guard let self else { return }
        command.stringValue = file?.verb ?? title.body
        toggle.setAccessibilityLabel(file.map { "\($0.verb) \($0.path)" } ?? title.label)
        needsLayout = true
        needsDisplay = true
      }
      if operand != nil || (title.file != nil && values.workspaceFileLinks != nil) {
        fileButton.show(
          title, links: values.workspaceFileLinks, font: command.font ?? .systemFont(ofSize: 12),
          changed: display)
      } else {
        display(nil)
      }
    }

    private func showStatus(_ presentation: TranscriptShellPresentation, values: NativeViewContext)
    {
      let state = presentation.status
      stateLabel = presentation.failureCount == nil ? String(localized: state.label) : ""
      icon.show(
        presentation.symbol,
        tint: state == .failed ? Theme.failure.resolve(in: values) : .secondaryLabelColor)
      status.isHidden = presentation.failureCount != nil
      status.show(
        state.symbol,
        tint: state == .failed
          ? Theme.failure.resolve(in: values)
          : (state == .completed ? .tertiaryLabelColor : .secondaryLabelColor))
      added?.textColor = ThemeColor.diffAdded.resolve(in: values)
      removed?.textColor =
        (presentation.failureCount == nil ? ThemeColor.diffRemoved : Theme.failure)
        .resolve(in: values)
    }

    func setDuration(_ duration: String?) {
      let text = duration ?? ""
      if elapsed.stringValue != text {
        elapsed.stringValue = text
        needsLayout = true
        needsDisplay = true
      }
      toggle.setAccessibilityHelp(
        (["Shows details", stateLabel, text, added?.stringValue ?? "", removed?.stringValue ?? ""])
          .filter { !$0.isEmpty }.joined(separator: ", "))
    }

    private var lineHeight: CGFloat {
      ceil(max(command.cellSize.height, elapsed.cellSize.height, Theme.Control.icon))
    }

    private var showsSubtitle: Bool { expanded && !subtitleText.isEmpty }

    var idealHeight: CGFloat {
      lineHeight + 2 * Theme.Spacing.small
        + (showsSubtitle ? Theme.Spacing.tiny + ceil(subtitle?.cellSize.height ?? 0) : 0)
    }

    func idealHeight(width _: CGFloat) -> CGFloat { idealHeight }

    override func layout() {
      super.layout()
      toggle.frame = bounds
      let gap = Theme.Spacing.small
      let top = gap
      let height = lineHeight
      let iconWidth = Theme.Control.icon
      let leading = iconWidth + 2 * gap
      icon.frame = CGRect(x: gap, y: top, width: iconWidth, height: height)
      var right = max(leading, bounds.width - gap)
      func trailing(width: CGFloat) -> CGRect {
        let fitted = min(width, max(0, right - leading))
        let frame = CGRect(x: right - fitted, y: top, width: fitted, height: height)
        right -= fitted + gap
        return frame
      }
      chevron.frame = trailing(width: 10)
      if !status.isHidden { status.frame = trailing(width: 14) }
      elapsed.isHidden = elapsed.stringValue.isEmpty
      for label in [removed, added, elapsed].compactMap({ $0 }) where !label.isHidden {
        label.frame = trailing(width: ceil(label.cellSize.width))
      }
      let available = max(0, right - leading)
      let suffixWidth =
        suffix.flatMap { $0.isHidden ? nil : min(available, ceil($0.cellSize.width)) } ?? 0
      let commandWidth = min(
        max(0, available - suffixWidth - (suffixWidth == 0 ? 0 : gap)),
        ceil(command.cellSize.width))
      command.frame = CGRect(x: leading, y: top, width: commandWidth, height: height)
      suffix?.frame = CGRect(
        x: command.frame.maxX + gap, y: top, width: suffixWidth, height: height)
      if let fileButton = operand, !fileButton.isHidden {
        let start = command.frame.maxX + gap
        let fileWidth = min(max(0, right - start), ceil(fileButton.intrinsicContentSize.width))
        fileButton.frame = CGRect(x: start, y: top, width: fileWidth, height: height)
      }
      if showsSubtitle, let subtitle {
        subtitle.frame = CGRect(
          x: leading, y: top + height + Theme.Spacing.tiny, width: available,
          height: ceil(subtitle.cellSize.height))
      }
      if rtl { mirrorFrames() }
      needsDisplay = true
    }

    private func mirrorFrames() {
      for field in labels where !field.isHidden {
        field.frame.origin.x = bounds.width - field.frame.maxX
      }
      for item in [icon, status, chevron] { item.frame.origin.x = bounds.width - item.frame.maxX }
      if let operand, !operand.isHidden {
        operand.frame.origin.x = bounds.width - operand.frame.maxX
      }
    }

    private var labels: [TranscriptToolHeaderLabel] {
      [command, elapsed, suffix, added, removed, subtitle].compactMap { $0 }
    }

    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      for field in labels where !field.isHidden && dirtyRect.intersects(field.frame) {
        field.paint(in: self)
      }
      for item in [icon, status, chevron] where !item.isHidden && dirtyRect.intersects(item.frame) {
        item.draw(withFrame: item.frame, in: self)
      }
    }
  }
#else
  /// Timed iOS tool disclosure whose metadata moves to a second line at accessibility text sizes.
  final class TranscriptCollectionShellHeader: UIView {
    let toggle = TouchPrimaryActionButton(type: .custom)
    let fileButton = TranscriptToolFileButton(frame: .zero)
    private let column = UIStackView()
    private let commandLine = UIStackView()
    private let metadata = UIStackView()
    private let icon = NativeIcon()
    private let command = NativeLabel("", secondary: true, lines: 1)
    private let suffix = NativeLabel("", secondary: true, lines: 1)
    private let elapsed = NativeLabel("", secondary: true, lines: 1)
    private let added = NativeLabel("", secondary: true, lines: 1)
    private let removed = NativeLabel("", secondary: true, lines: 1)
    private let status = NativeIcon()
    private let chevron = NativeIcon(tintColor: .tertiaryLabel)
    private let subtitle = NativeLabel("", secondary: true, lines: 1)
    private var stateLabel = ""
    private var subtitleText = ""
    private var chevronConfig = UIImage.SymbolConfiguration(font: .preferredFont(forTextStyle: .caption1))

    var fileIdentifier: String? {
      get { fileButton.accessibilityIdentifier }
      set { fileButton.accessibilityIdentifier = newValue }
    }

    var expanded = false {
      didSet {
        guard expanded != oldValue else { return }
        subtitle.isHidden = !expanded || subtitleText.isEmpty
        chevron.image = UIImage(
          systemName: expanded ? "chevron.down" : "chevron.forward",
          withConfiguration: chevronConfig)
        setDuration(elapsed.text)
      }
    }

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
        field.setContentCompressionResistancePriority(.required, for: .horizontal)
      }
      command.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      subtitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      suffix.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
      for image in [icon, status, chevron] {
        image.setContentCompressionResistancePriority(.required, for: .horizontal)
      }
      for view in [elapsed, added, removed, status] as [UIView] {
        metadata.addArrangedSubview(view)
      }
      let spacer = UIView()
      spacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
      for view in [icon, command, fileButton, suffix, spacer, metadata, chevron] as [UIView] {
        commandLine.addArrangedSubview(view)
      }
      column.addArrangedSubview(commandLine)
      column.addArrangedSubview(subtitle)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show(
      _ presentation: TranscriptShellPresentation, style: TranscriptCollectionTextStyle,
      expanded: Bool, identifier: String, tooltip _: String? = nil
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
        field.font = .monospacedDigit(size: style.captionFont.pointSize)
      }
      suffix.text = presentation.title.lineCountLabel
      suffix.isHidden = presentation.title.lineCountLabel == nil
      subtitleText = presentation.subtitle
      subtitle.value = presentation.subtitle
      subtitle.isHidden = !expanded || presentation.subtitle.isEmpty
      added.value = presentation.added
      added.isHidden = presentation.added.isEmpty
      removed.text = presentation.failureCount ?? presentation.removed
      removed.isHidden = removed.text?.isEmpty != false
      added.textColor = ThemeColor.diffAdded.resolve(in: values)
      removed.textColor =
        (presentation.failureCount == nil ? ThemeColor.diffRemoved : Theme.failure)
        .resolve(in: values)
      icon.tintColor =
        presentation.status == .failed ? Theme.failure.resolve(in: values) : .secondaryLabel
      status.tintColor =
        switch presentation.status {
        case .failed: Theme.failure.resolve(in: values)
        case .completed: .tertiaryLabel
        case .cancelled, .running: .secondaryLabel
        }
      let config = UIImage.SymbolConfiguration(font: style.captionFont)
      chevronConfig = config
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
      toggle.identify(identifier)
      showTitle(presentation.title, links: values.workspaceFileLinks)
      toggle.accessibilityHint = String(localized: "Shows details")
      setDuration(elapsed.text)
    }

    private func showTitle(_ title: ToolTitle, links: WorkspaceFileLinks?) {
      fileButton.show(title, links: links, font: command.font) { [weak self] file in
        guard let self else { return }
        command.value = file?.verb ?? title.body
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
