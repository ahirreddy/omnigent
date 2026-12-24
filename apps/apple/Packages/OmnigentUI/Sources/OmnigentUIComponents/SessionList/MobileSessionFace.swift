#if os(iOS)
  import OmnigentPlatform
  import UIKit

  /// Single-line title with optional goal, project, and status; enclosing row handles input.
  final class MobileSessionFaceView: UIView {
    private struct Display: Equatable {
      let labels: SessionRowLabels
      var indicator: SessionActivityContent
      let shared: Bool
      let harness: AgentHarnessImageKey?
      let size: InterfaceTextSize
      let bold: Bool
      let phoneSidebar: Bool
      let trailingHarness: Bool
      let direction: InterfaceDirection
      let branch: Branch?
    }

    private struct Branch: Equatable {
      let continues: Bool
      let rowHeight: CGFloat
      let color: NativeColor

      init?(_ family: SessionRowFamily, in environment: NativeViewContext) {
        guard case .nested(let continues) = family else { return nil }
        self.continues = continues
        rowHeight = max(44, environment.font(.body).lineHeight + 18)
        color = Theme.mutedText.resolve(in: environment).applyingOpacity(0.4)
      }
    }

    private var connector: CAShapeLayer?
    private let harness = UIImageView()
    let title = UILabel()
    var titleEditor: UITextField? {
      didSet {
        oldValue?.removeFromSuperview()
        isUserInteractionEnabled = titleEditor != nil
        title.isHidden = titleEditor != nil
        if let titleEditor {
          addSubview(titleEditor)
          titleEditor.frame = title.frame
        }
      }
    }
    private var goal: MobileSessionCaption?
    private var metadata: MobileSessionCaption?
    private let shared = NativeIcon()
    let indicator = SidebarActivityView()
    private var sizes = Sizes()

    private var accessibilityDescription: SessionRowAccessibilityText?
    private var fixedDate: Date?
    private var liveAge: Date?
    private var tracksAge = false
    private var display: Display?
    private(set) var idealSize = CGSize.zero

    override init(frame: CGRect) {
      super.init(frame: frame)
      isUserInteractionEnabled = false
      isAccessibilityElement = true
      accessibilityTraits = .staticText
      title.lineBreakMode = .byTruncatingTail
      harness.contentMode = .scaleAspectFit
      addSubview(title)
      addSubview(indicator)
    }

    required init?(coder: NSCoder) { nil }

    func show(
      _ row: SessionRow, labels: SessionRowLabels, now: Date, environment: NativeViewContext
    ) {
      let icon = row.harnessIcon.resolved(
        isActive: SessionRow.isActive(row.session, info: row.info))
      let next = Display(
        labels: labels, indicator: SessionActivityContent(row, now: now, in: environment),
        shared: row.info.isShared,
        harness: icon == .hidden
          ? nil
          : AgentHarnessImageKey(
            identifier: row.info.harness, style: icon,
            scheme: environment.colorScheme, scale: environment.displayScale),
        size: environment.dynamicTypeSize, bold: environment.legibilityWeight == .bold,
        phoneSidebar: environment.hingePosture != .unavailable,
        trailingHarness: environment.isPhoneRecentSession,
        direction: environment.layoutDirection, branch: Branch(row.family, in: environment))
      accessibilityDescription = row.accessibilityDescription(for: row.visibleDetails)
      configureAge(for: row, indicator: next.indicator, active: environment.windowIsActive)
      indicator.symbol.identify(
        row.activityMarker == nil && row.quietIndicator == .muted
          ? "session-row-muted-\(row.session.id)" : nil)
      guard display != next else { return }
      display = next
      let bodyStyle: UIFont.TextStyle = next.phoneSidebar ? .body : .callout
      let caption = environment.font(.caption1)
      let small = environment.font(.caption2)
      title.font =
        next.labels.unread ? environment.font(bodyStyle, weight: .semibold) : environment.font(bodyStyle)
      title.text = labels.title
      title.textColor =
        labels.muted ? .secondaryLabel : (next.phoneSidebar ? PhoneSidebarStyle.ink : .label)
      goal = captionView(goal, showing: labels.goal, font: caption)
      metadata = captionView(metadata, showing: labels.metadata, font: caption)
      applyDirection(environment)
      harness.image = next.harness?.image()
      display(harness, when: harness.image != nil)
      shared.show(symbol: next.shared ? "person.2" : nil, pointSize: small.pointSize)
      display(shared, when: next.shared)
      indicator.show(next.indicator, marker: row.activityMarker)
      indicator.isHidden = next.indicator.isEmpty
      updateMeasuredSize(for: next.branch)
      setNeedsLayout()
    }

    override var accessibilityLabel: String? {
      get { accessibilityDescription?.label(at: fixedDate ?? Date()) ?? super.accessibilityLabel }
      set { super.accessibilityLabel = newValue }
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      updateClockRegistration()
      if tracksAge { refreshAge(at: Date()) }
    }

    private func configureAge(
      for row: SessionRow, indicator: SessionActivityContent, active: Bool
    ) {
      fixedDate = row.now
      if case .age = indicator, fixedDate == nil, active {
        liveAge = row.session.updatedDate
      } else {
        liveAge = nil
      }
      updateClockRegistration()
    }

    private func updateClockRegistration() {
      let active = liveAge != nil && window != nil
      guard active != tracksAge else { return }
      tracksAge = active
      MobileSessionAgeClock.shared.set(self, active: active)
    }

    fileprivate func refreshAge(at date: Date) {
      guard let liveAge, let display,
        case .age(let previous, let fontSize, let bold) = display.indicator
      else { return }
      let age = RelativeTime.short(liveAge, now: date)
      guard age != previous else { return }
      self.display?.indicator = .age(age, fontSize: fontSize, bold: bold)
      indicator.updateAgeText(age)
      updateMeasuredSize(for: display.branch)
      setNeedsLayout()
    }

    private func captionView(
      _ existing: MobileSessionCaption?, showing caption: SessionRowLabels.Caption?, font: UIFont
    ) -> MobileSessionCaption? {
      guard let caption else {
        existing?.removeFromSuperview()
        return nil
      }
      let view = existing ?? MobileSessionCaption()
      display(view, when: true)
      view.show(caption, font: font)
      return view
    }

    private func updateMeasuredSize(for branch: Branch?) {
      let compressed = UIView.layoutFittingCompressedSize
      sizes = Sizes(
        title: title.intrinsicContentSize,
        goal: goal?.systemLayoutSizeFitting(compressed) ?? .zero,
        metadata: metadata?.systemLayoutSizeFitting(compressed) ?? .zero,
        harness: harness.image?.size ?? .zero,
        shared: shared.image?.size ?? .zero,
        indicator: indicator.idealSize)
      var size = sizes.content
      if let branch {
        if connector == nil {
          let shape = CAShapeLayer()
          shape.actions = ["path": NSNull(), "strokeColor": NSNull(), "hidden": NSNull()]
          shape.fillColor = nil
          layer.insertSublayer(shape, at: 0)
          connector = shape
        }
        connector?.strokeColor = branch.color.cgColor
        size.width += SessionFamilyMetrics.step + SessionFamilyMetrics.lead
      }
      connector?.isHidden = branch == nil
      if idealSize != size {
        idealSize = size
        invalidateIntrinsicContentSize()
      }
    }

    override var intrinsicContentSize: CGSize {
      CGSize(width: UIView.noIntrinsicMetric, height: idealSize.height)
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      guard let display else { return }
      let rtl = display.direction == .rightToLeft
      let inset = display.branch == nil ? 0 : SessionFamilyMetrics.step + SessionFamilyMetrics.lead
      func place(_ view: UIView?, at offset: CGFloat, top: CGFloat, size: CGSize) {
        guard let view else { return }
        let width = min(size.width, max(0, bounds.width - offset))
        let originX = rtl ? bounds.maxX - offset - width : bounds.minX + offset
        view.frame = CGRect(x: originX, y: top, width: width, height: size.height)
      }
      func center(_ view: UIView, at offset: CGFloat, size: CGSize) {
        place(view, at: offset, top: bounds.midY - size.height / 2, size: size)
      }
      let trailing = max(inset, bounds.width - sizes.trailingWidth)
      center(
        harness, at: display.trailingHarness ? max(inset, trailing - sizes.leadingWidth) : inset,
        size: sizes.harness)
      center(shared, at: trailing, size: sizes.shared)
      center(indicator, at: max(inset, bounds.width - sizes.indicator.width), size: sizes.indicator)
      let leading = display.trailingHarness ? inset : inset + sizes.leadingWidth
      let width = max(0, trailing - inset - sizes.leadingWidth - (sizes.trailingWidth > 0 ? 4 : 0))
      var top = bounds.midY - sizes.labelsHeight / 2
      for (view, size) in [(title, sizes.title), (goal, sizes.goal), (metadata, sizes.metadata)] {
        guard let view else { continue }
        place(view, at: leading, top: top, size: CGSize(width: width, height: size.height))
        top += size.height + 1
      }
      titleEditor?.frame = title.frame
      guard let branch = display.branch else { return }
      let mark: UIView = harness.image == nil ? title : harness
      let beyond = max(0, (branch.rowHeight - bounds.height) / 2)
      let rect = CGRect(
        x: SessionFamilyMetrics.connectorX, y: bounds.minY - beyond,
        width: SessionFamilyMetrics.connectorEnd - SessionFamilyMetrics.connectorX,
        height: bounds.height + 2 * beyond)
      let transform =
        rtl
        ? CGAffineTransform(translationX: bounds.maxX, y: 0).scaledBy(x: -1, y: 1)
        : CGAffineTransform(translationX: bounds.minX, y: 0)
      connector?.path = SessionFamilyConnector(
        turn: mark.convert(mark.bounds, to: self).midY - rect.minY, continues: branch.continues,
        cornerRadius: SessionFamilyMetrics.connectorRadius
      ).path(in: rect, transform: transform)
    }
  }

  extension MobileSessionFaceView {
    func installTitleEditor(delegate: any UITextFieldDelegate) -> UITextField {
      let editor = UITextField()
      editor.delegate = delegate
      editor.font = title.font
      editor.returnKeyType = .done
      editor.placeholder = String(localized: "Title")
      editor.accessibilityIdentifier = "session-row-rename-field"
      titleEditor = editor
      return editor
    }

    fileprivate struct Sizes {
      var title = CGSize.zero
      var goal = CGSize.zero
      var metadata = CGSize.zero
      var harness = CGSize.zero
      var shared = CGSize.zero
      var indicator = CGSize.zero

      var labelsHeight: CGFloat {
        title.height + (goal.height > 0 ? goal.height + 1 : 0)
          + (metadata.height > 0 ? metadata.height + 1 : 0)
      }

      var leadingWidth: CGFloat { harness.width > 0 ? harness.width + Theme.Spacing.small : 0 }
      var trailingWidth: CGFloat {
        shared.width + indicator.width
          + (shared.width > 0 && indicator.width > 0 ? Theme.Spacing.extraSmall : 0)
      }

      var content: CGSize {
        CGSize(
          width: leadingWidth + max(title.width, goal.width, metadata.width)
            + (trailingWidth > 0 ? trailingWidth + 4 : 0),
          height: max(labelsHeight, harness.height, shared.height, indicator.height))
      }
    }
  }

  /// Attached session rows share one minute timer while their scene is active.
  final class MobileSessionAgeClock: NSObject {
    static let shared = MobileSessionAgeClock()
    private let rows = NSHashTable<MobileSessionFaceView>.weakObjects()
    private var timer: Timer?

    fileprivate func set(_ row: MobileSessionFaceView, active: Bool) {
      if active {
        rows.add(row)
        guard timer == nil else { return }
        let timer = Timer(
          timeInterval: 60, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        timer.tolerance = 4
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
      } else {
        rows.remove(row)
        stopIfEmpty()
      }
    }

    @objc private func tick() { refresh(at: Date()) }

    func refresh(at date: Date) {
      for row in rows.allObjects { row.refreshAge(at: date) }
      stopIfEmpty()
    }

    private func stopIfEmpty() {
      guard rows.anyObject == nil else { return }
      timer?.invalidate()
      timer = nil
    }
  }

  private final class MobileSessionCaption: UIStackView {
    private let symbol = NativeIcon()
    private let label = NativeLabel("", secondary: true, lines: 1)

    override init(frame: CGRect) {
      super.init(frame: frame)
      alignment = .center
      spacing = Theme.Spacing.tiny
      label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      symbol.setContentHuggingPriority(.required, for: .horizontal)
      addArrangedSubview(symbol)
      addArrangedSubview(label)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ caption: SessionRowLabels.Caption?, font: UIFont) {
      isHidden = caption == nil
      label.font = font
      label.value = caption?.text ?? ""
      symbol.show(symbol: caption?.symbol, pointSize: font.pointSize)
      symbol.isHidden = symbol.image == nil
    }
  }

  // MARK: - MobileSessionFamilyDisclosure

  struct MobileSessionFamilyDisclosure {
    let sessionID: String
    let isExpanded: Bool
    let toggle: @MainActor () -> Void

    func configure(_ button: TouchPrimaryActionButton, environment: NativeViewContext) {
      button.isEnabled = environment.isEnabled
      button.contentHorizontalAlignment = .leading
      button.isPointerInteractionEnabled = true
      let label = isExpanded ? "Collapse session family" : "Expand session family"
      button.configureAccessibility(
        id: "session-family-toggle-\(sessionID)", label: label,
        value: isExpanded ? "Expanded" : "Collapsed")
      button.setToolTip(label)
      button.tintColor = Theme.mutedText.resolve(in: environment)
      button.applyDirection(environment)
      let symbol = isExpanded ? "chevron.down" : "chevron.forward"
      button.setImage(NativeImage.symbol(symbol, pointSize: 9, weight: .semibold), for: .normal)
    }
  }
#endif
