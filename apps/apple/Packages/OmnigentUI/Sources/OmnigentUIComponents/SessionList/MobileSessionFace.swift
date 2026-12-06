#if os(iOS)
  import SwiftUI
  import UIKit

  extension SessionRow {
    var usesMobileSessionFace: Bool {
      inlineRename == nil && !isSelecting
    }
  }

  struct MobileSessionFace: UIViewRepresentable {
    let row: SessionRow
    let labels: SessionRowLabels

    func makeUIView(context: Context) -> MobileSessionFaceView { MobileSessionFaceView() }

    func updateUIView(_ view: MobileSessionFaceView, context: Context) {
      view.show(row, labels: labels, now: row.now ?? Date(), environment: context.environment)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: MobileSessionFaceView, context: Context)
      -> CGSize?
    {
      uiView.show(row, labels: labels, now: row.now ?? Date(), environment: context.environment)
      let ideal = uiView.idealSize
      let width = proposal.width.flatMap { $0.isFinite ? max(0, $0) : nil } ?? ideal.width
      return CGSize(width: width, height: ideal.height)
    }
  }

  /// A single-line title with optional goal, project and status. Its enclosing list row handles input.
  final class MobileSessionFaceView: UIView {
    private struct Display: Equatable {
      let labels: SessionRowLabels
      var indicator: MobileSessionIndicator
      let shared: Bool
      let harness: AgentHarnessImageKey?
      let size: DynamicTypeSize
      let bold: Bool
      let phoneSidebar: Bool
      let trailingHarness: Bool
      let direction: LayoutDirection
      let branch: Branch?
    }

    private struct Branch: Equatable {
      let continues: Bool
      let rowHeight: CGFloat
      let color: Color

      init?(_ family: SessionRowFamily, in environment: EnvironmentValues) {
        guard case .nested(let continues) = family else { return nil }
        self.continues = continues
        rowHeight = environment.defaultMinListRowHeight
        color = Theme.mutedText.resolve(in: environment).opacity(0.4)
      }
    }

    private var connector: CAShapeLayer?
    private let harness = UIImageView()
    let title = UILabel()
    private var goal: MobileSessionCaption?
    private var metadata: MobileSessionCaption?
    private let shared = UIImageView()
    let indicator = MobileSessionIndicatorView()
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
      shared.contentMode = .scaleAspectFit
      shared.tintColor = .secondaryLabel
      addSubview(title)
      addSubview(indicator)
    }

    required init?(coder: NSCoder) { nil }

    func show(
      _ row: SessionRow, labels: SessionRowLabels, now: Date, environment: EnvironmentValues
    ) {
      let icon = row.harnessIcon.resolved(
        isActive: SessionRow.isActive(row.session, info: row.info))
      let next = Display(
        labels: labels, indicator: .init(row, now: now, in: environment),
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
      configureAge(for: row, indicator: next.indicator, phase: environment.scenePhase)
      indicator.symbol.accessibilityIdentifier =
        row.activityMarker == nil && row.quietIndicator == .muted
        ? "session-row-muted-\(row.session.id)" : nil
      guard display != next else { return }
      display = next
      let traits = UITraitCollection {
        $0.preferredContentSizeCategory = UIContentSizeCategory(next.size)
        $0.legibilityWeight = next.bold ? .bold : .regular
      }
      let body = UIFont.preferredFont(
        forTextStyle: next.phoneSidebar ? .body : .callout, compatibleWith: traits)
      let caption = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traits)
      let small = UIFont.preferredFont(forTextStyle: .caption2, compatibleWith: traits)
      title.font =
        next.labels.unread
        ? .systemFont(ofSize: body.pointSize, weight: next.bold ? .bold : .semibold) : body
      title.text = labels.title
      title.textColor =
        labels.muted ? .secondaryLabel : (next.phoneSidebar ? PhoneSidebarStyle.ink : .label)
      goal = captionView(goal, showing: labels.goal, font: caption)
      metadata = captionView(metadata, showing: labels.metadata, font: caption)
      semanticContentAttribute =
        next.direction == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      harness.image = next.harness?.image()
      attach(harness, visible: harness.image != nil)
      shared.image =
        next.shared
        ? UIImage(
          systemName: "person.2", withConfiguration: UIImage.SymbolConfiguration(font: small)) : nil
      attach(shared, visible: next.shared)
      indicator.show(next.indicator, caption: caption, small: small, bold: next.bold)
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
      for row: SessionRow, indicator: MobileSessionIndicator, phase: ScenePhase
    ) {
      fixedDate = row.now
      if case .age = indicator, fixedDate == nil, phase == .active {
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
      guard let liveAge, let display, case .age(let previous) = display.indicator else { return }
      let age = RelativeTime.short(liveAge, now: date)
      guard age != previous else { return }
      self.display?.indicator = .age(age)
      indicator.ageLabel.text = age
      updateMeasuredSize(for: display.branch)
      setNeedsLayout()
    }

    private func attach(_ view: UIView, visible: Bool) {
      if visible {
        if view.superview == nil { addSubview(view) }
      } else {
        view.removeFromSuperview()
      }
    }

    private func captionView(
      _ existing: MobileSessionCaption?, showing caption: SessionRowLabels.Caption?, font: UIFont
    ) -> MobileSessionCaption? {
      guard let caption else {
        existing?.removeFromSuperview()
        return nil
      }
      let view = existing ?? MobileSessionCaption()
      attach(view, visible: true)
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
        indicator: indicator.measuredSize)
      var size = sizes.content
      if let branch {
        if connector == nil {
          let shape = CAShapeLayer()
          shape.actions = ["path": NSNull(), "strokeColor": NSNull(), "hidden": NSNull()]
          shape.fillColor = nil
          layer.insertSublayer(shape, at: 0)
          connector = shape
        }
        connector?.strokeColor = UIColor(branch.color).cgColor
        size.width += SessionFamilyMetrics.step + SessionFamilyMetrics.lead
      }
      connector?.isHidden = branch == nil
      if idealSize != size {
        idealSize = size
        invalidateIntrinsicContentSize()
      }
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
      let labels: [(UIView?, CGSize)] = [
        (title, sizes.title), (goal, sizes.goal), (metadata, sizes.metadata),
      ]
      for (view, size) in labels {
        guard let view else { continue }
        place(view, at: leading, top: top, size: CGSize(width: width, height: size.height))
        top += size.height + 1
      }
      guard let branch = display.branch else { return }
      let mark: UIView = harness.image == nil ? title : harness
      let beyond = max(0, (branch.rowHeight - bounds.height) / 2)
      let rect = CGRect(
        x: SessionFamilyMetrics.connectorX, y: bounds.minY - beyond,
        width: SessionFamilyMetrics.connectorEnd - SessionFamilyMetrics.connectorX,
        height: bounds.height + 2 * beyond)
      let path = SessionFamilyConnector(
        turn: mark.convert(mark.bounds, to: self).midY - rect.minY, continues: branch.continues,
        cornerRadius: SessionFamilyMetrics.connectorRadius
      ).path(in: rect)
      let transform =
        rtl
        ? CGAffineTransform(translationX: bounds.maxX, y: 0).scaledBy(x: -1, y: 1)
        : CGAffineTransform(translationX: bounds.minX, y: 0)
      connector?.path = path.applying(transform).cgPath
    }
  }

  extension MobileSessionFaceView {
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
    private let symbol = UIImageView()
    private let label = UILabel()

    override init(frame: CGRect) {
      super.init(frame: frame)
      alignment = .center
      spacing = Theme.Spacing.tiny
      label.textColor = .secondaryLabel
      label.lineBreakMode = .byTruncatingTail
      label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      symbol.tintColor = .secondaryLabel
      symbol.contentMode = .scaleAspectFit
      symbol.setContentHuggingPriority(.required, for: .horizontal)
      addArrangedSubview(symbol)
      addArrangedSubview(label)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ caption: SessionRowLabels.Caption?, font: UIFont) {
      isHidden = caption == nil
      label.font = font
      label.text = caption?.text
      symbol.image = caption?.symbol.flatMap {
        UIImage(systemName: $0, withConfiguration: UIImage.SymbolConfiguration(font: font))
      }
      symbol.isHidden = symbol.image == nil
    }
  }
#endif
