#if os(iOS)
  import OmnigentCoreFFI
  import OmnigentPlatform
  import UIKit

  /// The plan's persistent controls and summary above the task rows.
  final class MobileTaskHeaderCell: UITableViewCell {
    private let title = UILabel()
    private let updated = UILabel()
    private let run = UIButton(type: .system)
    private let stopping = UIStackView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let stoppingText = UILabel()
    private let graph = UIButton(type: .system)
    private let menu = UIButton(type: .system)
    private let summary = UILabel()
    private let progress = MobileTaskProgressView()
    private let clock = TaskHeaderClock()
    private var source: InspectorTaskList?
    private var header: TaskHeaderPresentation?
    private var appearance: InspectorTaskAppearance?
    private var rightToLeft = false
    private var enabled = true
    private var bold = false

    private var controls: [UIView] { [title, updated, run, stopping, graph, menu] }
    private var elements: [UIView] { controls + [summary, progress] }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      selectionStyle = .none
      backgroundColor = .clear
      isAccessibilityElement = false
      accessibilityContainerType = .semanticGroup
      title.numberOfLines = 2
      title.accessibilityTraits.insert(.header)
      title.accessibilityIdentifier = "tasks-plan-name"
      updated.numberOfLines = 0
      updated.isHidden = true
      spinner.hidesWhenStopped = false
      spinner.setContentCompressionResistancePriority(.required, for: .horizontal)
      stoppingText.numberOfLines = 0
      stoppingText.text = String(localized: "Stopping…")
      stopping.accessibilityLabel = stoppingText.text
      stopping.addInteraction(
        UIToolTipInteraction(defaultToolTip: String(localized: "Stopping the plan")))
      stopping.spacing = Theme.Spacing.extraSmall
      stopping.alignment = .center
      stopping.addArrangedSubview(spinner)
      stopping.addArrangedSubview(stoppingText)
      stopping.isAccessibilityElement = true
      stopping.accessibilityTraits = .staticText
      stopping.accessibilityIdentifier = "tasks-plan-stopping"
      graph.setImage(UIImage(systemName: "arrow.up.left.and.arrow.down.right"), for: .normal)
      graph.accessibilityIdentifier = "tasks-plan-graph"
      graph.accessibilityLabel = String(localized: "View the plan on the graph")
      graph.toolTip = graph.accessibilityLabel
      graph.addTarget(self, action: #selector(openGraph), for: .primaryActionTriggered)
      run.addTarget(self, action: #selector(performRun), for: .primaryActionTriggered)
      menu.showsMenuAsPrimaryAction = true
      menu.setImage(UIImage(systemName: "ellipsis"), for: .normal)
      menu.accessibilityLabel = String(localized: "Plan actions")
      menu.accessibilityIdentifier = "tasks-plan-menu"
      summary.numberOfLines = 0
      summary.accessibilityIdentifier = "tasks-summary"
      progress.accessibilityIdentifier = "tasks-progress"
      progress.accessibilityContainerType = .semanticGroup
      for view in elements { contentView.addSubview(view) }
      clock.changed = { [weak self] label in
        guard let self else { return }
        updated.text = label
        updated.isHidden = label == nil
        invalidateLayout()
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      clock.update(header?.updatedAt, visible: window != nil)
      updateSpinner()
    }

    override func prepareForReuse() {
      super.prepareForReuse()
      source = nil
      header = nil
      clock.update(nil, visible: false)
      spinner.stopAnimating()
    }

    func show(_ source: InspectorTaskList, environment: NativeViewContext) {
      self.source = source
      let next = source.header
      let look = InspectorTaskAppearance(environment, expanded: false, flashed: false)
      let rtl = environment.layoutDirection == .rightToLeft
      let strip = source.progress
      progress.show(strip, environment: environment)
      clock.update(next.updatedAt, visible: window != nil)
      guard
        next != header || look != appearance || rtl != rightToLeft
          || enabled != environment.isEnabled || bold != (environment.legibilityWeight == .bold)
          || progress.isHidden != strip.segments.isEmpty
      else { return }
      enabled = environment.isEnabled
      bold = environment.legibilityWeight == .bold
      rightToLeft = rtl
      appearance = look
      progress.isHidden = strip.segments.isEmpty
      contentView.semanticContentAttribute = rtl ? .forceRightToLeft : .forceLeftToRight
      title.font = environment.font(.headline)
      title.text = next.planName
      title.isHidden = next.planName == nil
      title.textColor = ThemeColor.primary.resolve(in: environment)
      updated.font = environment.font(.caption1)
      updated.textColor = Theme.secondary.resolve(in: environment)
      stoppingText.font = updated.font
      stoppingText.textColor = updated.textColor
      summary.attributedText = next.summary(in: environment)
      for label in [title, updated, stoppingText, summary] {
        label.textAlignment = rtl ? .right : .left
      }
      configureControls(next)
      header = next
      updateSpinner()
      accessibilityElements = elements.filter { !$0.isHidden }
      invalidateLayout()
    }

    private func invalidateLayout() {
      setNeedsLayout()
      contentView.invalidateIntrinsicContentSize()
    }

    private func updateSpinner() {
      if window != nil && header?.run == .stopping {
        spinner.startAnimating()
      } else {
        spinner.stopAnimating()
      }
    }

    private func configureControls(_ next: TaskHeaderPresentation) {
      run.isHidden = next.run != .stop && next.run != .resume
      stopping.isHidden = next.run != .stopping
      if !run.isHidden && header?.run != next.run {
        let stops = next.run == .stop
        run.setImage(UIImage(systemName: stops ? "stop.fill" : "play.fill"), for: .normal)
        run.accessibilityIdentifier = stops ? "tasks-plan-stop" : "tasks-plan-continue"
        run.accessibilityLabel = stops ? String(localized: "Stop") : String(localized: "Continue")
        run.toolTip =
          stops ? String(localized: "Stop the plan") : String(localized: "Continue the plan")
      }
      graph.isHidden = !next.showsGraph
      menu.isHidden = !next.showsSave
      for button in [run, graph, menu] { button.isEnabled = enabled && !button.isHidden }
      if menu.isHidden {
        menu.menu = nil
      } else if menu.menu == nil || header?.saveDisabledReason != next.saveDisabledReason
        || header?.planName != next.planName
      {
        let reason = next.saveDisabledReason
        let action = UIAction(
          title: String(localized: "Save as workflow…"), image: UIImage(systemName: "flowchart"),
          attributes: reason == nil ? [] : .disabled
        ) { [weak self, plan = next.planName] _ in
          guard let self, menu.isEnabled, header?.planName == plan,
            header?.saveDisabledReason == nil
          else { return }
          source?.saveWorkflow()
        }
        action.subtitle = reason
        action.accessibilityHint = reason
        action.accessibilityIdentifier = "tasks-save-workflow"
        menu.menu = UIMenu(children: [action])
      }
    }

    @objc private func performRun() {
      guard run.isEnabled, let header else { return }
      source?.performRun(header.run)
    }

    @objc private func openGraph() {
      guard graph.isEnabled else { return }
      source?.openGraph()
    }
  }

  extension MobileTaskHeaderCell {
    override func systemLayoutSizeFitting(
      _ targetSize: CGSize, withHorizontalFittingPriority horizontal: UILayoutPriority,
      verticalFittingPriority vertical: UILayoutPriority
    ) -> CGSize {
      CGSize(width: targetSize.width, height: place(width: targetSize.width))
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      place(width: contentView.bounds.width)
    }

    @discardableResult
    private func place(width: CGFloat) -> CGFloat {
      let inset = Theme.Spacing.medium
      let available = max(1, width - 2 * inset)
      let gap = Theme.Spacing.small
      var top = placeControls(width: available, inset: inset)
      if top > inset { top += gap }
      let text = summary.sizeThatFits(CGSize(width: available, height: .greatestFiniteMagnitude))
      summary.frame = CGRect(x: inset, y: top, width: available, height: ceil(text.height))
      var bottom = summary.frame.maxY
      if !progress.isHidden {
        progress.frame = CGRect(x: inset, y: bottom + gap, width: available, height: 14)
        bottom = progress.frame.maxY
      }
      return ceil(bottom + Theme.Spacing.large)
    }

    /// Keep buttons together at the trailing edge. Wrap labels above them when space is tight.
    private func placeControls(width: CGFloat, inset: CGFloat) -> CGFloat {
      let gap = Theme.Spacing.small
      var top = inset
      var end = width
      var lines: [[(UIView, CGSize)]] = []
      for view in controls.reversed() where !view.isHidden {
        func measure(_ limit: CGFloat) -> CGSize {
          if view is UIButton {
            return CGSize(width: min(width, Theme.Control.target), height: Theme.Control.target)
          }
          if view === stopping {
            let icon = spinner.intrinsicContentSize
            let indent = icon.width + stopping.spacing
            let label = stoppingText.sizeThatFits(
              CGSize(width: max(1, limit - indent), height: .greatestFiniteMagnitude))
            return CGSize(
              width: min(limit, indent + ceil(label.width)),
              height: max(icon.height, ceil(label.height)))
          }
          let size = view.sizeThatFits(CGSize(width: limit, height: .greatestFiniteMagnitude))
          return CGSize(width: min(limit, ceil(size.width)), height: ceil(size.height))
        }
        var size = measure(width)
        if view === title, size.width > end, end >= title.font.pointSize * 6 {
          size = measure(end)
        }
        if lines.isEmpty || size.width > end {
          lines.append([])
          end = width
        }
        lines[lines.count - 1].append((view, size))
        end -= size.width + gap
      }
      for line in lines.reversed() {
        if top > inset { top += gap }
        let height = line.map { $0.1.height }.max() ?? 0
        var trailing = width
        for (view, size) in line {
          let start = view === title ? 0 : trailing - size.width
          let left = rightToLeft ? width - start - size.width : start
          view.frame = CGRect(
            x: inset + left, y: top + floor((height - size.height) / 2),
            width: size.width, height: size.height)
          trailing -= size.width + gap
        }
        top += height
      }
      return top
    }
  }

  // MARK: - MobileInspectorTaskCell

  final class MobileInspectorTaskCell: UITableViewCell {
    private let glyph = UIImageView()
    private let number = UILabel()
    private let busy = UIActivityIndicatorView(style: .medium)
    private let name = UILabel()
    private let detail = UILabel()
    private let time = UILabel()
    private let line = UIButton(type: .custom)
    private let history = UIButton(type: .system)
    private let actions = UIButton(type: .system)
    private let card = UIView()
    private var rowAppearance: InspectorTaskAppearance?
    private var row: TaskRowState?
    private var showsMarker = false
    private var previousDetailTick: Date?
    var toggle: (String) -> Void = { _ in }
    var perform: (String, TaskMenuAction) -> Void = { _, _ in }
    var open: (String) -> Void = { _ in }

    var interval: TimeInterval? {
      guard let row else { return nil }
      if row.runningSince != nil && row.endedDate == nil { return 1 }
      if case .started = row.detail { return 30 }
      return nil
    }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      selectionStyle = .none
      backgroundColor = .clear
      contentView.backgroundColor = .clear
      card.layer.cornerRadius = Theme.Radius.small
      name.numberOfLines = 0
      detail.numberOfLines = 3
      for label in [name, detail, time] { label.adjustsFontForContentSizeCategory = true }
      glyph.contentMode = .scaleAspectFit
      busy.hidesWhenStopped = true
      number.textAlignment = .center
      number.adjustsFontSizeToFitWidth = true
      number.font = .preferredFont(forTextStyle: .caption2)
      number.minimumScaleFactor = 0.5
      number.layer.cornerRadius = 9
      number.layer.borderWidth = 1
      actions.setImage(UIImage(systemName: "ellipsis"), for: .normal)
      actions.showsMenuAsPrimaryAction = true
      history.addTarget(self, action: #selector(toggleHistory), for: .touchUpInside)
      line.addTarget(self, action: #selector(openChat), for: .touchUpInside)
      assemble()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func symbolView() -> UIView {
      let symbol = UIView()
      for view in [glyph, number, busy] as [UIView] {
        view.isAccessibilityElement = false
        view.translatesAutoresizingMaskIntoConstraints = false
        symbol.addSubview(view)
        NSLayoutConstraint.activate([
          view.centerXAnchor.constraint(equalTo: symbol.centerXAnchor),
          view.topAnchor.constraint(equalTo: symbol.topAnchor, constant: 2),
          view.widthAnchor.constraint(equalToConstant: 18),
          view.heightAnchor.constraint(equalToConstant: 18),
        ])
      }
      symbol.widthAnchor.constraint(equalToConstant: 18).isActive = true
      symbol.heightAnchor.constraint(equalToConstant: 20).isActive = true
      return symbol
    }

    private func assemble() {
      let labels = UIStackView(arrangedSubviews: [name, detail])
      labels.axis = .vertical
      labels.spacing = 1
      time.setContentHuggingPriority(.required, for: .horizontal)
      time.setContentCompressionResistancePriority(.required, for: .horizontal)
      let text = UIStackView(arrangedSubviews: [symbolView(), labels, time])
      text.spacing = Theme.Spacing.medium
      text.alignment = .top
      text.isUserInteractionEnabled = false
      text.translatesAutoresizingMaskIntoConstraints = false
      line.addSubview(text)
      let controls = UIStackView(arrangedSubviews: [line, actions, history])
      controls.spacing = Theme.Spacing.extraSmall
      controls.alignment = .top
      controls.translatesAutoresizingMaskIntoConstraints = false
      card.translatesAutoresizingMaskIntoConstraints = false
      card.addSubview(controls)
      contentView.addSubview(card)
      let inset = Theme.Spacing.extraSmall
      NSLayoutConstraint.activate([
        card.leadingAnchor.constraint(
          equalTo: contentView.leadingAnchor, constant: Theme.Spacing.medium),
        card.trailingAnchor.constraint(
          equalTo: contentView.trailingAnchor, constant: -Theme.Spacing.medium),
        card.topAnchor.constraint(equalTo: contentView.topAnchor),
        card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        controls.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: inset),
        controls.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -inset),
        controls.topAnchor.constraint(equalTo: card.topAnchor, constant: inset),
        controls.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -inset),
        text.leadingAnchor.constraint(equalTo: line.leadingAnchor),
        text.trailingAnchor.constraint(equalTo: line.trailingAnchor),
        text.topAnchor.constraint(equalTo: line.topAnchor),
        text.bottomAnchor.constraint(equalTo: line.bottomAnchor),
        line.heightAnchor.constraint(greaterThanOrEqualToConstant: 22),
      ])
      for button in [actions, history] {
        let width = button.widthAnchor.constraint(equalToConstant: 36)
        width.priority = .defaultHigh
        width.isActive = true
        button.heightAnchor.constraint(equalToConstant: 36).isActive = true
      }
    }

    func show(
      _ row: TaskRowState, expanded: Bool, flashed: Bool, hasMarker: Bool? = nil,
      in environment: NativeViewContext
    ) {
      let nextMarker = hasMarker ?? (row.markerRowID != nil)
      let nextAppearance = InspectorTaskAppearance(
        environment, expanded: expanded, flashed: flashed)
      guard self.row != row || rowAppearance != nextAppearance || showsMarker != nextMarker else {
        return
      }
      rowAppearance = nextAppearance
      self.row = row
      showsMarker = nextMarker
      card.backgroundColor = row.tint(flashed: flashed).resolve(in: environment)
      let symbol = row.glyph
      glyph.image = symbol.symbol.flatMap { UIImage(systemName: $0) }
      let ink = symbol.tint.resolve(in: environment)
      glyph.tintColor = ink
      number.isHidden = symbol.symbol != nil || row.state == .running
      if !number.isHidden {
        number.text = "\(row.number)"
        number.textColor = ink
        number.layer.borderColor = ink.cgColor
      }
      if row.state == .running { busy.startAnimating() } else { busy.stopAnimating() }
      let size = UIFont.preferredFont(forTextStyle: .callout).pointSize
      name.font = .systemFont(ofSize: size, weight: row.emphasized ? .medium : .regular)
      name.text = row.name
      name.textColor = (row.state == .waiting ? Theme.secondary : ThemeColor.primary).resolve(
        in: environment)
      detail.textColor = Theme.secondary.resolve(in: environment)
      let caption = UIFont.preferredFont(forTextStyle: .caption1)
      detail.font = caption
      time.font = .monospacedDigitSystemFont(ofSize: caption.pointSize, weight: .regular)
      time.textColor = (row.state == .running ? ThemeColor.controlTint : Theme.secondary).resolve(
        in: environment)
      detail.isHidden = row.detail == nil
      let now = Date.now
      showDetail(row.detail, at: now, font: caption, environment: environment)
      updateTime(now)
      showControls(row, expanded: expanded, hasMarker: nextMarker)
    }

    private func showControls(_ row: TaskRowState, expanded: Bool, hasMarker: Bool) {
      line.isUserInteractionEnabled = hasMarker
      line.isAccessibilityElement = true
      line.accessibilityTraits = hasMarker ? .button : .staticText
      line.accessibilityIdentifier = hasMarker ? "tasks-row-show-\(row.id)" : nil
      line.accessibilityHint = hasMarker ? "Show in the chat" : nil
      line.accessibilityValue = row.stateLabel
      history.isHidden = row.isNative
      history.setImage(
        UIImage(systemName: expanded ? "chevron.down" : "chevron.forward"), for: .normal)
      history.accessibilityLabel = "\(expanded ? "Hide" : "Show") \(row.name) history"
      history.accessibilityIdentifier = "tasks-row-history-\(row.id)"
      actions.isHidden = row.menuItem == nil
      actions.accessibilityLabel = "Actions for \(row.name)"
      actions.accessibilityIdentifier = "tasks-row-menu-\(row.id)"
      actions.menu = row.menuItem.map { item in
        UIMenu(children: [
          UIAction(
            title: item.title, image: UIImage(systemName: TaskStyle.symbol(item.kind)),
            identifier: .init("tasks-row-\(item.kind.rawValue)-\(row.id)")
          ) { [weak self] _ in self?.perform(row.id, item.kind) }
        ])
      }
      accessibilityIdentifier = "tasks-row-\(row.id)"
      accessibilityElements = [line, actions, history].filter { !$0.isHidden }
      updateAccessibility()
    }

    private func showDetail(
      _ detailLine: TaskDetailLine?, at now: Date, font: UIFont, environment: NativeViewContext
    ) {
      guard let words = detailLine?.words(at: now) else {
        detail.text = nil
        return
      }
      let result = NSMutableAttributedString(string: "")
      if let lead = words.lead {
        result.append(
          NSAttributedString(
            string: lead,
            attributes: [
              .font: UIFont.systemFont(ofSize: font.pointSize, weight: .medium),
              .foregroundColor: words.tint.map { $0.resolve(in: environment) } ?? detail
                .textColor ?? .secondaryLabel,
            ]))
      }
      result.append(NSAttributedString(string: words.rest, attributes: [.font: font]))
      detail.attributedText = result
      previousDetailTick = now
    }

    func tick(_ now: Date) {
      guard let row else { return }
      updateTime(now)
      if case .started = row.detail, abs(previousDetailTick?.timeIntervalSince(now) ?? 30) >= 30 {
        detail.text = row.detail?.words(at: now).rest
        previousDetailTick = now
      }
      updateAccessibility()
    }

    private func updateTime(_ now: Date) {
      let value = row?.timestamp(at: now)
      if time.text != value { time.text = value }
      time.isHidden = value == nil
    }

    private func updateAccessibility() {
      line.accessibilityLabel = [row?.name, detail.text, time.text].compactMap(\.self).joined(
        separator: ", ")
    }
    @objc private func toggleHistory() { if let id = row?.id { toggle(id) } }
    @objc private func openChat() { if let id = row?.id { open(id) } }
  }

  // MARK: - MobileTaskProgressStrip

  struct MobileTaskProgressStrip: NativeControlConfiguration {
    let source: TaskProgressStrip

    typealias Coordinator = Void
    typealias Control = MobileTaskProgressView
    func makeControl(context: Context) -> MobileTaskProgressView { MobileTaskProgressView() }

    func refresh(_ view: MobileTaskProgressView, context: Context) {
      view.show(source, environment: context.environment)
    }
  }

  final class MobileTaskProgressView: UIView {
    private(set) var buttons: [MobileTaskProgressButton] = []
    private var source: TaskProgressStrip?
    private var rightToLeft = false

    func show(_ next: TaskProgressStrip, environment: NativeViewContext) {
      source = next
      let rtl = environment.layoutDirection == .rightToLeft
      if rightToLeft != rtl {
        rightToLeft = rtl
        setNeedsLayout()
      }
      if !buttons.elementsEqual(next.segments, by: { $0.segment?.id == $1.id }) {
        var available: [String: MobileTaskProgressButton] = [:]
        for button in buttons {
          if let id = button.segment?.id {
            available.updateValue(button, forKey: id)?.removeFromSuperview()
          }
        }
        buttons = next.segments.map { segment in
          if let button = available.removeValue(forKey: segment.id) { return button }
          let button = MobileTaskProgressButton(frame: .zero)
          button.addAction(
            UIAction { [weak self, weak button] _ in
              if let id = button?.segment?.id { self?.source?.open(id) }
            }, for: .primaryActionTriggered)
          addSubview(button)
          return button
        }
        for button in available.values { button.removeFromSuperview() }
        accessibilityElements = buttons
        setNeedsLayout()
      }
      var colors: [TaskState: UIColor] = [:]
      for (segment, button) in zip(next.segments, buttons) {
        let tint =
          colors[segment.state]
          ?? TaskStyle.segment(segment.state).resolve(in: environment)
        colors[segment.state] = tint
        button.show(
          segment, source: next, tint: tint, enabled: environment.isEnabled
        ) { [weak self] in
          self?.source?.perform?(segment.id, $0)
        }
      }
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      guard let source else { return }
      for (index, button) in buttons.enumerated() {
        let frame = source.frame(at: index, in: bounds, rightToLeft: rightToLeft)
        if button.frame != frame { button.frame = frame }
      }
    }
  }

  final class MobileTaskProgressButton: UIButton {
    private(set) var segment: TaskProgressSegment?
    private var count = 0
    private var fill = UIColor.clear

    func show(
      _ segment: TaskProgressSegment, source: TaskProgressStrip, tint: UIColor,
      enabled: Bool, perform: @escaping (TaskMenuAction) -> Void
    ) {
      let identifier = "\(source.prefix)-\(segment.id)"
      let count = source.segments.count
      let action = source.perform != nil ? segment.action : nil
      if self.segment != segment || accessibilityIdentifier != identifier || self.count != count
        || (menu != nil) != (action != nil)
      {
        self.segment = segment
        self.count = count
        accessibilityIdentifier = identifier
        accessibilityLabel = segment.label
        toolTip = segment.help(count: count)
        if let action {
          menu = UIMenu(children: [
            UIAction(title: action.title, image: UIImage(systemName: TaskStyle.symbol(action.kind)))
            { [weak self] _ in
              guard let self, isEnabled, accessibilityIdentifier == identifier,
                self.segment?.action == action, menu != nil
              else { return }
              perform(action.kind)
            }
          ])
        } else {
          menu = nil
        }
      }
      if isEnabled != enabled { isEnabled = enabled }
      if fill != tint {
        fill = tint
        setNeedsDisplay()
      }
    }

    override var isHighlighted: Bool { didSet { setNeedsDisplay() } }

    override func accessibilityActivate() -> Bool {
      guard isEnabled, segment != nil else { return false }
      sendActions(for: .primaryActionTriggered)
      return true
    }

    override func draw(_ rect: CGRect) {
      let bar = CGRect(x: 0, y: bounds.midY - 3, width: bounds.width, height: 6)
      let path = UIBezierPath(roundedRect: bar, cornerRadius: min(bar.width / 2, 3))
      fill.setFill()
      path.fill()
      if isHighlighted {
        UIColor.label.withAlphaComponent(0.12).setFill()
        path.fill()
      }
    }
  }

  // MARK: - MobileTaskHistoryEvents

  final class MobileTaskHistoryDocument: UIView {
    let content = TaskHistoryEventLayout()
    private var canvases: [Int: TaskHistoryCanvas] = [:]
    private let pageHeight: CGFloat = 384
    private weak var scroll: UIScrollView?
    private var observation: NSKeyValueObservation?
    private var accessible = BoundedCache<Int, TaskHistoryEventElement>(limit: 64)
    private var rtl = false

    override init(frame: CGRect) {
      super.init(frame: frame)
      clipsToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ entries: [TaskHistoryLine], environment: NativeViewContext) {
      let direction = environment.layoutDirection == .rightToLeft
      let changed = content.update(entries, environment: environment)
      guard changed || rtl != direction else { return }
      rtl = direction
      invalidateIntrinsicContentSize()
      setNeedsLayout()
      for canvas in canvases.values { canvas.setNeedsDisplay() }
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      observeViewport()
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      observeViewport()
      positionCanvas()
    }

    private func observeViewport() {
      var ancestor = superview
      while let view = ancestor, !(view is UIScrollView) { ancestor = view.superview }
      let next = window == nil ? nil : ancestor as? UIScrollView
      guard scroll !== next else { return }
      scroll = next
      observation = next?.observe(\.bounds) { [weak self] _, _ in
        MainActor.assumeIsolated { self?.positionCanvas() }
      }
    }

    private func positionCanvas() {
      guard let window else { return }
      let viewport =
        scroll.map { convert($0.bounds, from: $0) } ?? convert(window.bounds, from: window)
      let visible = viewport.intersection(bounds)
      guard !visible.isEmpty, !visible.isNull else { return }
      let first = Int(floor(visible.minY / pageHeight))
      let last = max(first, Int(ceil(visible.maxY / pageHeight)) - 1)
      // Retain adjacent painted pages so reversing a drag can reuse them.
      for (index, canvas) in canvases where index < first - 1 || index > last + 1 {
        canvas.removeFromSuperview()
        canvases.removeValue(forKey: index)
      }
      for index in first...last {
        let canvas: TaskHistoryCanvas
        if let existing = canvases[index] {
          canvas = existing
        } else {
          canvas = TaskHistoryCanvas()
          canvas.document = self
          canvas.isOpaque = false
          canvas.isUserInteractionEnabled = false
          canvas.isAccessibilityElement = false
          canvases[index] = canvas
          addSubview(canvas)
        }
        let origin = CGFloat(index) * pageHeight
        let next = CGRect(
          x: 0, y: origin, width: bounds.width,
          height: min(pageHeight, max(0, bounds.height - origin)))
        if canvas.frame != next {
          canvas.frame = next
          canvas.setNeedsDisplay()
        }
      }
    }

    fileprivate func drawVisible(in region: CGRect) {
      let geometry = content.geometry(width: bounds.width)
      let separatorSize = content.restart.size()
      let gap = Theme.Spacing.small
      for index in geometry.firstVisible(at: region.minY)..<content.lines.count {
        let frame = geometry.frames[index]
        if frame.minY - ceil(separatorSize.height) - gap > region.maxY { break }
        let line = content.lines[index]
        if line.entry.restarted {
          let title = CGRect(
            x: max(0, (bounds.width - separatorSize.width) / 2),
            y: frame.minY - gap - ceil(separatorSize.height),
            width: min(bounds.width, ceil(separatorSize.width)), height: ceil(separatorSize.height))
          UIColor.separator.setFill()
          UIRectFill(CGRect(x: 0, y: floor(title.midY), width: max(0, title.minX - gap), height: 1))
          UIRectFill(
            CGRect(
              x: title.maxX + gap, y: floor(title.midY),
              width: max(0, bounds.width - title.maxX - gap), height: 1))
          content.restart.draw(in: title)
        }
        draw(line, in: frame)
      }
    }

    private func draw(_ line: TaskHistoryEventLayout.Line, in frame: CGRect) {
      let columns = content.columns(for: line, in: frame, rtl: rtl)
      line.tint.setFill()
      UIBezierPath(ovalIn: columns.dot).fill()
      line.text.draw(
        with: columns.label, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
      line.time.draw(in: columns.time)
    }

    override func accessibilityElementCount() -> Int { content.lines.count }

    override func accessibilityElement(at index: Int) -> Any? {
      guard content.lines.indices.contains(index) else { return nil }
      let id = content.lines[index].entry.id
      if let element = accessible.cached(index), element.id == id { return element }
      let element = TaskHistoryEventElement(index: index, id: id, document: self)
      accessible.store(element, for: index)
      return element
    }

    override func index(ofAccessibilityElement element: Any) -> Int {
      (element as? TaskHistoryEventElement)?.indexInDocument ?? NSNotFound
    }

    func reveal(_ rect: CGRect) {
      guard let scroll else { return }
      scroll.scrollRectToVisible(convert(rect, to: scroll), animated: false)
    }
  }

  private final class TaskHistoryCanvas: UIView {
    weak var document: MobileTaskHistoryDocument?

    override func draw(_ rect: CGRect) {
      guard let context = UIGraphicsGetCurrentContext() else { return }
      context.saveGState()
      context.translateBy(x: 0, y: -frame.minY)
      document?.drawVisible(in: rect.offsetBy(dx: 0, dy: frame.minY))
      context.restoreGState()
    }
  }

  // MARK: - TaskHistoryEventElement

  final class TaskHistoryEventElement: UIAccessibilityElement {
    private weak var document: MobileTaskHistoryDocument?
    private let originalIndex: Int
    let id: String

    init(index: Int, id: String, document: MobileTaskHistoryDocument) {
      originalIndex = index
      self.id = id
      self.document = document
      super.init(accessibilityContainer: document)
      isAccessibilityElement = true
      accessibilityTraits = .staticText
    }

    var indexInDocument: Int? {
      guard let lines = document?.content.lines else { return nil }
      if lines.indices.contains(originalIndex), lines[originalIndex].entry.id == id {
        return originalIndex
      }
      return lines.firstIndex { $0.entry.id == id }
    }

    override var accessibilityLabel: String? {
      get {
        guard let content = document?.content, let index = indexInDocument else { return nil }
        let line = content.lines[index]
        return (line.entry.restarted ? content.restart.string + ", " : "") + line.text.string + ", "
          + line.time.string
      }
      set { super.accessibilityLabel = newValue }
    }

    override var accessibilityFrameInContainerSpace: CGRect {
      get {
        guard let document, let index = indexInDocument else { return .zero }
        return document.content.geometry(width: document.bounds.width).frames[index]
      }
      set { super.accessibilityFrameInContainerSpace = newValue }
    }

    override func accessibilityElementDidBecomeFocused() {
      super.accessibilityElementDidBecomeFocused()
      document?.reveal(accessibilityFrameInContainerSpace)
    }
  }
#endif
