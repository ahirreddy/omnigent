import CoreGraphics
import Foundation
public import OmnigentPlatform
import OmnigentWorkspaceUI

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The terminals a session's agent declares, as the new-tab page offers them.
nonisolated public enum NewTabTerminals: Hashable, Sendable {
  /// Not known yet: Terminal starts the default shell.
  case unknown
  /// The declared names; empty when the agent declares none.
  case declared([String])
}

/// Why a streamed browser cannot be opened immediately.
nonisolated public enum RemoteBrowserLaunchIssue: Hashable, Sendable {
  case unconfirmed, serverDisabled, sandboxUnavailable, offline, missingConnector

  var menuTitle: String {
    switch self {
    case .unconfirmed: "Remote Browser (check availability)"
    case .serverDisabled: "Remote Browser (unavailable on this server)"
    case .sandboxUnavailable: "Remote Chrome (requires a running sandbox)"
    case .offline: "Remote Browser (reconnect)"
    case .missingConnector: "Remote Browser (unavailable in this build)"
    }
  }

  /// The explanation shown on the New Tab page.
  public var detail: String {
    switch self {
    case .unconfirmed: "Check this server and open a live browser on the session’s host."
    case .serverDisabled: "Enable remote browser streaming on the server, then try again."
    case .sandboxUnavailable: "Open one of your own running sandbox sessions to use Remote Chrome."
    case .offline: "Reconnect to this server to open a live browser."
    case .missingConnector: "This build cannot stream a remote browser."
    }
  }
}

/// What the new-tab page offers. Everything opens in the page's session.
nonisolated public struct NewTabPageState: Hashable, Sendable {
  /// The session the page's tabs open in.
  public var sessionTitle: String?
  /// Whether this build can open a browser tab.
  public var canOpenBrowser: Bool
  /// The terminals the session's agent declares.
  public var terminals: NewTabTerminals
  /// The remote browser profiles on the agent's machine; empty offers the default profile.
  public var remoteBrowserProfiles: [String]
  /// The host shares its session Chrome instead of creating a tab in a profile.
  public var usesRemoteChrome: Bool
  /// The reason the remote entry offers recovery or instructions.
  public var remoteBrowserIssue: RemoteBrowserLaunchIssue?
  /// The server explicitly declined remote browser support.
  public var remoteBrowserUnavailable: Bool {
    get { remoteBrowserIssue == .serverDisabled }
    set { remoteBrowserIssue = newValue ? .serverDisabled : nil }
  }

  /// Creates the new-tab page state for a session.
  public init(
    sessionTitle: String? = nil, canOpenBrowser: Bool = false,
    terminals: NewTabTerminals = .unknown, remoteBrowserProfiles: [String] = [],
    usesRemoteChrome: Bool = false,
    remoteBrowserUnavailable: Bool = false, remoteBrowserIssue: RemoteBrowserLaunchIssue? = nil
  ) {
    self.sessionTitle = sessionTitle
    self.canOpenBrowser = canOpenBrowser
    self.terminals = terminals
    self.remoteBrowserProfiles = remoteBrowserProfiles
    self.usesRemoteChrome = usesRemoteChrome
    self.remoteBrowserIssue =
      remoteBrowserIssue ?? (remoteBrowserUnavailable ? .serverDisabled : nil)
  }

  /// The primary launch always uses the default profile when the host offers it.
  public var remoteBrowserProfile: String {
    remoteBrowserProfiles.contains("default") ? "default" : remoteBrowserProfiles.first ?? "default"
  }

  var otherRemoteBrowserProfiles: [String] {
    remoteBrowserProfiles.filter { $0 != remoteBrowserProfile }
  }
}

/// What the new-tab page does. Each action replaces the new tab with what it opens in the session.
public struct NewTabPageActions {
  /// Opens the current session’s linked pull request list.
  public var openPullRequests: (@MainActor () -> Void)?
  /// Start a side chat of the session; `nil` hides it.
  public var newSideChat: (@MainActor () -> Void)?
  /// Open a new terminal by declared name, or `nil` to resolve via ``PreferredTerminal``.
  public var newTerminal: (@MainActor (String?) -> Void)?
  /// Open a browser tab.
  public var openBrowser: (@MainActor () -> Void)?
  /// Open a remote browser tab in a profile; `nil` hides it.
  public var openRemoteBrowser: (@MainActor (String) -> Void)?
  /// Checks availability and launches, or reconnects an offline window.
  public var recoverRemoteBrowser: (@MainActor () -> Void)?

