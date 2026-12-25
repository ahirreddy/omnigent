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
    private let toggle = NativeToggle()
  #endif

  /// Creates a toggle with a visible label and optional accessibility identifier.
  public init(
    _ title: String, isOn selection: NativeValue<Bool>, identifier: String? = nil,
    in context: NativeViewContext
  ) {
    self.selection = selection
    super.init(frame: .zero)
    toggle.configureAccessibility(id: identifier, label: title)
    toggle.isEnabled = context.isEnabled
    configurePlatformToggle(title, in: context)
    observer.bind({ selection.value }, update: { [weak self] value in self?.syncToggle(value) })
  }

  /// Unavailable coder initializer.
  @available(*, unavailable)
  public required init?(coder: NSCoder) { nil }

  /// Controls whether the user can change the selection.
  public func setEnabled(_ enabled: Bool) { toggle.isEnabled = enabled }
}

extension NativeViewContext {
  /// Builds a heading that VoiceOver can navigate to.
  public func formHeading(_ text: String) -> NativeView {
    let heading = contentLabel(text, font: font(.headline))
    heading.configureAccessibility(role: .header)
    return heading
  }

  /// Displays supporting text in the form's caption style.
  public func formDetail(_ text: String, color: NativeColor = .secondaryText) -> NativeView {
    contentLabel(text, font: font(.caption1), color: color)
  }

  /// Groups controls on a card under an optional heading.
  public func formSection(_ title: String? = nil, views: [NativeView] = []) -> NativeStack {
    let section = NativeStack(
      .vertical, spacing: Theme.Spacing.medium, insets: ContentInsets(Theme.Spacing.large),
      views: (title.map { [formHeading($0)] } ?? []) + views)
    section.backdrop = ThemeBackdrop(.card(tint: .surface, stroke: .border), in: self, radius: 12)
    return section
  }

  func stackedField(_ title: String, _ control: NativeView) -> NativeView {
    NativeStack(
      spacing: Theme.Spacing.small,
      views: [contentLabel(title, font: font(.callout), color: .secondaryText), control])
  }

  /// Presents a labeled choice menu with each option's current availability.
  public func formChoice<Value: Equatable>(
    _ title: String, selection: NativeValue<Value>, options: [(Value, String)],
    identifier: String? = nil, stacked: Bool = false,
    enabled: @escaping @MainActor (Value) -> Bool = { _ in true }
  ) -> NativeView {
    let control = BoundChoicePicker(
      title, selection: selection, options: options, identifier: identifier, stacked: stacked,
      isEnabled: isEnabled && !options.isEmpty, enabled: enabled)
    return stacked
      ? stackedField(title, control) : ContentPair(contentLabel(title, font: font(.body)), control)
  }
}

private final class BoundChoicePicker: NativeSlot {
  private let observer = NativeObservation()

  init<Value: Equatable>(
    _ title: String, selection: NativeValue<Value>, options: [(Value, String)],
    identifier: String?, stacked: Bool, isEnabled: Bool,
    enabled: @escaping @MainActor (Value) -> Bool
  ) {
    let items = options.enumerated().map { index, option in
      NativeMenuItem(title: option.1, identifier: String(index), isEnabled: enabled(option.0))
    }
    let picker = NativeChoicePicker(items: items, label: title, id: identifier) { chosen in
      if let index = Int(chosen), options.indices.contains(index), enabled(options[index].0) {
        selection.value = options[index].0
      }
    }
    picker.isEnabled = isEnabled
    picker.configureFormStyle(stacked: stacked)
    super.init(frame: .zero)
    content = picker
    observer.bind(
      { selection.value },
      update: { [weak picker] value in
        guard let picker else { return }
        let index = options.firstIndex { $0.0 == value }
        picker.selectedID = index.map(String.init)
        picker.syncFormSelection(title: title, selectedLabel: index.map { options[$0].1 })
      })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
}

/// Runs an asynchronous load for the lifetime of its mounted view.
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

