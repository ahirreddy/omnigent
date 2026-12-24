public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// A bound checkbox on macOS or a labeled switch on iOS.
public final class ContentToggle: NativeSlot {
  private let selection: NativeValue<Bool>
  private let observer = NativeObservation()
  #if os(macOS)
    private let toggle = NSButton()
  #else
    private let toggle = UISwitch()
  #endif

  /// Creates a toggle with a visible label and optional accessibility identifier.
  public init(
    _ title: String, isOn selection: NativeValue<Bool>, identifier: String? = nil,
    in context: NativeViewContext
  ) {
    self.selection = selection
    super.init(frame: .zero)
    toggle.identify(identifier)
    toggle.describeContent(title)
    toggle.isEnabled = context.isEnabled
    #if os(macOS)
      toggle.setButtonType(.switch)
      toggle.title = title
      toggle.font = context.font(.body)
      toggle.target = self
      toggle.action = #selector(changed)
      content = toggle
    #else
      let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
      row.append(contentLabel(title, font: context.font(.body)), share: 1)
      row.append(toggle)
      toggle.addTarget(self, action: #selector(changed), for: .valueChanged)
      content = row
    #endif
    observer.bind {
      selection.value
    } update: { [weak toggle] value in
      #if os(macOS)
        toggle?.state = value ? .on : .off
      #else
        toggle?.isOn = value
      #endif
    }
  }

  /// The toggle requires a live selection binding and cannot be decoded.
  @available(*, unavailable)
  public required init?(coder: NSCoder) { nil }

  /// Controls whether the user can change the selection.
  public func setEnabled(_ enabled: Bool) { toggle.isEnabled = enabled }

  @objc private func changed() {
    #if os(macOS)
      selection.value = toggle.state == .on
    #else
      selection.value = toggle.isOn
    #endif
  }
}

extension NativeViewContext {
  /// Builds a heading that VoiceOver can navigate to.
  public func formHeading(_ text: String) -> NativeView {
    let heading = contentLabel(text, font: font(.headline))
    #if os(macOS)
      heading.setAccessibilityRole(.init(rawValue: "AXHeading"))
    #else
      heading.accessibilityTraits.insert(.header)
    #endif
    return heading
  }

  /// Displays supporting text in the form's caption style.
  public func formDetail(_ text: String, color: NativeColor = .secondaryText) -> NativeView {
    contentLabel(text, font: font(.caption1), color: color)
  }

  /// Groups controls on a card under an optional heading.
  public func formSection(_ title: String? = nil, views: [NativeView] = []) -> NativeStack {
    let section = NativeStack(
      .vertical, spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.large))
    section.backdrop = ThemeBackdrop(.card(tint: .surface, stroke: .border), in: self, radius: 12)
    if let title { section.append(formHeading(title)) }
    for view in views { section.append(view) }
    return section
  }

  /// Keeps a full-width editor and its label together in a compact form.
  func stackedField(_ title: String, _ control: NativeView) -> NativeView {
    let label = contentLabel(title, font: font(.callout), color: .secondaryText)
    return NativeStack(spacing: Theme.Spacing.small, views: [label, control])
  }

  /// Presents a labeled choice menu with each option's current availability.
  public func formChoice<Value: Equatable>(
    _ title: String, selection: NativeValue<Value>,
    options: [(Value, String)], identifier: String? = nil, stacked: Bool = false,
    enabled: @escaping @MainActor (Value) -> Bool = { _ in true }
  ) -> NativeView {
    #if os(macOS)
      let button = FormMenu(frame: .zero, pullsDown: false)
      button.identify(identifier)
      button.setAccessibilityLabel(title)
      button.isEnabled = isEnabled && !options.isEmpty
      button.bind(selection, options: options, enabled: enabled)
      if stacked {
        button.controlSize = .large
        return stackedField(title, button)
      }
      return ContentPair(contentLabel(title, font: font(.body)), button)
    #else
      ObservedContent(
        reading: { selection.value },
        render: { current in
          let label = options.first { $0.0 == current }?.1 ?? title
          let choice = contentMenu(
            label, symbol: "chevron.up.chevron.down", iconOnly: false, in: self
          ) {
            options.map { value, text in
              .action(
                .init(
                  title: text, symbol: current == value ? "checkmark" : nil, enabled: enabled(value)
                ) { selection.value = value })
            }
          }
          choice.identify(identifier)
          choice.describeContent("\(title), \(label)")
          if stacked {
            choice.contentHorizontalAlignment = .leading
            choice.configuration?.imagePlacement = .trailing
            choice.configuration?.background.backgroundColor = .tertiarySystemFill
            choice.configuration?.contentInsets = .init(
              top: 10, leading: 12, bottom: 10, trailing: 12)
            return stackedField(title, choice)
          }
          return ContentPair(contentLabel(title, font: font(.body)), choice)
        })
    #endif
  }
}

/// Runs a detail read for the lifetime of its visible native region.
public final class ContentLoad: NativeSlot {
  private var pending: Task<Void, Never>?
  private let operation: @MainActor (@escaping @MainActor (NativeView?) -> Void) async -> Void

