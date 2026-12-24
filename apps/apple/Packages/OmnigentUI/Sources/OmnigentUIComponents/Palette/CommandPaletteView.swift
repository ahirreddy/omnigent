import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Cross-platform command palette body backed by ``NativeSearchField`` and ``NativeListView``.
final class CommandPaletteView: NativeLayoutView {
  private var surface: PaletteSurface?
  private let searchField = NativeSearchField("", id: "palette-search")
  private let results = PaletteResultsList()
  private let back = NativeButton(
    "Back", symbol: "chevron.backward", id: "palette-back", iconOnly: true)
  private let close = NativeButton("Close", symbol: "xmark", id: "palette-close", iconOnly: true)
  private let scope = NativeSegments(label: "Search scope", id: "palette-scope")
  private let location = NativeLabel(
    font: .preferredFont(forTextStyle: .caption1), secondary: true, lines: 1)
  private let unavailable = NativeLabel(font: .preferredFont(forTextStyle: .caption1))
  private let help = NativeLabel(font: .preferredFont(forTextStyle: .caption1), secondary: true)
  private let shortcut = NativeLabel(
    font: .preferredFont(forTextStyle: .caption1), secondary: true, lines: 1)
  private let actions = NativeButton("", role: .link, id: "palette-show-actions")
  private let emptyIcon = NativeIcon(pointSize: 32, tintColor: .secondaryLabel)
  private let emptyTitle = NativeLabel(font: .preferredFont(forTextStyle: .title2))
  private let emptyDetail = NativeLabel(secondary: true)
  private let emptyStack: NativeStack
  private let resultArea: PaletteResultArea
  private let rootStack = NativeStack(.vertical)
  private var emptyState: PaletteEmptyState?
  private var lastLocale: Locale?
  private var needsSearchFocus = true

  override init(frame: CGRect) {
    emptyTitle.align(.center)
    emptyDetail.align(.center)
    emptyStack = NativeStack(
      .vertical, spacing: Theme.Spacing.small, alignment: .center,
      views: [emptyIcon, emptyTitle, emptyDetail])
    emptyStack.isHidden = true
    resultArea = PaletteResultArea(resultsView: results.view, emptyView: emptyStack)
    super.init(frame: frame)
    configureAccessibility(id: "command-palette", role: .group, isElement: true)
    #if os(macOS)
      searchField.searchField.controlSize = .large
      actions.font = help.font
      actions.keyEquivalent = "\r"
      actions.keyEquivalentModifierMask = .command
    #else
      actions.titleLabel?.font = help.font
    #endif
    searchField.onChange = { [weak self] in self?.surface?.onQueryChange($0) }
    searchField.onSubmit = { [weak self] in self?.surface?.onSubmit() }
    searchField.onEscape = { [weak self] in _ = self?.surface?.onEscape() }
    searchField.onMoveSelection = { [weak self] in self?.surface?.onMoveSelection($0) }
    back.onPress = { [weak self] in self?.surface?.back?() }
    close.onPress = { [weak self] in self?.surface?.dismiss() }
    actions.onPress = { [weak self] in self?.surface?.showActions?() }
    scope.onSelect = { [weak self] index in
      guard PaletteScope.allCases.indices.contains(index) else { return }
      self?.surface?.changeScope(PaletteScope.allCases[index])
    }

    let inset = Theme.Spacing.large
    let header = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(top: inset, leading: inset, bottom: Theme.Spacing.small, trailing: inset),
      alignment: .center)
    header.append(back)
    header.append(searchField, share: 1)
    header.append(close)

