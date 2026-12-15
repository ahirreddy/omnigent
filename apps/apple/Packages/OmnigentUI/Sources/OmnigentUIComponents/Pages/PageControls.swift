import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension ContentField {
  func focusWhenShown() {
    attachmentDidChange = { [weak self] attached in
      guard attached else { return }
      self?.attachmentDidChange = nil
      Task { @MainActor [weak self] in
        guard let self, self.contentIsAttached else { return }
        self.focus()
      }
    }
  }
}

/// Retains both editors and the submit button while a form validates or submits.
final class PageSheet: NativeLayoutView {
  let fields = NativeStack(spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.large))
  private let validation = NativeObservation()
  private let title: ContentLabel
  private let cancel: ContentAction
  private let submit: ContentAction
  private let spinner = inspectorSpinner()
  private let actions = NativeStack(
    .horizontal, spacing: Theme.Spacing.small,
    insets: .init(Theme.Spacing.large))
  private let context: NativeViewContext
  #if os(iOS)
    private var navigationItem: UINavigationItem?
    private var confirmItem: UIBarButtonItem?
  #endif

  init(
    _ name: String, action: String, identifier: String, in context: NativeViewContext,
    cancel: @escaping @MainActor () -> Void, submit: @escaping @MainActor () -> Void
  ) {
    self.context = context
    self.title = contentLabel(name, font: context.font(.headline), lines: 1)
    self.cancel = ContentAction("Cancel", in: context, action: cancel)
    self.submit = ContentAction(action, in: context, action: submit)
    super.init(frame: .zero)
    self.submit.identify(identifier)
    let body = NativeStack()
    #if os(macOS)
      title.setAccessibilityRole(.init(rawValue: "AXHeading"))
      body.append(
        NativeStack(
          insets: .init(top: Theme.Spacing.large, leading: Theme.Spacing.large), views: [title]))
      body.append(NativeScrollPane(content: fields), share: 1)
      body.append(contentDivider())
      self.cancel.keyEquivalent = "\u{1b}"
      self.submit.keyEquivalent = "\r"
      for button in [self.cancel, self.submit] {
        button.isBordered = true
        button.bezelStyle = .push
        button.controlSize = .large
      }
      actions.append(spinner)
      actions.appendSpace()
      actions.append(self.cancel)
      actions.append(self.submit)
      body.append(actions)
    #else
      actions.append(self.cancel)
      actions.append(title, share: 1)
      actions.append(spinner)
      actions.append(self.submit)
      body.append(actions)
      body.append(NativeScrollPane(content: fields), share: 1)
      attachmentDidChange = { [weak self] attached in
        if attached { self?.installNavigation(title: name, action: action, identifier: identifier) }
      }
    #endif
    spinner.isHidden = true
    addSubview(body)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  struct Validation {
    let enabled: Bool
    var busy = false
    var canCancelWhileBusy = false
    var reason: String?
  }

  func validate(_ read: @escaping @MainActor () -> Validation) {
    validation.observe { [weak self] in
      guard let self else { return }
      let state = read()
      self.submit.isEnabled = self.context.isEnabled && state.enabled && !state.busy
      self.cancel.isEnabled = !state.busy || state.canCancelWhileBusy
      self.submit.explain(state.reason)
      self.spinner.isHidden = !state.busy
      self.actions.invalidateMeasurement()
      self.context.setInteractiveDismissDisabled(!self.cancel.isEnabled)
      #if os(iOS)
        self.refreshNavigation()
      #endif
    }
  }

  #if os(iOS)
    private func installNavigation(title: String, action: String, identifier: String) {
      guard let owner = containingController, owner.navigationController != nil else { return }
      let item = owner.navigationItem
      navigationItem = item
      item.title = title
      item.largeTitleDisplayMode = .never
      item.leftBarButtonItem = UIBarButtonItem(
        systemItem: .cancel,
        primaryAction: UIAction { [weak self] _ in
          self?.cancel.invoke()
        })
      confirmItem = UIBarButtonItem(
        title: action, primaryAction: UIAction { [weak self] _ in self?.submit.invoke() })
      confirmItem?.accessibilityIdentifier = identifier
      actions.isHidden = true
      refreshNavigation()
      invalidateMeasurement()
    }

    private func refreshNavigation() {
      guard let item = navigationItem else { return }
      item.leftBarButtonItem?.isEnabled = cancel.isEnabled
      confirmItem?.isEnabled = submit.isEnabled
      if spinner.isHidden {
        item.rightBarButtonItem = confirmItem
      } else {
        let indicator = UIActivityIndicatorView(style: .medium)
        indicator.startAnimating()
        item.rightBarButtonItem = UIBarButtonItem(customView: indicator)
      }
    }
  #endif
}

