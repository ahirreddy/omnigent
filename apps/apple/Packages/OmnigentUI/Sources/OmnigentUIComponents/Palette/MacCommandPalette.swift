#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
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

  // MARK: - MacPaletteBars

  final class MacPaletteBars: NSObject {
    let header = NSStackView()
    let context = NSStackView()
    let footer = NSStackView()
    private let scope = NSSegmentedControl(
      labels: PaletteScope.allCases.map(\.rawValue), trackingMode: .selectOne, target: nil,
      action: nil)
    private let location = NSTextField(labelWithString: "")
    private let unavailable = NSTextField(wrappingLabelWithString: "")
    private let help = NSTextField(wrappingLabelWithString: "")
    private let shortcut = NSTextField(labelWithString: "")
    private let back = NSButton()
    private let close = NSButton()
    private let actions = NSButton()
    private var surface: PaletteSurface?

    override init() {
      super.init()
      icon(back, symbol: "chevron.backward", id: "palette-back", action: #selector(goBack))
      icon(close, symbol: "xmark", id: "palette-close", action: #selector(dismiss))
      actions.isBordered = false
      actions.target = self
      actions.action = #selector(openActions)
      actions.setAccessibilityIdentifier("palette-show-actions")
      actions.keyEquivalent = "\r"
      actions.keyEquivalentModifierMask = .command
      scope.target = self
      scope.action = #selector(selectScope)
      scope.setAccessibilityIdentifier("palette-scope")
      for label in [location, unavailable, help, shortcut] {
        label.font = .preferredFont(forTextStyle: .caption1)
      }
      for label in [location, help, shortcut] { label.textColor = .secondaryLabelColor }
      location.lineBreakMode = .byTruncatingTail
      location.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      actions.font = help.font
      for stack in [header, context, footer] {
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = Theme.Spacing.small
      }
      for child in [scope, unavailable, spacer(), location] { context.addArrangedSubview(child) }
      for child in [help, spacer(), actions, shortcut] { footer.addArrangedSubview(child) }
    }

    func installSearch(_ search: NSSearchField) {
      for child in [back, search, close] { header.addArrangedSubview(child) }
    }

    private func spacer() -> NSView {
      let space = NSView()
      space.setAccessibilityElement(false)
      space.setContentHuggingPriority(.fittingSizeCompression, for: .horizontal)
      return space
    }

    private func icon(_ button: NSButton, symbol: String, id: String, action: Selector) {
      button.title = ""
      button.isBordered = false
      button.imagePosition = .imageOnly
      button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      button.target = self
      button.action = action
      button.setAccessibilityIdentifier(id)
    }

    func update(_ next: PaletteSurface, enabled: Bool) {
      let previous = surface
      surface = next
      if previous?.locale != next.locale {
        back.setAccessibilityLabel(String(localized: "Back", locale: next.locale))
        close.setAccessibilityLabel(String(localized: "Close", locale: next.locale))
        scope.setAccessibilityLabel(String(localized: "Search scope", locale: next.locale))
        actions.title = next.actionsTitle
        shortcut.stringValue = next.shortcut
      }
      if previous == nil || (previous?.back == nil) != (next.back == nil)
        || previous?.locale != next.locale
      {
        back.isHidden = next.back == nil
        help.stringValue = next.keyHelp
      }
      if previous == nil || previous?.scope != next.scope {
        scope.isHidden = next.scope == nil
        scope.selectedSegment = PaletteScope.allCases.firstIndex { $0 == next.scope } ?? -1
      }
      if previous == nil || previous?.unavailableAction != next.unavailableAction {
        unavailable.isHidden = next.unavailableAction == nil
        unavailable.stringValue = next.unavailableAction ?? ""
      }
      if previous?.contextTitle != next.contextTitle { location.stringValue = next.contextTitle }
      if previous == nil || (previous?.showActions == nil) != (next.showActions == nil) {
        actions.isHidden = next.showActions == nil
        shortcut.isHidden = next.showActions != nil
      }
      for control: NSControl in [back, close, actions, scope] where control.isEnabled != enabled {
        control.isEnabled = enabled
      }
    }

    @objc private func goBack() { surface?.back?() }
    @objc private func dismiss() { surface?.dismiss() }
    @objc private func openActions() { surface?.showActions?() }

    @objc private func selectScope() {
      let index = scope.selectedSegment
      guard PaletteScope.allCases.indices.contains(index) else { return }
      surface?.changeScope(PaletteScope.allCases[index])
    }
  }

  // MARK: - MacPaletteResultCell

  private final class PaletteResultButton: NSButton {
    override var acceptsFirstResponder: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
      super.hitTest(point) == nil ? nil : self
    }
  }

  final class MacPaletteResultCell: NSTableCellView {
    private let button = PaletteResultButton()
    private let icon = NSImageView()
    private let name = NSTextField(wrappingLabelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")
    private let breadcrumb = NSTextField(labelWithString: "")
    private let shortcut = NSTextField(labelWithString: "")
    private var entry: PaletteEntry?
    var activate: ((String) -> Void)?

    override init(frame: NSRect) {
      super.init(frame: frame)
      button.title = ""
      button.isBordered = false
      button.target = self
      button.action = #selector(pressed)
      button.translatesAutoresizingMaskIntoConstraints = false
      button.setAccessibilityElement(true)
      addSubview(button)
      wantsLayer = true
      let labels = NSStackView(views: [name, breadcrumb, detail])
      labels.orientation = .vertical
      labels.alignment = .leading
      labels.spacing = Theme.Spacing.tiny
      let line = NSStackView(views: [icon, labels, shortcut])
      line.distribution = .fill
      line.alignment = .centerY
      line.spacing = Theme.Spacing.medium
      line.translatesAutoresizingMaskIntoConstraints = false
      for view in [labels, line, icon, name, breadcrumb, detail, shortcut] {
        view.setAccessibilityElement(false)
      }
      name.maximumNumberOfLines = 0
      detail.maximumNumberOfLines = 2
      detail.lineBreakMode = .byTruncatingTail
      breadcrumb.lineBreakMode = .byTruncatingTail
      detail.textColor = .secondaryLabelColor
      breadcrumb.textColor = .secondaryLabelColor
      shortcut.textColor = .secondaryLabelColor
      icon.imageScaling = .scaleProportionallyDown
      shortcut.setContentHuggingPriority(.required, for: .horizontal)
      labels.setContentHuggingPriority(.defaultLow, for: .horizontal)
      for label in [name, detail, breadcrumb] {
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      }
      button.addSubview(line)
      NSLayoutConstraint.activate([
        button.leadingAnchor.constraint(equalTo: leadingAnchor),
        button.trailingAnchor.constraint(equalTo: trailingAnchor),
        button.topAnchor.constraint(equalTo: topAnchor),
        button.bottomAnchor.constraint(equalTo: bottomAnchor),
        icon.widthAnchor.constraint(equalToConstant: 24),
        line.leadingAnchor.constraint(
          equalTo: button.leadingAnchor, constant: Theme.Spacing.medium),
        line.trailingAnchor.constraint(
          equalTo: button.trailingAnchor, constant: -Theme.Spacing.medium),
        line.topAnchor.constraint(equalTo: button.topAnchor, constant: Theme.Spacing.small),
        line.bottomAnchor.constraint(equalTo: button.bottomAnchor, constant: -Theme.Spacing.small),
      ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(
      _ next: PaletteEntry, highlighted: (title: AttributedString, detail: AttributedString)
    ) {
      let labelFont = NSFont.preferredFont(forTextStyle: .callout)
      let caption = NSFont.preferredFont(forTextStyle: .caption1)
      if entry?.symbol != next.symbol {
        icon.image = NSImage(systemSymbolName: next.symbol, accessibilityDescription: nil)
      }
      name.attributedStringValue = PaletteEntry.styled(
        highlighted.title, size: labelFont.pointSize, weight: .medium)
      detail.attributedStringValue = PaletteEntry.styled(
        highlighted.detail, size: caption.pointSize, weight: .regular)
      detail.isHidden = next.detail.isEmpty
      if let crumb = next.breadcrumb {
        breadcrumb.attributedStringValue = crumb.attributedCaption(font: caption)
      }
      breadcrumb.isHidden = next.breadcrumb == nil
      shortcut.font = .monospacedSystemFont(ofSize: caption.pointSize, weight: .regular)
      shortcut.stringValue = next.shortcut
      shortcut.isHidden = next.shortcut.isEmpty
      button.isEnabled = next.isEnabled
      button.setAccessibilityIdentifier("palette-result-\(next.id)")
      button.setAccessibilityLabel(next.accessibilityLabel)
      alphaValue = next.isEnabled ? 1 : 0.45
      entry = next
    }

    func mark(_ selected: Bool, color: NSColor) {
      layer?.backgroundColor = selected ? color.cgColor : nil
      button.setAccessibilitySelected(selected)
    }

    @objc private func pressed() {
      if let entry, entry.isEnabled { activate?(entry.id) }
    }
  }

  // MARK: - MacPaletteStatusCell

  final class MacPaletteStatusCell: NSTableCellView {
    private let progress = NSProgressIndicator()
    private let warning = NSImageView()
    private let message = NSTextField(wrappingLabelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")
    private let button = NSButton()
    private let labels = NSStackView()
    private var trailing: NSLayoutConstraint?
    private var content: PaletteSearchStatus.Content?
    private var action: (() -> Void)?

    override init(frame frameRect: NSRect) {
      super.init(frame: frameRect)
      progress.style = .spinning
      progress.controlSize = .small
      progress.setAccessibilityElement(false)
      warning.image = NSImage(
        systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
      warning.contentTintColor = .secondaryLabelColor
      warning.setAccessibilityElement(false)
      message.font = .preferredFont(forTextStyle: .callout)
      detail.font = .preferredFont(forTextStyle: .caption1)
      detail.maximumNumberOfLines = 2
      detail.lineBreakMode = .byTruncatingTail
      labels.orientation = .vertical
      labels.alignment = .leading
      labels.spacing = Theme.Spacing.tiny
      for field in [message, detail] {
        field.textColor = .secondaryLabelColor
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        labels.addArrangedSubview(field)
      }
      labels.setContentHuggingPriority(.defaultLow, for: .horizontal)
      button.target = self
      button.action = #selector(activate)
      button.bezelStyle = .push
      button.setContentHuggingPriority(.required, for: .horizontal)
      let line = NSStackView(views: [progress, warning, labels, button])
      line.spacing = Theme.Spacing.small
      line.alignment = .centerY
      line.translatesAutoresizingMaskIntoConstraints = false
      addSubview(line)
      trailing = line.trailingAnchor.constraint(
        equalTo: trailingAnchor, constant: -Theme.Spacing.medium)
      NSLayoutConstraint.activate([
        line.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Theme.Spacing.medium),
        line.trailingAnchor.constraint(
          lessThanOrEqualTo: trailingAnchor, constant: -Theme.Spacing.medium),
        line.topAnchor.constraint(equalTo: topAnchor, constant: Theme.Spacing.small),
        line.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Theme.Spacing.small),
      ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ status: PaletteSearchStatus) {
      action = status.action
      let next = status.content
      guard content != next else { return }
      content = next
      progress.isHidden = next != .searching
      message.setAccessibilityIdentifier(next == .searching ? "palette-searching" : "")
      message.stringValue = next.message ?? ""
      labels.isHidden = next.message == nil
      warning.isHidden = next.failure == nil
      detail.isHidden = next.failure == nil
      detail.stringValue = next.failure ?? ""
      trailing?.isActive = next.failure != nil
      button.isHidden = next.button == nil
      button.isBordered = next.failure != nil
      button.title = next.button?.title ?? ""
      button.setAccessibilityIdentifier(next.button?.identifier ?? "")
      updateProgress()
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      updateProgress()
    }

    private func updateProgress() {
      if content == .searching, unsafe window != nil {
        progress.startAnimation(nil)
      } else {
        progress.stopAnimation(nil)
      }
    }

    @objc private func activate() { action?() }
  }
#endif