    let contextBar = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(
        top: Theme.Spacing.extraSmall, leading: inset,
        bottom: Theme.Spacing.small, trailing: inset),
      alignment: .center, views: [scope, unavailable])
    contextBar.appendSpace()
    contextBar.append(location)

    let footer = NativeStack(
      .horizontal, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.medium),
      alignment: .center, views: [help])
    footer.appendSpace()
    footer.append(actions)
    footer.append(shortcut)

    rootStack.setViews([header, contextBar, NativeRule(.horizontal)])
    rootStack.append(resultArea, share: 1)
    rootStack.append(NativeRule(.horizontal))
    rootStack.append(footer)
    addSubview(rootStack)
    attachmentDidChange = { [weak self] attached in
      if attached { self?.focusSearchIfNeeded() }
    }
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    rootStack.preferredSize(in: limit)
  }

  override func arrange(in rect: CGRect) { rootStack.place(in: rect) }

  func update(_ next: PaletteSurface, environment: NativeViewContext) {
    let previous = surface
    surface = next
    let enabled = environment.isEnabled

    if searchField.placeholder != next.placeholder { searchField.placeholder = next.placeholder }
    if searchField.value != next.query { searchField.value = next.query }
    if searchField.isEnabled != enabled { searchField.isEnabled = enabled }
    if next.searchFocused {
      needsSearchFocus = true
      focusSearchIfNeeded()
    }

    if lastLocale != next.locale {
      lastLocale = next.locale
      back.setTitle(String(localized: "Back", locale: next.locale))
      close.setTitle(String(localized: "Close", locale: next.locale))
      scope.configureAccessibility(label: String(localized: "Search scope", locale: next.locale))
      actions.setTitle(next.actionsTitle)
      shortcut.value = next.shortcut
    }

    if previous == nil || (previous?.back == nil) != (next.back == nil)
      || previous?.locale != next.locale
    {
      back.isHidden = next.back == nil
      help.value = next.keyHelp
    }
    if previous == nil || previous?.scope != next.scope {
      scope.isHidden = next.scope == nil
      let index = next.scope.flatMap { PaletteScope.allCases.firstIndex(of: $0) } ?? -1
      scope.show(PaletteScope.allCases.map(\.rawValue), selected: index)
    }
    if previous == nil || previous?.unavailableAction != next.unavailableAction {
      unavailable.isHidden = next.unavailableAction == nil
      unavailable.value = next.unavailableAction ?? ""
    }
    if previous?.contextTitle != next.contextTitle { location.value = next.contextTitle }
    if previous == nil || (previous?.showActions == nil) != (next.showActions == nil) {
      actions.isHidden = next.showActions == nil
      shortcut.isHidden = next.showActions != nil
    }
    for button in [back, close, actions] where button.isEnabled != enabled {
      button.isEnabled = enabled
    }
    if scope.isEnabled != enabled { scope.isEnabled = enabled }

    results.update(next.list, color: ThemeColor.selection.resolve(in: environment))

    if emptyState != next.empty {
      emptyState = next.empty
      emptyStack.isHidden = next.empty == nil
      if let state = next.empty {
        emptyTitle.value = state.title
        emptyDetail.value = state.detail ?? ""
        emptyDetail.isHidden = state.detail == nil
        emptyIcon.show(symbol: state.symbol, pointSize: 32, tintColor: .secondaryLabel)
      }
      resultArea.requestLayout()
    }
    rootStack.invalidateMeasurement()
  }

  private func focusSearchIfNeeded() {
    guard needsSearchFocus, isAttachedToWindow else { return }
    #if os(macOS)
      let alreadyFocused = searchField.searchField.currentEditor() != nil
    #else
      let alreadyFocused = searchField.searchField.isFirstResponder
    #endif
    guard !alreadyFocused else {
      needsSearchFocus = false
      return
    }
    RunLoop.main.perform { [weak self] in
      MainActor.assumeIsolated {
        guard let self, self.needsSearchFocus, self.isAttachedToWindow else { return }
        self.needsSearchFocus = false
        self.searchField.focus()
      }
    }
  }

  #if os(macOS)
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      if let editor = unsafe window?.firstResponder as? NSTextView, editor.hasMarkedText() {
        return super.performKeyEquivalent(with: event)
      }
      if let input = event.charactersIgnoringModifiers, let surface,
        surface.handle(
          input,
          modifiers: event.modifierFlags.intersection([.command, .control, .option, .shift]))
      {
        return true
      }
      return super.performKeyEquivalent(with: event)
    }
  #else
    override var keyCommands: [UIKeyCommand]? {
      guard let surface else { return nil }
      var shortcuts: [AppShortcut] = [
        .init(.upArrow, modifiers: []), .init(.downArrow, modifiers: []),
        .init(.escape, modifiers: []),
      ]
      if surface.showActions != nil {
        shortcuts += [.init(.return), .init(.return, modifiers: .control)]
      }
      if surface.switchRecent != nil {
        shortcuts += [.init("[", modifiers: .control), .init("]", modifiers: .control)]
      }
      return shortcuts.map { shortcut in
        let command = UIKeyCommand(
          input: shortcut.key.input, modifierFlags: shortcut.modifiers,
          action: #selector(handleKeyCommand(_:)))
        command.wantsPriorityOverSystemBehavior = true
        return command
      }
    }

    @objc private func handleKeyCommand(_ key: UIKeyCommand) {
      if let input = key.input { _ = surface?.handle(input, modifiers: key.modifierFlags) }
    }
  #endif
}