  /// Creates the new-tab page actions.
  public init(
    newSideChat: (@MainActor () -> Void)? = nil,
    newTerminal: (@MainActor (String?) -> Void)? = nil,
    openBrowser: (@MainActor () -> Void)? = nil,
    openRemoteBrowser: (@MainActor (String) -> Void)? = nil
  ) {
    self.newSideChat = newSideChat
    self.newTerminal = newTerminal
    self.openBrowser = openBrowser
    self.openRemoteBrowser = openRemoteBrowser
  }

  func browser(in state: NewTabPageState) -> (@MainActor () -> Void)? {
    state.canOpenBrowser ? openBrowser : nil
  }

  func offersLaunchers(in state: NewTabPageState) -> Bool {
    openPullRequests != nil || newSideChat != nil || newTerminal != nil || browser(in: state) != nil
      || openRemoteBrowser != nil || state.remoteBrowserIssue != nil
  }
}

/// What a session opens in a new tab, as both the New Tab page and the + button's menu offer it.
public struct NewTabOptions {
  /// What the session offers.
  public var state: NewTabPageState
  /// What opens each of them in a new tab.
  public var actions: NewTabPageActions

  /// Creates the new-tab options for a session.
  public init(state: NewTabPageState, actions: NewTabPageActions) {
    self.state = state
    self.actions = actions
  }
}

/// The new-tab page (Command-T): a side chat, terminal, browser or remote browser in the session.
public struct NewTabPage {
  private let state: NewTabPageState
  private let actions: NewTabPageActions

  /// Creates the new-tab page.
  public init(state: NewTabPageState, actions: NewTabPageActions) {
    self.state = state
    self.actions = actions
  }

  /// Builds the launcher grid for the current session.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let page = NewTabSurface(frame: .zero)
    update(page, in: context)
    return page
  }

  /// Updates available destinations and the preferred terminal.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? NewTabSurface)?.show(NewTabOptions(state: state, actions: actions), in: context)
  }
}

// MARK: - NewTabLauncher

/// A launcher and its optional secondary menu, in the same order on the page and in the tab menu.
enum NewTabLauncher: Equatable, Identifiable {
  case sideChat
  case terminal(NewTabTerminals, selected: String?)
  case pullRequests
  case browser
  case remote(profile: String, others: [String], chrome: Bool = false)
  case recovery(RemoteBrowserLaunchIssue, enabled: Bool)

  var id: String {
    switch self {
    case .sideChat: "side-chat"
    case .terminal: "terminal"
    case .pullRequests: "pull-requests"
    case .browser: "browser"
    case .remote, .recovery: "remote-browser"
    }
  }

  var title: String {
    switch self {
    case .sideChat: "Side Chat"
    case .terminal: "Terminal"
    case .pullRequests: "Pull Requests"
    case .browser: "Browser"
    case .remote(_, _, true): "Remote Chrome"
    case .remote, .recovery: "Remote Browser"
    }
  }

  var symbol: String {
    switch self {
    case .sideChat: TabKind.sideChat.systemImage
    case .terminal: "terminal"
    case .pullRequests: TabKind.pullRequest.systemImage
    case .browser: "globe"
    case .remote, .recovery: TabKind.remoteBrowser.systemImage
    }
  }

  var detail: String {
    switch self {
    case .sideChat: "Ask about this session without interrupting it"
    case .terminal(.unknown, _): "A shell in this session's sandbox"
    case .terminal(.declared(let names), _) where names.isEmpty:
      "This session's agent declares no terminals"
    case .terminal(.declared(let names), _) where names.count == 1: names[0]
    case .terminal: "A terminal in this session"
    case .pullRequests: "Pull requests linked to this session"
    case .browser: "Open this server's web app"
    case .remote: "Stream live video from this session’s host"
    case .recovery(let issue, _): issue.detail
    }
  }

  var enabled: Bool {
    switch self {
    case .terminal(.declared(let names), _): !names.isEmpty
    case .recovery(_, let enabled): enabled
    default: true
    }
  }

  var choices: [String] {
    switch self {
    case .terminal(.declared(let names), _) where names.count > 1: names
    case .remote(_, let others, _): others
    default: []
    }
  }

