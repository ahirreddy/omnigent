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