  /// Shows a placeholder while visible and lets the operation supply replacement content.
  public init(
    _ placeholder: NativeView? = nil,
    operation: @escaping @MainActor (@escaping @MainActor (NativeView?) -> Void) async -> Void
  ) {
    self.operation = operation
    super.init(frame: .zero)
    content = placeholder
    attachmentDidChange = { [weak self] attached in self?.activate(attached) }
  }

  /// A load requires an operation supplied by its owner.
  @available(*, unavailable)
  public required init?(coder: NSCoder) { nil }

  private func activate(_ attached: Bool) {
    pending?.cancel()
    pending = nil
    guard attached else { return }
    pending = Task { [weak self, operation] in
      guard !Task.isCancelled else { return }
      await operation { [weak self] view in
        if !Task.isCancelled { self?.content = view }
      }
    }
  }
}

/// Keeps controls and their draft mounted as the owner publishes new form inputs.
final class ContentFormHost<Input>: NativeSlot {
  let input: NativeValue<Input>

  init(_ configuration: Input, build: (NativeValue<Input>) -> NativeView) {
    input = .local(configuration)
    super.init(frame: .zero)
    content = build(input)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
}

#if os(macOS)
  private final class FormMenu: NSPopUpButton {
    private let observer = NativeObservation()
    private var choose: ((Int) -> Void)?

    func bind<Value: Equatable>(
      _ selection: NativeValue<Value>, options: [(Value, String)],
      enabled: @escaping @MainActor (Value) -> Bool
    ) {
      let choices = NSMenu()
      choices.autoenablesItems = false
      for (index, option) in options.enumerated() {
        let item = choices.addItem(
          withTitle: option.1, action: #selector(pick(_:)), keyEquivalent: "")
        item.target = self
        item.tag = index
        item.isEnabled = enabled(option.0)
      }
      menu = choices
      lineBreakMode = .byTruncatingTail
      choose = { index in
        if options.indices.contains(index), enabled(options[index].0) {
          selection.value = options[index].0
        }
      }
      observer.bind(
        { selection.value },
        update: { [weak self] value in
          self?.selectItem(at: options.firstIndex { $0.0 == value } ?? -1)
        })
    }

    @objc private func pick(_ item: NSMenuItem) {
      guard isEnabled else { return }
      choose?(item.tag)
    }
  }
#endif

extension ContentField {
  /// Retains edits locally while an owner publishes its next snapshot.
  public convenience init(
    _ prompt: String, value: String, secure: Bool = false,
    lines: ClosedRange<Int> = 1...1, in context: NativeViewContext,
    onEdit: @escaping @MainActor (String) -> Void
  ) {
    self.init(
      prompt, text: Self.buffer(value, onEdit: onEdit), secure: secure, lines: lines, in: context)
  }

  /// Applies an external value and replaces the callback for subsequent edits.
  public func update(value: String, onEdit: @escaping @MainActor (String) -> Void) {
    bind(Self.buffer(value, onEdit: onEdit))
  }

  private static func buffer(_ value: String, onEdit: @escaping @MainActor (String) -> Void)
    -> NativeValue<String>
  {
    var buffer = value
    return NativeValue(
      get: { buffer },
      set: {
        buffer = $0
        onEdit($0)
      })
  }
}

/// Menus use the same commands as the toolbar and accessibility actions.
class ContentMenuHost: NativeSlot {
  let entries: @MainActor (NativeView) -> [TabMenuEntry]

  init(_ view: NativeView?, entries: @escaping @MainActor (NativeView) -> [TabMenuEntry]) {
    self.entries = entries
    super.init(frame: .zero)
    content = view
    #if os(iOS)
      addInteraction(UIContextMenuInteraction(delegate: self))
      accessibilityCustomActionsBlock = { [weak self] in
        guard let self else { return [] }
        return MobileTabMenu.accessible(self.entries(self)).map { item in
          UIAccessibilityCustomAction(name: item.title) { _ in
            item.run()
            return true
          }
        }
      }
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  #if os(macOS)
    override func menu(for event: NSEvent) -> NSMenu? {
      let commands = entries(self)
      guard !commands.isEmpty else { return nil }
      let menu = NSMenu()
      MacTabMenu.append(commands, to: menu)
      return menu
    }
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction] {
      entries(self).compactMap { entry in
        guard case .action(let item) = entry, item.enabled else { return nil }
        return NSAccessibilityCustomAction(name: item.title) {
          MainActor.assumeIsolated { item.run() }
          return true
        }
      }
    }
  #endif
}

#if os(iOS)
  extension ContentMenuHost: UIContextMenuInteractionDelegate {
    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
      let items = entries(self)
      guard !items.isEmpty else { return nil }
      return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
        MobileTabMenu.menu(items)
      }
    }
  }
#endif

extension NativeView {
  /// Opens the system share interface for the supplied text.
  public func shareContent(_ text: String) {
    #if os(macOS)
      NSSharingServicePicker(items: [text]).show(relativeTo: bounds, of: self, preferredEdge: .minY)
    #else
      presentFromFront(UIActivityViewController(activityItems: [text], applicationActivities: nil))
    #endif
  }