private final class PaletteResultArea: NativeLayoutView {
  private let resultsView: NativeView
  private let emptyView: NativeView

  init(resultsView: NativeView, emptyView: NativeView) {
    self.resultsView = resultsView
    self.emptyView = emptyView
    super.init(frame: .zero)
    addSubview(resultsView)
    addSubview(emptyView)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func arrange(in rect: CGRect) {
    resultsView.place(in: rect)
    guard !emptyView.isHidden else { return }
    let size = emptyView.contentSizeThatFits(width: max(0, rect.width - 2 * Theme.Spacing.large))
    emptyView.place(
      x: floor(rect.midX - size.width / 2), y: floor(rect.midY - size.height / 2),
      width: size.width, height: size.height)
  }
}

// MARK: - PaletteResultRowView

/// Cross-platform palette result row showing symbol, highlighted title/detail, breadcrumb, and shortcut.
final class PaletteResultRowView: NativeLayoutView {
  private let icon = NativeIcon(pointSize: 16, tintColor: .primaryLabel)
  private let name = NativeLabel(lines: 0)
  private let breadcrumb = NativeLabel(secondary: true, lines: 1)
  private let detail = NativeLabel(secondary: true, lines: 2)
  private let shortcut = NativeLabel(secondary: true, lines: 1)
  private let line: NativeStack
  private var entry: PaletteEntry?
  var activate: (() -> Bool)?

  override init(frame: CGRect) {
    let labels = NativeStack(
      .vertical, spacing: Theme.Spacing.tiny, views: [name, breadcrumb, detail])
    line = NativeStack(
      .horizontal, spacing: Theme.Spacing.medium,
      insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small),
      alignment: .center)
    line.append(icon, fixed: 24)
    line.append(labels, share: 1)
    line.append(shortcut)
    super.init(frame: frame)
    for child in [line as NativeView, labels, icon, name, breadcrumb, detail, shortcut] {
      child.configureAccessibility(isElement: false)
    }
    addSubview(line)
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let measured = line.preferredSize(in: limit)
    #if os(iOS)
      let minimum = Theme.Control.target
    #else
      let minimum: CGFloat = 32
    #endif
    return CGSize(width: measured.width, height: max(minimum, measured.height))
  }

  override func arrange(in rect: CGRect) { line.place(in: rect) }