extension ContentAction {
  @discardableResult
  func pageButton(primary: Bool = false) -> Self {
    #if os(macOS)
      isBordered = true
      bezelStyle = .push
      bezelColor = primary ? .controlAccentColor : nil
    #else
      var style = primary ? UIButton.Configuration.filled() : .tinted()
      style.title = configuration?.title
      style.image = configuration?.image
      style.imagePadding = 5
      configuration = style
    #endif
    return self
  }
}

extension NativeViewContext {
  func pageHeading(_ title: String) -> NativeView {
    let heading = contentLabel(title, font: font(.title1, weight: .bold))
    #if os(macOS)
      heading.setAccessibilityRole(.init(rawValue: "AXHeading"))
    #else
      heading.accessibilityTraits.insert(.header)
    #endif
    return heading
  }
}

extension PageColumn {
  func applyGutter(in context: NativeViewContext) {
    fields.insets = .init(
      horizontal: AutomationStyle.gutter(context.layoutWidth),
      vertical: Theme.Spacing.extraLarge)
  }
}

extension NativeView {
  func pageContext(_ context: NativeViewContext, width: CGFloat, narrowBelow: CGFloat = 560)
    -> NativeViewContext
  {
    var copy = context
    copy.presentationAnchor = self
    #if os(iOS)
      if traitCollection.horizontalSizeClass == .compact { copy.layoutWidth = .compact }
    #endif
    if width > 0 && width < narrowBelow { copy.layoutWidth = .compact }
    return copy
  }
}

/// Refresh compact controls on size class changes while preserving the body and its scroll offset.
class AdaptivePage: NativeLayoutView {
  private var lastContext = NativeViewContext()
  private(set) var context = NativeViewContext()
  var narrowBelow: CGFloat { 560 }

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(iOS)
      registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (view: Self, _) in
        view.requestLayout()
      }
    #endif
  }

  func show(in context: NativeViewContext) {
    lastContext = context
    redraw(width: bounds.width)
  }

  func redraw(width: CGFloat) {
    context = pageContext(lastContext, width: width, narrowBelow: narrowBelow)
    render()
  }

  func render() {}

  override func arrange(in rect: CGRect) {
    let next = pageContext(lastContext, width: rect.width, narrowBelow: narrowBelow)
    if context.layoutWidth != next.layoutWidth { redraw(width: rect.width) }
    super.arrange(in: rect)
  }
}

/// Hover belongs to the card, so hovering its secondary menu also highlights it.
final class PageCard: ContentMenuHost {
  #if os(macOS)
    private let surface: NativeStack
    private let context: NativeViewContext
  #endif

  init(
    _ stack: NativeStack, in context: NativeViewContext,
    entries: @escaping @MainActor (NativeView) -> [TabMenuEntry] = { _ in [] }
  ) {
    #if os(macOS)
      self.context = context
      surface = stack
    #endif
    super.init(stack, entries: entries)
    stack.backdrop = AutomationStyle.card(in: context)
    #if os(macOS)
      addTrackingArea(
        NSTrackingArea(
          rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited],
          owner: self))
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  #if os(macOS)
    override func mouseEntered(with event: NSEvent) {
      surface.backdrop = AutomationStyle.card(in: context, highlighted: true)
    }

    override func mouseExited(with event: NSEvent) {
      surface.backdrop = AutomationStyle.card(in: context)
    }
  #endif
}

extension NativeViewContext {
  func pageGrid<Item>(
    _ items: [Item], columns: Int, spacing: CGFloat = Theme.Spacing.medium,
    cell: (Item) -> NativeView
  ) -> NativeStack {
    let count = layoutWidth == .compact ? 1 : max(1, columns)
    let grid = NativeStack(spacing: spacing)
    for index in stride(from: 0, to: items.count, by: count) {
      let row = NativeStack(.horizontal, spacing: spacing, alignment: .fill)
      for offset in 0..<count {
        if index + offset < items.count {
          row.append(cell(items[index + offset]), share: 1)
        } else {
          row.appendSpace()
        }
      }
      grid.append(row)
    }
    return grid
  }
}
