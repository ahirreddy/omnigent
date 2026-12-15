#if os(macOS)
  import AppKit
  import OmnigentPlatform

  /// A reusable hunk heading or the controls for the unchanged lines beside it.
  final class MacStackedContextCell: NSTableCellView {
    private let header = PatchHeader()
    private var buttons: [DiffExpansion: MacDiffExpansionButton] = [:]
    private var spinner: NSProgressIndicator?
    private var failure: NSTextField?
    private var directions: [DiffExpansion] = []
    private var running = false
    private var rightToLeft = false
    private var viewport: CGFloat = 0
    private var expand: ((DiffExpansion) -> Void)?
    private lazy var height = heightAnchor.constraint(equalToConstant: 22)

    override init(frame: NSRect) {
      super.init(frame: frame)
      addSubview(header)
      height.isActive = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) {
      fatalError("init(coder:) is unavailable")
    }

    func show(_ row: StackedDiffRow, model: StackedDiffPage, environment: NativeViewContext) {
      let label: String
      let loading: Bool
      let issue: String?
      let next: [DiffExpansion]
      var identity: MacDiffExpansionButton.Gap?
      switch row {
      case .hunk(_, _, let title):
        label = title
        loading = false
        issue = nil
        next = []
        expand = nil
      case .gap(let path, let gap, let title, let hidden):
        let presentation = DiffGapPresentation(gap: gap, header: title, hidden: hidden)
        label = presentation.label
        let state = model.content.context[path]
        loading = state?.isLoading == true
        issue = state?.failure
        next = loading || model.actions.expand == nil ? [] : presentation.expansions
        identity = .init(path: path, index: gap.index)
        expand = model.actions.expand.map { action in { direction in action(path, gap, direction) }
        }
      default: return
      }
      let rtl = environment.layoutDirection == .rightToLeft
      header.show(label, current: false, scheme: environment.colorScheme, rightToLeft: rtl)
      let rowHeight = max(22, WorkspaceTheme.lineHeight)
      if height.constant != rowHeight { height.constant = rowHeight }
      if viewport != model.width || rightToLeft != rtl {
        viewport = model.width
        rightToLeft = rtl
        needsLayout = true
      }
      updateButtons(next, gap: identity, enabled: environment.isEnabled)
      report(issue, loading: loading)
    }

    private func updateButtons(
      _ next: [DiffExpansion], gap: MacDiffExpansionButton.Gap?, enabled: Bool
    ) {
      if directions != next {
        directions = next
        for (direction, button) in buttons { button.isHidden = !next.contains(direction) }
        for direction in next where buttons[direction] == nil {
          let button = MacDiffExpansionButton(direction)
          button.target = self
          button.action = #selector(pressed(_:))
          addSubview(button)
          buttons[direction] = button
        }
        needsLayout = true
      }
      for direction in next {
        buttons[direction]?.gap = gap
        buttons[direction]?.isEnabled = enabled
      }
    }

    @objc private func pressed(_ button: MacDiffExpansionButton) {
      guard directions.contains(button.direction) else { return }
      expand?(button.direction)
    }

    private func report(_ issue: String?, loading: Bool) {
      if running != loading {
        running = loading
        if loading {
          if spinner == nil {
            let indicator = NSProgressIndicator()
            indicator.style = .spinning
            indicator.controlSize = .mini
            indicator.isDisplayedWhenStopped = false
            addSubview(indicator)
            spinner = indicator
          }
          spinner?.startAnimation(nil)
        } else {
          spinner?.stopAnimation(nil)
        }
        needsLayout = true
      }
      if let issue, failure == nil {
        let field = NSTextField(labelWithString: issue)
        field.isSelectable = true
        field.font = .preferredFont(forTextStyle: .caption1)
        field.textColor = .systemRed
        field.lineBreakMode = .byTruncatingTail
        addSubview(field)
        failure = field
        needsLayout = true
      }
      let failureText = issue ?? ""
      if let failure, failure.stringValue != failureText || failure.isHidden != (issue == nil) {
        if failure.stringValue != failureText { failure.stringValue = failureText }
        failure.isHidden = issue == nil
        failure.toolTip = issue
        needsLayout = true
      }
    }

    override func layout() {
      super.layout()
      let width = max(0, min(bounds.width, viewport))
      func frame(_ start: CGFloat, width itemWidth: CGFloat, height itemHeight: CGFloat) -> CGRect {
        CGRect(
          x: rightToLeft ? width - start - itemWidth : start,
          y: floor(bounds.midY - itemHeight / 2),
          width: itemWidth, height: itemHeight)
      }
      header.frame = CGRect(x: 0, y: 0, width: width, height: bounds.height)
      var leading: CGFloat = 10
      for direction in directions {
        buttons[direction]?.frame = frame(leading, width: 18, height: 18)
        leading += 24
      }
      if running {
        spinner?.frame = frame(leading, width: 14, height: 14)
        leading += 20
      }
      header.leadingInset = leading
      var trailing: CGFloat = 10
      if let failure, !failure.isHidden {
        let size = failure.intrinsicContentSize
        let available = max(0, width - leading - trailing - 6)
        let warningWidth = min(size.width, max(available - header.textWidth, available / 2))
        let start = leading + min(header.textWidth, available - warningWidth) + 6
        failure.frame = frame(start, width: warningWidth, height: size.height)
        trailing = max(trailing, width - start + 6)
      }
      header.trailingInset = trailing
    }
  }

  final class MacDiffExpansionButton: NSButton {
    struct Gap: Equatable {
      let path: String
      let index: Int
    }
    let direction: DiffExpansion
    var gap: Gap?
    private var pressedGap: Gap?

    init(_ direction: DiffExpansion) {
      self.direction = direction
      super.init(frame: .zero)
      title = ""
      isBordered = false
      imagePosition = .imageOnly
      image = NSImage(systemSymbolName: direction.symbol, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
      toolTip = direction.help
      setAccessibilityElement(true)
      setAccessibilityRole(.button)
      setAccessibilityLabel(direction.label)
      cell?.setAccessibilityLabel(direction.label)
    }
    @available(*, unavailable) required init?(coder: NSCoder) {
      fatalError("init(coder:) is unavailable")
    }

    override func mouseDown(with event: NSEvent) {
      pressedGap = isEnabled ? gap : nil
      highlight(pressedGap != nil)
    }

    override func mouseUp(with event: NSEvent) {
      defer {
        pressedGap = nil
        highlight(false)
      }
      guard let pressedGap, pressedGap == gap,
        bounds.contains(convert(event.locationInWindow, from: nil))
      else { return }
      _ = accessibilityPerformPress()
    }

    override func accessibilityPerformPress() -> Bool {
      isEnabled && !isHidden && sendAction(action, to: target)
    }
  }
#endif