  var menuTitle: String {
    switch self {
    case .terminal(.declared(let names), let selected?) where names.count > 1:
      "Terminal (\(selected))"
    case .recovery(let issue, _): issue.menuTitle
    default: title
    }
  }

  func open(using actions: NewTabPageActions) {
    guard enabled else { return }
    switch self {
    case .sideChat: actions.newSideChat?()
    case .terminal(_, let selected): actions.newTerminal?(selected)
    case .pullRequests: actions.openPullRequests?()
    case .browser: actions.openBrowser?()
    case .remote(let profile, _, _): actions.openRemoteBrowser?(profile)
    case .recovery: actions.recoverRemoteBrowser?()
    }
  }
}

extension NewTabOptions {
  func launchers(preferred: String?) -> [NewTabLauncher] {
    var result: [NewTabLauncher] = []
    if actions.newSideChat != nil { result.append(.sideChat) }
    if actions.newTerminal != nil {
      switch state.terminals {
      case .unknown: result.append(.terminal(.unknown, selected: nil))
      case .declared(let names):
        result.append(
          .terminal(
            state.terminals, selected: PreferredTerminal.resolve(names, preferred: preferred)))
      }
    }
    if actions.openPullRequests != nil { result.append(.pullRequests) }
    if actions.browser(in: state) != nil { result.append(.browser) }
    if actions.openRemoteBrowser != nil {
      result.append(
        .remote(
          profile: state.remoteBrowserProfile, others: state.otherRemoteBrowserProfiles,
          chrome: state.usesRemoteChrome))
    } else if let issue = state.remoteBrowserIssue {
      result.append(.recovery(issue, enabled: actions.recoverRemoteBrowser != nil))
    }
    return result
  }

  func menuEntries(preferred: String?, locale: Locale, remember: @escaping (String) -> Void)
    -> [TabMenuEntry]
  {
    launchers(preferred: preferred).flatMap { launcher -> [TabMenuEntry] in
      let help: String? =
        switch launcher {
        case .remote, .recovery: launcher.detail
        default: nil
        }
      let open = TabMenuEntry.action(
        .init(
          title: launcher.menuTitle, symbol: launcher.symbol, identifier: "tab-new-\(launcher.id)",
          help: help, enabled: launcher.enabled
        ) { launcher.open(using: actions) })
      guard !launcher.choices.isEmpty else { return [open] }
      switch launcher {
      case .terminal(_, let selected):
        let choices = launcher.choices.filter { $0 != selected }.map { name in
          TabMenuEntry.action(
            .init(title: name, identifier: "tab-new-terminal-\(name)") {
              remember(name)
              actions.newTerminal?(name)
            })
        }
        return [
          open,
          .submenu(
            String(localized: "Other Terminals", locale: locale), choices,
            symbol: "terminal", identifier: "tab-new-other-terminals"),
        ]
      case .remote:
        let choices = launcher.choices.map { profile in
          TabMenuEntry.action(
            .init(title: profile, identifier: "tab-new-remote-browser-\(profile)") {
              actions.openRemoteBrowser?(profile)
            })
        }
        return [
          open,
          .submenu(
            String(localized: "Other Browser Profiles", locale: locale), choices,
            symbol: "person.2", identifier: "tab-new-remote-browser-profiles"),
        ]
      default: return [open]
      }
    }
  }
}

// MARK: - Native New Tab Surface

private struct NewTabPageStyle: Equatable {
  let title, body, label, caption: NativeFont
  let primary, secondary, surface, border, hover: NativeColor
  let borderWidth: CGFloat
  let rtl: Bool

  init(_ values: NativeViewContext) {
    title = values.font(.title2, weight: .semibold)
    body = values.font(.body)
    label = values.font(.callout, weight: .medium)
    caption = values.font(.caption1)
    primary = ThemeColor.primary.resolve(in: values)
    secondary = Theme.secondary.resolve(in: values)
    surface = ThemeColor.surface.resolve(in: values)
    border = ThemeColor.border.resolve(in: values)
    borderWidth = values.colorSchemeContrast == .increased ? 1.5 : 0.5
    hover = ThemeColor.hover.resolve(in: values)
    rtl = values.isRightToLeft
  }
}

