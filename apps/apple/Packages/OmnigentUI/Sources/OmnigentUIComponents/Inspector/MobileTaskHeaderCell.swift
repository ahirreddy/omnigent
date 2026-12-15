import OmnigentPlatform

#if os(iOS)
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
#endif
