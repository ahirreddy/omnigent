#if os(macOS)
  import AppKit
  import OmnigentPlatform

  final class MacSettingsSidebarView: NSView {
    private let back = NSButton(title: "", target: nil, action: nil)
    private let heading = NSTextField(labelWithString: "")
    private let scroll: NSScrollView
    private var field: MacSearchField.Field?
    private var searchCoordinator: MacSearchField.Coordinator?
    private var empty: NSStackView?
    private var emptyTitle: NSTextField?
    private var emptyHint: NSTextField?
    private var query = ""
    private var locale: Locale?
    private var rightToLeft = false
    private var onBack: (@MainActor () -> Void)?

    override var isFlipped: Bool { true }

    init(scroll: NSScrollView) {
      self.scroll = scroll
      super.init(frame: .zero)
      back.target = self
      back.action = #selector(goBack)
      back.isBordered = false
      back.contentTintColor = .secondaryLabelColor
      back.image = NSImage(systemSymbolName: "chevron.backward", accessibilityDescription: nil)
      back.setAccessibilityIdentifier("settings-back")
      heading.font = .preferredFont(forTextStyle: .headline)
      heading.setAccessibilityRole(.init(rawValue: "AXHeading"))
      addSubview(back)
      addSubview(heading)
      addSubview(scroll)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func apply(_ navigation: MacSettingsNavigation, environment: NativeViewContext) {
      onBack = navigation.back
      let rtl = environment.layoutDirection == .rightToLeft
      let relabel = locale != environment.locale
      if relabel || rightToLeft != rtl {
        locale = environment.locale
        rightToLeft = rtl
        back.title = String(localized: "Back", locale: environment.locale)
        back.toolTip = String(localized: "Back (Esc)", locale: environment.locale)
        back.imagePosition = rtl ? .imageRight : .imageLeft
        heading.stringValue = String(localized: "Settings", locale: environment.locale)
        needsLayout = true
      }
      if back.isEnabled != environment.isEnabled { back.isEnabled = environment.isEnabled }
      if let search = navigation.search {
        if field == nil {
          let coordinator = search.makeCoordinator()
          let newField = search.makeField(coordinator: coordinator)
          searchCoordinator = coordinator
          field = newField
          addSubview(newField)
          needsLayout = true
        }
        if let field, let searchCoordinator {
          if field.isEnabled != environment.isEnabled { field.isEnabled = environment.isEnabled }
          search.update(field, coordinator: searchCoordinator)
        }
      } else if let field {
        field.removeFromSuperview()
        self.field = nil
        searchCoordinator = nil
        needsLayout = true
      }
      query = navigation.query
      if !query.isEmpty && navigation.rows.isEmpty {
        showEmpty(query, locale: environment.locale)
      } else if let empty {
        empty.removeFromSuperview()
        self.empty = nil
        emptyTitle = nil
        emptyHint = nil
        scroll.isHidden = false
      }
    }

    private func showEmpty(_ query: String, locale: Locale) {
      if empty == nil {
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
        icon.setAccessibilityElement(false)
        let title = NSTextField(wrappingLabelWithString: "")
        title.font = .preferredFont(forTextStyle: .headline)
        title.alignment = .center
        let hint = NSTextField(wrappingLabelWithString: "")
        hint.alignment = .center
        hint.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [icon, title, hint])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = Theme.Spacing.small
        addSubview(stack)
        scroll.isHidden = true
        emptyTitle = title
        emptyHint = hint
        empty = stack
      }
      let title = String(localized: "No Results for “\(query)”", locale: locale)
      let hint = String(localized: "Check the spelling or try a new search.", locale: locale)
      if emptyHint?.stringValue != hint { emptyHint?.stringValue = hint }
      if emptyTitle?.stringValue != title {
        emptyTitle?.stringValue = title
        needsLayout = true
      }
    }

    override func layout() {
      super.layout()
      let inset = Theme.Spacing.large
      let width = max(0, bounds.width - 2 * inset)
      let gap = Theme.Spacing.medium
      var top = Theme.Spacing.small
      for control in [back as NSView, heading] {
        let size = control.intrinsicContentSize
        let controlWidth = min(width, ceil(size.width))
        control.frame = NSRect(
          x: rightToLeft ? bounds.width - inset - controlWidth : inset, y: top, width: controlWidth,
          height: ceil(size.height))
        top = control.frame.maxY + gap
      }
      if let field {
        field.frame = NSRect(
          x: inset, y: top, width: width, height: ceil(field.intrinsicContentSize.height))
        top = field.frame.maxY + gap
      }
      top += Theme.Spacing.small - gap
      let body = NSRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top))
      scroll.frame = body
      if let empty, let emptyTitle {
        if emptyTitle.preferredMaxLayoutWidth != width {
          emptyTitle.preferredMaxLayoutWidth = width
          emptyHint?.preferredMaxLayoutWidth = width
        }
        let height = min(body.height, ceil(empty.fittingSize.height))
        empty.frame = NSRect(
          x: inset, y: floor(body.midY - height / 2), width: width, height: height)
      }
    }

    @objc private func goBack() { onBack?() }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
      let close = flags == .command && event.charactersIgnoringModifiers?.lowercased() == "w"
      let escape = flags.isEmpty && event.keyCode == 53 && query.isEmpty
      if close || escape, back.isEnabled, !isHiddenOrHasHiddenAncestor,
        unsafe window?.attachedSheet == nil
      {
        goBack()
        return true
      }
      return super.performKeyEquivalent(with: event)
    }
  }
#endif