private final class NewTabSurface: NativeLayoutView {
  private let canvas = ThemeBackdrop(.canvas, in: .init())
  private let grid = NewTabPageGrid(frame: .zero)
  private let scroll: NativeScrollPane
  private let observation = NativeObservation()
  private var selection: StoredPreference<String>?
  private var store: UserDefaults?

  override init(frame: CGRect) {
    scroll = NativeScrollPane(content: grid)
    super.init(frame: frame)
    identify("newtab-page")
    addSubview(canvas)
    addSubview(scroll)
  }

  func show(_ options: NewTabOptions, in context: NativeViewContext) {
    canvas.configure(.canvas, in: context)
    if store !== context.settingsDefaults {
      store = context.settingsDefaults
      selection = StoredPreference(
        PreferredTerminal.key, default: "", store: context.settingsDefaults)
    }
    guard let selection else { return }
    let style = NewTabPageStyle(context)
    let compact = context.layoutWidth == .compact
    observation.bind {
      selection.value
    } update: { [weak self] name in
      self?.grid.show(
        title: options.state.sessionTitle,
        launchers: options.launchers(preferred: name.isEmpty ? nil : name),
        actions: options.actions, compact: compact, style: style,
        chooseTerminal: { selection.value = $0 })
      self?.scroll.requestLayout()
    }
  }
}

private final class NewTabPageGrid: NativeLayoutView {
  private let heading = NativeLabel(lines: 1)
  private let subtitle = NativeLabel(lines: 1)
  private let empty = NativeLabel(lines: 0)
  private var cards: [String: NewTabLauncherCard] = [:]
  private var title: String?
  private var launchers: [NewTabLauncher] = []
  private var actions = NewTabPageActions()
  private var compact = false
  private var chooseTerminal: (String) -> Void = { _ in }
  private var style: NewTabPageStyle?

  override init(frame: CGRect) {
    super.init(frame: frame)
    for label in [heading, subtitle, empty] { addSubview(label) }
    configureAccessibility(role: .group, isElement: true)
    heading.isHeading = true
    heading.configureAccessibility(isElement: true)
  }

  func show(
    title: String?, launchers: [NewTabLauncher], actions: NewTabPageActions, compact: Bool,
    style: NewTabPageStyle, chooseTerminal: @escaping (String) -> Void
  ) {
    let changed =
      self.title != title || self.launchers != launchers || self.compact != compact
      || self.style != style
    self.title = title
    self.launchers = launchers
    self.actions = actions
    self.compact = compact
    self.chooseTerminal = chooseTerminal
    guard changed else { return }
    self.style = style
    apply(heading, String(localized: "New Tab"), font: style.title, color: style.primary, style: style)
    subtitle.isHidden = title == nil
    apply(
      subtitle, title.map { String(localized: "Opens in \($0)") } ?? "", font: style.body,
      color: style.secondary, style: style)
    empty.isHidden = !launchers.isEmpty
    apply(
      empty, String(localized: "Nothing in this session opens in a tab."), font: style.body,
      color: style.secondary, style: style)
    let ids = Set(launchers.map(\.id))
    for key in cards.keys where !ids.contains(key) {
      cards.removeValue(forKey: key)?.removeFromSuperview()
    }
    for launcher in launchers {
      let card = cards[launcher.id] ?? NewTabLauncherCard(frame: .zero)
      if cards[launcher.id] == nil {
        cards[launcher.id] = card
        addSubview(card)
        card.open = { [weak self] item in
          if let actions = self?.actions { item.open(using: actions) }
        }
        card.choose = { [weak self] item, name in
          guard let self else { return }
          if case .terminal = item {
            self.chooseTerminal(name)
          } else {
            self.actions.openRemoteBrowser?(name)
          }
        }
      }
      card.show(launcher, style: style)
    }
    let elements: [NativeView] =
      [heading, subtitle, empty].filter { !$0.isHidden } + launchers.compactMap { cards[$0.id] }
    setAccessibleChildren(elements, inNavigationOrder: true)
    invalidateMeasurement()
  }

  private func apply(
    _ label: NativeLabel, _ text: String, font: NativeFont, color: NativeColor,
    style: NewTabPageStyle
  ) {
    label.font = font
    label.textColor = color
    label.value = text
    label.align(style.rtl ? .right : .left)
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? 640
    return CGSize(width: width, height: layoutPass(width: width, placing: false))
  }

  override func arrange(in rect: CGRect) {
    _ = layoutPass(width: rect.width, placing: true)
  }