  func show(
    _ next: PaletteEntry, highlighted: (title: AttributedString, detail: AttributedString),
    selected: Bool, selectionColor: NativeColor, activate: (() -> Bool)? = nil
  ) {
    self.activate = activate
    let labelFont = NativeFont.preferredFont(forTextStyle: .callout)
    let captionFont = NativeFont.preferredFont(forTextStyle: .caption1)
    if entry?.symbol != next.symbol {
      icon.show(symbol: next.symbol, pointSize: labelFont.pointSize, tintColor: .primaryLabel)
    }
    name.attributedText = PaletteEntry.styled(
      highlighted.title, size: labelFont.pointSize, weight: .medium)
    detail.attributedText = PaletteEntry.styled(
      highlighted.detail, size: captionFont.pointSize, weight: .regular)
    detail.isHidden = next.detail.isEmpty
    if let crumb = next.breadcrumb {
      breadcrumb.attributedText = crumb.attributedCaption(font: captionFont)
    }
    breadcrumb.isHidden = next.breadcrumb == nil
    shortcut.font = .monospaced(size: captionFont.pointSize, weight: .regular)
    shortcut.value = next.shortcut
    shortcut.isHidden = next.shortcut.isEmpty
    setOpacity(next.isEnabled ? 1 : 0.45)
    configureAccessibility(
      id: "palette-result-\(next.id)", label: next.accessibilityLabel, role: .button,
      isElement: true, selected: selected)
    #if os(iOS)
      if next.isEnabled {
        accessibilityTraits.remove(.notEnabled)
      } else {
        accessibilityTraits.insert(.notEnabled)
      }
    #endif
    mark(selected, color: selectionColor)
    entry = next
    invalidateMeasurement()
  }

  func mark(_ selected: Bool, color: NativeColor) {
    setSurface(background: selected ? color : nil)
    configureAccessibility(selected: selected)
  }

  #if os(macOS)
    override func accessibilityPerformPress() -> Bool { activate?() ?? false }
  #else
    override func accessibilityActivate() -> Bool { activate?() ?? false }
  #endif
}

// MARK: - PaletteStatusRowView

/// Cross-platform palette search status row showing spinner, failure message + Retry, or Show more.
final class PaletteStatusRowView: NativeLayoutView {
  private let spinner = NativeSpinner(size: .small, spinning: false)
  private let warning = NativeIcon(
    symbol: "exclamationmark.triangle", pointSize: 16, tintColor: .secondaryLabel)
  private let message = NativeLabel(
    font: .preferredFont(forTextStyle: .callout), secondary: true)
  private let detail = NativeLabel(
    font: .preferredFont(forTextStyle: .caption1), secondary: true, lines: 2)
  private let button = NativeButton("", role: .link)
  private let labels: NativeStack
  private let line = NativeStack(
    .horizontal, spacing: Theme.Spacing.small,
    insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small),
    alignment: .center)
  private var content: PaletteSearchStatus.Content?

  override init(frame: CGRect) {
    labels = NativeStack(.vertical, spacing: Theme.Spacing.tiny, views: [message, detail])
    super.init(frame: frame)
    spinner.configureAccessibility(isElement: false)
    warning.configureAccessibility(isElement: false)
    line.append(spinner)
    line.append(warning)
    line.append(labels, share: 1)
    line.append(button)
    addSubview(line)
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let measured = line.preferredSize(in: limit)
    return CGSize(width: measured.width, height: max(36, measured.height))
  }

  override func arrange(in rect: CGRect) { line.place(in: rect) }

  func show(_ status: PaletteSearchStatus) {
    button.onPress = status.action
    let next = status.content
    guard content != next else { return }
    content = next
    spinner.isHidden = next != .searching
    spinner.isSpinning = next == .searching
    message.identify(next == .searching ? "palette-searching" : nil)
    message.value = next.message ?? ""
    labels.isHidden = next.message == nil
    warning.isHidden = next.failure == nil
    detail.isHidden = next.failure == nil
    detail.value = next.failure ?? ""
    button.isHidden = next.button == nil
    button.buttonRole = next.failure != nil ? .standard : .link
    button.setTitle(next.button?.title ?? "")
    button.identify(next.button?.identifier)
    invalidateMeasurement()
  }
}