  /// Unavailable coder initializer.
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

extension ContentField {
  /// Retains edits locally while an owner publishes its next snapshot.
  public convenience init(
    _ prompt: String, value: String, secure: Bool = false, lines: ClosedRange<Int> = 1...1,
    in context: NativeViewContext, onEdit: @escaping @MainActor (String) -> Void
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

class ContentMenuHost: NativeSlot {
  let entries: @MainActor (NativeView) -> [TabMenuEntry]

  init(_ view: NativeView?, entries: @escaping @MainActor (NativeView) -> [TabMenuEntry]) {
    self.entries = entries
    super.init(frame: .zero)
    content = view
    configurePlatformContextMenu()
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

extension NativeView {
  /// Provides the view's spoken accessibility label.
  public func describeContent(_ label: String) { configureAccessibility(label: label) }

  /// Sets the view's opacity as a fraction of full visibility.
  public func fade(_ fraction: CGFloat) { setOpacity(fraction) }
}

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
        x: rtl ? rect.maxX - titleWidth : rect.minX,
        y: wraps ? rect.minY : rect.midY - title.height / 2, width: titleWidth,
        height: title.height)
      trailing.place(
        x: rtl ? rect.minX : rect.maxX - actionWidth,
        y: wraps ? rect.maxY - actionSize.height : rect.midY - actionSize.height / 2,
        width: actionWidth, height: actionSize.height)
    }
    return CGSize(width: width, height: height)
  }
}

final class ContentColumn: NativeSlot {
  var maximum: CGFloat { didSet { if maximum != oldValue { invalidateMeasurement() } } }
  var insets: ContentInsets { didSet { if insets != oldValue { invalidateMeasurement() } } }

  init(_ child: NativeView, maximum: CGFloat, insets: ContentInsets = .zero) {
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
    content?.place(x: area.midX - width / 2, y: area.minY, width: width, height: area.height)
  }
}

/// Bound segmented control where a negative selection means no option is chosen.
@MainActor public final class ContentSegments: NativeSlot {
  private let observation = NativeObservation()
  private let picker: NativeSegments

  /// Binds a row of labeled segments to the index of the selected option.
  public init(
    _ title: String, labels: [String], selection: NativeValue<Int>, in context: NativeViewContext
  ) {
    picker = NativeSegments(label: title)
    super.init(frame: .zero)
    picker.isEnabled = context.isEnabled
    picker.show(labels, selected: -1)
    picker.onSelect = { selection.value = $0 }
    content = picker
    observation.bind(
      { selection.value },
      update: { [weak picker] index in
        guard let picker else { return }
        if labels.indices.contains(index) {
          picker.show(labels, selected: index)
        } else {
          picker.clearSelection()
        }
      })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
}

#if os(macOS)
  extension ContentToggle {
    fileprivate func configurePlatformToggle(_ title: String, in context: NativeViewContext) {
      toggle.setButtonType(.switch)
      toggle.title = title
      toggle.font = context.font(.body)
      toggle.target = self
      toggle.action = #selector(changed)
      content = toggle
    }

    fileprivate func syncToggle(_ value: Bool) { toggle.state = value ? .on : .off }
    @objc private func changed() { selection.value = toggle.state == .on }
  }

  extension NativeChoicePicker {
    fileprivate func configureFormStyle(stacked: Bool) {
      lineBreakMode = .byTruncatingTail
      if stacked { controlSize = .large }
    }

    fileprivate func syncFormSelection(title: String, selectedLabel: String?) {
      if selectedLabel == nil { selectItem(at: -1) }
    }
  }

  extension ContentMenuHost {
    fileprivate func configurePlatformContextMenu() {}
  }

  extension NativeView {
    /// Opens the system share interface for the supplied text.
    public func shareContent(_ text: String) {
      NSSharingServicePicker(items: [text]).show(relativeTo: bounds, of: self, preferredEdge: .minY)
    }
  }
#else
  extension ContentToggle {
    fileprivate func configurePlatformToggle(_ title: String, in context: NativeViewContext) {
      toggle.onChange = { [selection] in selection.value = $0 }
      let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
      row.append(contentLabel(title, font: context.font(.body)), share: 1)
      row.append(toggle)
      content = row
    }

    fileprivate func syncToggle(_ value: Bool) { toggle.isOn = value }
  }

  extension NativeChoicePicker {
    fileprivate func configureFormStyle(stacked: Bool) {
      guard stacked else { return }
      contentHorizontalAlignment = .leading
      configuration?.background.backgroundColor = .tertiarySystemFill
      configuration?.contentInsets = NSDirectionalEdgeInsets(
        top: 10, leading: 12, bottom: 10, trailing: 12)
    }

    fileprivate func syncFormSelection(title: String, selectedLabel: String?) {
      let label = selectedLabel ?? title
      configuration?.title = label
      configureAccessibility(label: "\(title), \(label)")
    }
  }

  extension ContentMenuHost: UIContextMenuInteractionDelegate {
    fileprivate func configurePlatformContextMenu() {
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
    }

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

  extension NativeView {
    /// Opens the system share interface for the supplied text.
    public func shareContent(_ text: String) {
      presentFromFront(UIActivityViewController(activityItems: [text], applicationActivities: nil))
    }
  }
#endif