  private func layoutPass(width: CGFloat, placing: Bool) -> CGFloat {
    guard width > 0, let style else { return 0 }
    let pad = compact ? Theme.Spacing.large : Theme.Spacing.section
    let room = min(640, max(0, width - 2 * pad))
    let left = (width - room) / 2
    var top = pad
    func place(_ label: NativeLabel, spacing: CGFloat) {
      let height = label.height(for: room)
      if placing { label.place(x: left, y: top, width: room, height: height) }
      top += height + spacing
    }
    place(heading, spacing: subtitle.isHidden ? Theme.Spacing.section : Theme.Spacing.small)
    if !subtitle.isHidden { place(subtitle, spacing: Theme.Spacing.section) }
    if !empty.isHidden { place(empty, spacing: 0) }
    let gap = Theme.Spacing.medium
    let columns = max(1, Int((room + gap) / (170 + gap)))
    let cellWidth = max(0, (room - CGFloat(columns - 1) * gap) / CGFloat(columns))
    for start in stride(from: 0, to: launchers.count, by: columns) {
      let row = launchers[start..<min(start + columns, launchers.count)].compactMap { cards[$0.id] }
      let height = row.map { $0.height(width: cellWidth) }.max() ?? 0
      if placing {
        for (index, card) in row.enumerated() {
          let col = style.rtl ? columns - index - 1 : index
          card.place(
            x: left + CGFloat(col) * (cellWidth + gap), y: top, width: cellWidth, height: height)
        }
      }
      top += height + (start + columns < launchers.count ? gap : 0)
    }
    return ceil(top + pad)
  }
}

private final class NewTabLauncherCard: NativeLayoutView {
  private let primary = NativeButton("", role: .link)
  private let symbol = NativeIcon()
  private let title = NativeLabel(lines: 0)
  private let detail = NativeLabel(lines: 2)
  private var chooser: NativeView?
  private var hoverTracker: NativeHoverTracker?
  private var launcher: NewTabLauncher?
  private var style: NewTabPageStyle?
  private var measured: (width: CGFloat, title: CGFloat, detail: CGFloat)?
  var open: ((NewTabLauncher) -> Void)?
  var choose: ((NewTabLauncher, String) -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    for view in [symbol, title, detail, primary] as [NativeView] { addSubview(view) }
    for view in [symbol, title, detail] as [NativeView] {
      view.configureAccessibility(isElement: false)
    }
    configureAccessibility(role: .group, isElement: true)
    primary.setToolTip(nil)
    primary.onPress = { [weak self] in
      if let launcher = self?.launcher, launcher.enabled { self?.open?(launcher) }
    }
    hoverTracker = onHover { [weak self] inside in
      guard let self, let style = self.style else { return }
      let fill = inside && self.launcher?.enabled == true ? style.hover : style.surface
      self.setSurface(
        background: fill, border: style.border, borderWidth: style.borderWidth,
        cornerRadius: Theme.Radius.medium)
    }
  }

  func show(_ next: NewTabLauncher, style: NewTabPageStyle) {
    guard launcher != next || self.style != style else { return }
    measured = nil
    launcher = next
    self.style = style
    for (label, text, font, color) in [
      (title, next.title, style.label, style.primary),
      (detail, next.detail, style.caption, style.secondary),
    ] {
      label.font = font
      label.textColor = color
      label.value = text
      label.align(style.rtl ? .right : .left)
    }
    symbol.show(symbol: next.symbol, pointSize: style.title.pointSize, tintColor: style.secondary)
    primary.isEnabled = next.enabled
    primary.configureAccessibility(
      id: "newtab-\(next.id)", label: "\(next.title), \(next.detail)", isElement: true)
    setOpacity(next.enabled ? 1 : 0.5)
    let fill = hoverTracker?.isHovered == true && next.enabled ? style.hover : style.surface
    setSurface(
      background: fill, border: style.border, borderWidth: style.borderWidth,
      cornerRadius: Theme.Radius.medium)
    updateChooser(for: next)
    setAccessibleChildren([primary, chooser].compactMap { $0 })
    requestLayout()
  }

  func height(width: CGFloat) -> CGFloat {
    let pad = Theme.Spacing.large
    let text = textHeights(width: max(0, width - 2 * pad))
    return 2 * pad + max(92, symbolHeight + text.title + text.detail + 2 * Theme.Spacing.small)
  }

