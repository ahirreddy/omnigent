#if os(macOS)
  import AppKit
  import OmnigentPlatform

  extension PaletteSurface: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = MacCommandPalette
    func makeControl(context: Context) -> MacCommandPalette { MacCommandPalette(self) }

    func refresh(_ view: MacCommandPalette, context: Context) {
      view.update(self, environment: context.environment)
    }
  }

  final class MacCommandPalette: NSView {
    private var surface: PaletteSurface
    private let table = MacPaletteTable()
    private let search: MacSearchField.Field
    private let editor: SearchField.Coordinator
    private let bars = MacPaletteBars()
    private let empty = NSStackView()
    private let emptyIcon = NSImageView()
    private let emptyTitle = NSTextField(wrappingLabelWithString: "")
    private let emptyDetail = NSTextField(wrappingLabelWithString: "")
    private var emptyState: PaletteEmptyState?

    init(_ source: PaletteSurface) {
      surface = source
      editor = source.searchField.makeCoordinator()
      search = source.searchField.makeTextField(delegate: editor)
      super.init(frame: .zero)
      bars.installSearch(search)
      empty.orientation = .vertical
      empty.alignment = .centerX
      emptyIcon.symbolConfiguration = .init(pointSize: 32, weight: .regular)
      emptyIcon.contentTintColor = .secondaryLabelColor
      emptyIcon.setAccessibilityElement(false)
      emptyTitle.font = .preferredFont(forTextStyle: .title2)
      emptyTitle.alignment = .center
      emptyDetail.alignment = .center
      emptyDetail.textColor = .secondaryLabelColor
      for view in [emptyIcon, emptyTitle, emptyDetail] { empty.addArrangedSubview(view) }
      empty.isHidden = true
      setAccessibilityRole(.group)
      setAccessibilityElement(true)
      setAccessibilityIdentifier("command-palette")
      installLayout()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      if let editor = unsafe window?.firstResponder as? NSTextView, editor.hasMarkedText() {
        return super.performKeyEquivalent(with: event)
      }
      if let input = event.charactersIgnoringModifiers,
        surface.handle(
          input, modifiers: event.modifierFlags.intersection([.command, .control, .option, .shift]))
      {
        return true
      }
      return super.performKeyEquivalent(with: event)
    }

    private func installLayout() {
      let header = bars.header
      let context = bars.context
      let footer = bars.footer
      let topRule = NSBox()
      let bottomRule = NSBox()
      let scroll = table.scroll
      for rule in [topRule, bottomRule] {
        rule.boxType = .separator
        rule.setAccessibilityElement(false)
      }
      for view in [header, context, topRule, scroll, empty, bottomRule, footer] {
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
      }

      let inset = Theme.Spacing.large
      let footInset = Theme.Spacing.medium
      NSLayoutConstraint.activate([
        header.topAnchor.constraint(equalTo: topAnchor, constant: inset),
        header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
        header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
        context.topAnchor.constraint(equalTo: header.bottomAnchor, constant: inset),
        context.leadingAnchor.constraint(equalTo: header.leadingAnchor),
        context.trailingAnchor.constraint(equalTo: header.trailingAnchor),
        topRule.topAnchor.constraint(equalTo: context.bottomAnchor, constant: Theme.Spacing.small),
        topRule.leadingAnchor.constraint(equalTo: leadingAnchor),
        topRule.trailingAnchor.constraint(equalTo: trailingAnchor),
        scroll.topAnchor.constraint(equalTo: topRule.bottomAnchor),
        scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
        scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
        empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
        empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
        empty.widthAnchor.constraint(lessThanOrEqualTo: scroll.widthAnchor, constant: -2 * inset),
        bottomRule.topAnchor.constraint(equalTo: scroll.bottomAnchor),
        bottomRule.leadingAnchor.constraint(equalTo: leadingAnchor),
        bottomRule.trailingAnchor.constraint(equalTo: trailingAnchor),
        footer.topAnchor.constraint(equalTo: bottomRule.bottomAnchor, constant: footInset),
        footer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: footInset),
        footer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -footInset),
        footer.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -footInset),
      ])
    }

    func update(_ next: PaletteSurface, environment: NativeViewContext) {
      surface = next
      next.searchField.update(
        search, coordinator: editor, enabled: environment.isEnabled, size: .large)
      bars.update(next, enabled: environment.isEnabled)
      table.update(next.list, environment: environment)
      guard emptyState != next.empty else { return }
      emptyState = next.empty
      empty.isHidden = next.empty == nil
      guard let state = next.empty else { return }
      emptyTitle.stringValue = state.title
      emptyDetail.stringValue = state.detail ?? ""
      emptyDetail.isHidden = state.detail == nil
      emptyIcon.image = NSImage(systemSymbolName: state.symbol, accessibilityDescription: nil)
    }
  }
#endif
