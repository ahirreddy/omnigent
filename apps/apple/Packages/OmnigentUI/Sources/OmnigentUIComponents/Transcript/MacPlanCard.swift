#if os(macOS)
  import AppKit
  import OmnigentPlatform

  struct MacPlanCard: NativeControlConfiguration {
    let section: EventSection
    let expanded: Bool
    let choose: (Bool) -> Void

    typealias Coordinator = Void
    typealias Control = MacPlanCardView
    func makeControl(context: Context) -> MacPlanCardView {
      MacPlanCardView(frame: .zero)
    }

    func refresh(_ view: MacPlanCardView, context: Context) {
      view.update(section, expanded: expanded, environment: context.environment, choose: choose)
    }

    func measure(_ proposal: ControlSizeLimit, control nsView: MacPlanCardView, context: Context)
      -> CGSize?
    {
      nsView.size(at: proposal.width)
    }
  }

  final class MacPlanCardView: NSView {
    private let button = MacPressButton(frame: .zero)
    private let title = NSTextField(labelWithString: "")
    private let symbol = NSImageView(frame: .zero)
    private let indicator = NSImageView(frame: .zero)
    private var scroll: PlanChecklistScroll?
    private var todos: [SectionReading.Todo] = []
    private var section: EventSection?
    private struct Style: Equatable {
      let rows: PlanChecklistStyle
      let surface: NSColor
      let border: NSColor
      let borderWidth: CGFloat
      let locale: Locale
      let enabled: Bool

      init(_ environment: NativeViewContext) {
        rows = PlanChecklistStyle(environment)
        surface = ThemeColor.surface.resolve(in: environment)
        border = ThemeColor.border.resolve(in: environment)
        borderWidth = environment.colorSchemeContrast == .increased ? 1.5 : 0.5
        locale = environment.locale
        enabled = environment.isEnabled
      }
    }

    private var cardStyle: Style?
    private(set) var expanded = false
    private var rtl = false
    private var choose: ((Bool) -> Void)?
    private let horizontal = Theme.Spacing.medium
    private let vertical = Theme.Spacing.small

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
      super.init(frame: frame)
      wantsLayer = true
      layer?.cornerRadius = Theme.Radius.large
      layer?.cornerCurve = .continuous
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      setAccessibilityIdentifier("plan-card")
      button.cell = MacPressButton.AccessibleCell(textCell: "")
      button.isBordered = false
      button.target = self
      button.action = #selector(toggle)
      button.setAccessibilityElement(true)
      button.setAccessibilityRole(.disclosureTriangle)
      button.setAccessibilityIdentifier("plan-card-toggle")
      button.cell?.setAccessibilityRole(.disclosureTriangle)
      button.cell?.setAccessibilityIdentifier("plan-card-toggle")
      title.lineBreakMode = .byTruncatingTail
      for view in [title, symbol, indicator] as [NSView] {
        view.setAccessibilityElement(false)
        addSubview(view)
      }
      addSubview(button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(
      _ next: EventSection, expanded: Bool, environment: NativeViewContext,
      choose: @escaping (Bool) -> Void
    ) {
      self.choose = choose
      let appearance = Style(environment)
      let changed = self.cardStyle != appearance
      guard changed || section != next || self.expanded != expanded else { return }
      if next != section || self.cardStyle?.locale != appearance.locale {
        section = next
        todos = SectionReading.todos(next)
        let done = todos.count { $0.state == .completed }
        let text = String(localized: "Plan (\(done)/\(todos.count))", locale: environment.locale)
        title.stringValue = text
        button.setAccessibilityLabel(text)
        button.cell?.setAccessibilityLabel(text)
      }
      self.expanded = expanded
      self.cardStyle = appearance
      let style = appearance.rows
      rtl = style.rtl
      if changed { apply(appearance) }
      indicator.image = NSImage(
        systemSymbolName: expanded ? "chevron.down" : (rtl ? "chevron.left" : "chevron.right"),
        accessibilityDescription: nil
      )?.withSymbolConfiguration(.init(pointSize: 9, weight: .bold))
      button.setAccessibilityExpanded(expanded)
      button.cell?.setAccessibilityExpanded(expanded)
      if expanded {
        let list = scroll ?? PlanChecklistScroll(frame: .zero)
        list.update(
          PlanChecklist(todos: todos, maxHeight: 150, horizontalInset: 0, verticalInset: vertical),
          style: style)
        if unsafe list.superview == nil { addSubview(list) }
        scroll = list
        setAccessibilityChildren([button, list])
      } else {
        if let scroll, scroll.contentView.bounds.origin != .zero {
          scroll.contentView.scroll(to: .zero)
          scroll.reflectScrolledClipView(scroll.contentView)
        }
        scroll?.removeFromSuperview()
        setAccessibilityChildren([button])
      }
      needsLayout = true
      invalidateIntrinsicContentSize()
    }

    private func apply(_ appearance: Style) {
      let style = appearance.rows
      title.font = style.activeFont
      title.textColor = style.primary
      symbol.image = NSImage(systemSymbolName: "checklist", accessibilityDescription: nil)
      symbol.contentTintColor = style.primary
      indicator.contentTintColor = style.secondary
      layer?.backgroundColor = appearance.surface.cgColor
      layer?.borderColor = appearance.border.cgColor
      layer?.borderWidth = appearance.borderWidth
      button.isEnabled = appearance.enabled
    }

    @objc private func toggle() { choose?(!expanded) }

    private var labelHeight: CGFloat { ceil(title.intrinsicContentSize.height) }
    private var headerHeight: CGFloat { labelHeight + 2 * Theme.Spacing.extraSmall }
    private var indent: CGFloat { Theme.Spacing.large }

    func size(at proposedWidth: CGFloat?) -> CGSize {
      let natural =
        horizontal * 2 + indent + Theme.Spacing.large + Theme.Spacing.extraSmall
        + ceil(title.intrinsicContentSize.width)
      let width =
        proposedWidth.flatMap { $0.isFinite ? max(0, $0) : nil }
        ?? max(natural, expanded ? (scroll?.size(at: nil).width ?? 0) + 2 * horizontal : 0)
      let inner = max(0, width - 2 * horizontal)
      return CGSize(
        width: width,
        height: 2 * vertical + headerHeight + (expanded ? scroll?.size(at: inner).height ?? 0 : 0))
    }

    override func layout() {
      super.layout()
      let remaining = max(0, bounds.width - 2 * horizontal)
      func rowFrame(_ offset: CGFloat, _ width: CGFloat) -> CGRect {
        let taken = min(max(0, remaining - offset), width)
        return CGRect(
          x: rtl ? bounds.width - horizontal - offset - taken : horizontal + offset,
          y: vertical + Theme.Spacing.extraSmall, width: taken, height: labelHeight)
      }
      indicator.frame = rowFrame(0, 12)
      symbol.frame = rowFrame(indent, Theme.Spacing.large)
      title.frame = rowFrame(indent + Theme.Spacing.large + Theme.Spacing.extraSmall, remaining)
      button.frame = CGRect(x: horizontal, y: vertical, width: remaining, height: headerHeight)
      if expanded, let scroll {
        let width = remaining
        scroll.frame = CGRect(
          x: horizontal, y: vertical + headerHeight,
          width: width, height: scroll.size(at: width).height)
      }
    }
  }
#endif