  /// Provides the view's spoken accessibility label.
  public func describeContent(_ label: String) {
    #if os(macOS)
      setAccessibilityLabel(label)
    #else
      accessibilityLabel = label
    #endif
  }

  /// Sets the view's opacity as a fraction of full visibility.
  public func fade(_ fraction: CGFloat) {
    #if os(macOS)
      alphaValue = fraction
    #else
      alpha = fraction
    #endif
  }
}

/// Places the trailing controls below the main label when they would crowd it out.
final class ContentPair: NativeLayoutView {
  private let leading: NativeView
  private let trailing: NativeView
  private let minimumLeading: CGFloat
  private let spacing: CGFloat

  init(
    _ leading: NativeView, _ trailing: NativeView, minimumLeading: CGFloat = 150,
    spacing: CGFloat = Theme.Spacing.medium
  ) {
    self.leading = leading
    self.trailing = trailing
    self.minimumLeading = minimumLeading
    self.spacing = spacing
    super.init(frame: .zero)
    addSubview(leading)
    addSubview(trailing)
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    position(width: limit.width, bounds: nil)
  }

  override func arrange(in rect: CGRect) { _ = position(width: rect.width, bounds: rect) }

  private func position(width proposed: CGFloat?, bounds: CGRect?) -> CGSize {
    let actionSize = trailing.contentSizeThatFits(width: proposed)
    let width =
      proposed ?? max(minimumLeading, leading.contentSizeThatFits().width) + spacing
      + actionSize.width
    let actionWidth = min(width, actionSize.width)
    let wraps = width < minimumLeading + spacing + actionWidth
    let titleWidth = wraps ? width : width - spacing - actionWidth
    let title = leading.contentSizeThatFits(width: titleWidth)
    let height =
      wraps ? title.height + spacing + actionSize.height : max(title.height, actionSize.height)
    if let rect = bounds {
      let rtl = isLayoutRightToLeft
      leading.place(
        in: CGRect(
          x: rtl ? rect.maxX - titleWidth : rect.minX,
          y: wraps ? rect.minY : rect.midY - title.height / 2, width: titleWidth,
          height: title.height))
      trailing.place(
        in: CGRect(
          x: rtl ? rect.minX : rect.maxX - actionWidth,
          y: wraps ? rect.maxY - actionSize.height : rect.midY - actionSize.height / 2,
          width: actionWidth, height: actionSize.height))
    }
    return CGSize(width: width, height: height)
  }
}

/// Centers a reading column, measuring its wrapped content at the same width it receives.
final class ContentColumn: NativeSlot {
  var maximum: CGFloat { didSet { if maximum != oldValue { invalidateMeasurement() } } }
  var insets: ContentInsets { didSet { if insets != oldValue { invalidateMeasurement() } } }

  init(_ child: NativeView, maximum: CGFloat, insets: ContentInsets = .init()) {
    self.maximum = maximum
    self.insets = insets
    super.init(frame: .zero)
    content = child
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? min(Theme.transcriptWidth, maximum) + insets.horizontal
    let available = min(maximum, max(0, width - insets.horizontal))
    let fit = content?.contentSizeThatFits(width: available, height: limit.height) ?? .zero
    return CGSize(width: width, height: fit.height + insets.vertical)
  }

  override func arrange(in rect: CGRect) {
    let area = insets.inset(rect, rtl: isLayoutRightToLeft)
    let width = min(maximum, area.width)
    content?.place(
      in: CGRect(x: area.midX - width / 2, y: area.minY, width: width, height: area.height))
  }
}

/// A negative selection means that the user has not answered yet.
@MainActor public final class ContentSegments: NativeSlot {
  private let selection: NativeValue<Int>
  private let observation = NativeObservation()
  #if os(macOS)
    private let picker: NSSegmentedControl
  #else
    private let picker: UISegmentedControl
  #endif

  /// Binds a row of labeled segments to the index of the selected option.
  public init(
    _ title: String, labels: [String], selection: NativeValue<Int>, in context: NativeViewContext
  ) {
    self.selection = selection
    #if os(macOS)
      picker = NSSegmentedControl(
        labels: labels, trackingMode: .selectOne, target: nil, action: nil)
    #else
      picker = UISegmentedControl(items: labels)
    #endif
    super.init(frame: .zero)
    picker.isEnabled = context.isEnabled
    picker.describeContent(title)
    #if os(macOS)
      picker.target = self
      picker.action = #selector(changed)
    #else
      picker.addTarget(self, action: #selector(changed), for: .valueChanged)
    #endif
    content = picker
    observation.bind {
      selection.value
    } update: { [weak picker] index in
      let value = labels.indices.contains(index) ? index : -1
      #if os(macOS)
        picker?.selectedSegment = value
      #else
        picker?.selectedSegmentIndex = value
      #endif
    }
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  @objc private func changed() {
    #if os(macOS)
      selection.value = picker.selectedSegment
    #else
      selection.value = picker.selectedSegmentIndex
    #endif
  }
}