  private func textHeights(width: CGFloat) -> (width: CGFloat, title: CGFloat, detail: CGFloat) {
    if let measured, measured.width == width { return measured }
    let result = (width, title.height(for: width), detail.height(for: width))
    measured = result
    return result
  }

  private var symbolHeight: CGFloat { ceil(style?.title.pointSize ?? 22) + 4 }

  override func arrange(in rect: CGRect) {
    let pad = Theme.Spacing.large
    let width = max(0, rect.width - 2 * pad)
    let text = textHeights(width: width)
    let rtl = style?.rtl == true
    let side = min(width, symbolHeight)
    symbol.place(
      x: rtl ? rect.width - pad - side : pad, y: pad, width: side, height: symbolHeight)
    title.place(x: pad, y: symbol.frame.maxY + Theme.Spacing.small, width: width, height: text.title)
    detail.place(
      x: pad, y: title.frame.maxY + Theme.Spacing.small, width: width, height: text.detail)
    primary.place(in: rect)
    guard let chooser else { return }
    let inset = Theme.Spacing.medium
    let available = max(0, rect.width - inset - (pad + side + Theme.Spacing.small))
    let size = chooser.intrinsicContentSize
    let choiceWidth = min(available, max(36, size.width))
    let choiceHeight = max(TabPlatform.newTabChooserMinHeight, size.height)
    chooser.place(
      x: rtl ? inset : rect.width - choiceWidth - inset,
      y: max(0, pad + (symbolHeight - choiceHeight) / 2), width: choiceWidth, height: choiceHeight)
  }

  private func updateChooser(for launcher: NewTabLauncher) {
    guard !launcher.choices.isEmpty else {
      chooser?.removeFromSuperview()
      chooser = nil
      return
    }
    let selected: String? =
      if case .terminal(_, let name) = launcher { name } else { nil }
    let title = selected ?? String(localized: "Other Profiles")
    let label = selected == nil ? title : String(localized: "Terminal to open")
    let identifier = selected == nil ? "newtab-remote-browser-profiles" : "newtab-terminal-choice"
    let items = launcher.choices.map { name in
      NativeMenuItem(title: name, isSelected: name == selected) { [weak self] in
        if let current = self?.launcher { self?.choose?(current, name) }
      }
    }
    let button = makeChooserButton(
      choices: launcher.choices, title: title, selected: selected, items: items)
    button.identify(identifier, label: label)
    if chooser !== button {
      chooser?.removeFromSuperview()
      addSubview(button)
      chooser = button
    }
  }

  #if os(macOS)
    private func makeChooserButton(
      choices: [String], title: String, selected: String?, items: [NativeMenuItem]
    ) -> NativeView {
      let button: NSButton
      if let selected {
        let popup = chooser as? NSPopUpButton ?? NSPopUpButton(frame: .zero, pullsDown: false)
        popup.removeAllItems()
        popup.addItems(withTitles: choices)
        popup.selectItem(withTitle: selected)
        popup.toolTip = String(localized: "Choose the terminal that opens")
        for item in popup.itemArray {
          item.target = self
          item.action = #selector(chooseItem(_:))
        }
        button = popup
      } else {
        let existing = (chooser as? NSButton).flatMap { $0 is NSPopUpButton ? nil : $0 }
        button =
          existing ?? NSButton(title: title, target: self, action: #selector(openProfiles(_:)))
        button.menu = NativeMenu.makeNSMenu(items)
        button.toolTip = title
      }
      button.controlSize = .small
      return button
    }

    @objc private func openProfiles(_ sender: NSButton) {
      sender.menu?.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.minY), in: sender)
    }

    @objc private func chooseItem(_ item: NSMenuItem) {
      if let launcher { choose?(launcher, item.title) }
    }
  #else
    private func makeChooserButton(
      choices: [String], title: String, selected: String?, items: [NativeMenuItem]
    ) -> NativeView {
      let button = (chooser as? UIButton) ?? UIButton(type: .system)
      button.setTitle(title, for: .normal)
      button.titleLabel?.font = style?.caption
      button.titleLabel?.lineBreakMode = .byTruncatingTail
      button.showsMenuAsPrimaryAction = true
      button.menu = NativeMenu.makeUIMenu(items)
      return button
    }
  #endif
}
