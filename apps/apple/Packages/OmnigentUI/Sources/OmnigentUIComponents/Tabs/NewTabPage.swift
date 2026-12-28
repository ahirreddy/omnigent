import CoreGraphics
import Foundation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif
/// Declared terminal destinations offered by the new-tab page.
nonisolated public enum NewTabTerminals: Hashable, Sendable {
  /// Terminal names are not known yet; launch the default shell.
  case unknown
  /// Declared terminal names, or empty when the agent provides none.
  case declared([String])
}
/// Reason a remote browser cannot be launched immediately.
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
  /// Explanation displayed on the New Tab page.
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
/// Destinations available to open in a session's new-tab page.
nonisolated public struct NewTabPageState: Hashable, Sendable {
  /// Session title that new tabs open in.
  public var sessionTitle: String?
  /// Whether this build supports opening a browser tab.
  public var canOpenBrowser: Bool
  /// Declared terminals on the session's agent.
  public var terminals: NewTabTerminals
  /// Available remote browser profiles on the host.
  public var remoteBrowserProfiles: [String]
  /// Whether the host shares its session Chrome instance.
  public var usesRemoteChrome: Bool
  /// Optional launch issue explaining why remote browser is unavailable.
  public var remoteBrowserIssue: RemoteBrowserLaunchIssue?
  /// Whether the server explicitly disabled remote browser support.
  public var remoteBrowserUnavailable: Bool {
    get { remoteBrowserIssue == .serverDisabled }
    set { remoteBrowserIssue = newValue ? .serverDisabled : nil }
  }
  /// Creates the new-tab page state for a session.
  public init(
    sessionTitle: String? = nil, canOpenBrowser: Bool = false, terminals: NewTabTerminals = .unknown,
    remoteBrowserProfiles: [String] = [], usesRemoteChrome: Bool = false,
    remoteBrowserUnavailable: Bool = false, remoteBrowserIssue: RemoteBrowserLaunchIssue? = nil
  ) {
    (self.sessionTitle, self.canOpenBrowser, self.terminals) = (sessionTitle, canOpenBrowser, terminals)
    (self.remoteBrowserProfiles, self.usesRemoteChrome) = (remoteBrowserProfiles, usesRemoteChrome)
    self.remoteBrowserIssue = remoteBrowserIssue ?? (remoteBrowserUnavailable ? .serverDisabled : nil)
  }
  /// Primary profile selected for remote browser launch.
  public var remoteBrowserProfile: String { remoteBrowserProfiles.contains("default") ? "default" : remoteBrowserProfiles.first ?? "default" }
  var otherRemoteBrowserProfiles: [String] { remoteBrowserProfiles.filter { $0 != remoteBrowserProfile } }
}
/// Callbacks that launch each destination on the new-tab page.
public struct NewTabPageActions {
  /// Opens the session's Files tree and viewer tab.
  public var openFiles: (@MainActor () -> Void)?
  /// Opens the session's local git Diffs/Changes tab.
  public var openChanges: (@MainActor () -> Void)?
  /// Opens the session's linked pull request list.
  public var openPullRequests: (@MainActor () -> Void)?
  /// Opens the session's Tasks and workflows tab.
  public var openTasks: (@MainActor () -> Void)?
  /// Opens the session's Agents/Sub-agents tree tab.
  public var openAgents: (@MainActor () -> Void)?
  /// Opens the session's workspace text Search tab.
  public var openSearch: (@MainActor () -> Void)?
  /// Starts a side chat in the session.
  public var newSideChat: (@MainActor () -> Void)?
  /// Opens a terminal by declared name, or uses the preferred terminal when `nil`.
  public var newTerminal: (@MainActor (String?) -> Void)?
  /// Opens a browser tab.
  public var openBrowser: (@MainActor () -> Void)?
  /// Opens a remote browser tab in the named profile.
  public var openRemoteBrowser: (@MainActor (String) -> Void)?
  /// Recovers or checks availability for remote browser streaming.
  public var recoverRemoteBrowser: (@MainActor () -> Void)?
  /// Creates the new-tab page actions.
  public init(
    newSideChat: (@MainActor () -> Void)? = nil, newTerminal: (@MainActor (String?) -> Void)? = nil,
    openBrowser: (@MainActor () -> Void)? = nil, openRemoteBrowser: (@MainActor (String) -> Void)? = nil
  ) { (self.newSideChat, self.newTerminal, self.openBrowser, self.openRemoteBrowser) = (newSideChat, newTerminal, openBrowser, openRemoteBrowser) }
  func browser(in state: NewTabPageState) -> (@MainActor () -> Void)? { state.canOpenBrowser ? openBrowser : nil }
  func offersLaunchers(in state: NewTabPageState) -> Bool {
    openFiles != nil || openChanges != nil || openPullRequests != nil || openTasks != nil || openAgents != nil || openSearch != nil
      || newSideChat != nil || newTerminal != nil || browser(in: state) != nil || openRemoteBrowser != nil || state.remoteBrowserIssue != nil
  }
}
/// Combined state and actions for the new-tab page and `+` tab menu.
public struct NewTabOptions {
  /// Available destinations for the session.
  public var state: NewTabPageState
  /// Handlers opening each destination.
  public var actions: NewTabPageActions
  /// Creates the new-tab options for a session.
  public init(state: NewTabPageState, actions: NewTabPageActions) { (self.state, self.actions) = (state, actions) }
}
/// New-tab launcher page offering side chat, terminals, pull requests, and browsers.
public struct NewTabPage {
  private let (state, actions): (NewTabPageState, NewTabPageActions)
  /// Creates the new-tab page.
  public init(state: NewTabPageState, actions: NewTabPageActions) { (self.state, self.actions) = (state, actions) }
  /// Builds the launcher grid for the current session.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView { NewTabSurface().tabWith { update($0, in: context) } }
  /// Updates available destinations and the preferred terminal.
  public func update(_ view: NativeView, in context: NativeViewContext) { (view as? NewTabSurface)?.show(NewTabOptions(state: state, actions: actions), in: context) }
}
enum NewTabLauncher: Equatable, Identifiable {
  case sideChat
  case terminal(NewTabTerminals, selected: String?)
  case files, changes, pullRequests, agents, tasks, search, browser
  case remote(profile: String, others: [String], chrome: Bool = false)
  case recovery(RemoteBrowserLaunchIssue, enabled: Bool)
  var id: String { descriptor.id }
  var title: String { descriptor.title }
  var symbol: String { descriptor.symbol }
  func iconColor(isDark: Bool) -> NativeColor {
    let (light, dark): (UInt32, UInt32) = switch self {
    case .terminal: (0x16A34A, 0x4ADE80)
    case .sideChat: (0x2563EB, 0x60A5FA)
    case .changes: (0xD97706, 0xFB923C)
    case .files: (0x0284C7, 0x38BDF8)
    case .pullRequests: (0x7E22CE, 0xC084FC)
    case .agents: (0xDB2777, 0xF472B6)
    case .tasks: (0xCA8A04, 0xFACC15)
    case .search: (0x0D9488, 0x2DD4BF)
    case .browser: (0x4F46E5, 0x818CF8)
    case .remote, .recovery: (0xDC2626, 0xF87171)
    }
    return NativeColor(hex: isDark ? dark : light)
  }
  private var descriptor: (id: String, title: String, symbol: String) {
    switch self {
    case .sideChat: ("side-chat", "Side Chat", TabKind.sideChat.systemImage)
    case .terminal: ("terminal", "Terminal", "terminal")
    case .files: ("files", "Files", TabKind.files.systemImage)
    case .changes: ("changes", "Diffs", TabKind.changes.systemImage)
    case .pullRequests: ("pull-requests", "Pull Requests", TabKind.pullRequest.systemImage)
    case .agents: ("agents", "Agents", TabKind.agents.systemImage)
    case .tasks: ("tasks", "Tasks", TabKind.tasks.systemImage)
    case .search: ("search", "Search", TabKind.search.systemImage)
    case .browser: ("browser", "Browser", "globe")
    case .remote(_, _, true): ("remote-browser", "Remote Chrome", TabKind.remoteBrowser.systemImage)
    case .remote, .recovery: ("remote-browser", "Remote Browser", TabKind.remoteBrowser.systemImage)
    }
  }
  var detail: String {
    switch self {
    case .sideChat: "Ask a quick question on the side"
    case .terminal(.unknown, _): "A shell in this session's sandbox"
    case .terminal(.declared(let names), _) where names.isEmpty: "This session's agent declares no terminals"
    case .terminal(.declared(let names), _) where names.count == 1: names[0]
    case .terminal: "A terminal in this session"
    case .files: "Browse and open the workspace's files"
    case .changes: "Review local changes before pushing"
    case .pullRequests: "Review the pull requests for this workspace"
    case .agents: "Inspect sub-agents and the session tree"
    case .tasks: "Track session tasks and workflow progress"
    case .search: "Search text across workspace files"
    case .browser: "Open a web page in the app browser"
    case .remote: "Stream live video from this session’s host"
    case .recovery(let issue, _): issue.detail
    }
  }
  var enabled: Bool {
    if case .terminal(.declared(let names), _) = self { return !names.isEmpty }
    if case .recovery(_, let ok) = self { return ok }
    return true
  }
  var choices: [String] {
    if case .terminal(.declared(let names), _) = self, names.count > 1 { return names }
    if case .remote(_, let others, _) = self { return others }
    return []
  }
  var menuTitle: String {
    if case .terminal(.declared(let names), let sel?) = self, names.count > 1 { return "Terminal (\(sel))" }
    if case .recovery(let issue, _) = self { return issue.menuTitle }
    return title
  }
  func open(using acts: NewTabPageActions) {
    guard enabled else { return }
    switch self {
    case .sideChat: acts.newSideChat?()
    case .terminal(_, let sel): acts.newTerminal?(sel)
    case .files: acts.openFiles?()
    case .changes: acts.openChanges?()
    case .pullRequests: acts.openPullRequests?()
    case .agents: acts.openAgents?()
    case .tasks: acts.openTasks?()
    case .search: acts.openSearch?()
    case .browser: acts.openBrowser?()
    case .remote(let prof, _, _): acts.openRemoteBrowser?(prof)
    case .recovery: acts.recoverRemoteBrowser?()
    }
  }
}
extension NewTabOptions {
  func launchers(preferred: String?) -> [NewTabLauncher] {
    var list: [NewTabLauncher] = []
    if actions.newTerminal != nil {
      let sel: String? = if case .declared(let names) = state.terminals { PreferredTerminal.resolve(names, preferred: preferred) } else { nil }
      list.append(.terminal(state.terminals, selected: sel))
    }
    if actions.newSideChat != nil { list.append(.sideChat) }
    if actions.openChanges != nil { list.append(.changes) }
    if actions.openFiles != nil { list.append(.files) }
    if actions.openPullRequests != nil { list.append(.pullRequests) }
    if actions.openAgents != nil { list.append(.agents) }
    if actions.openTasks != nil { list.append(.tasks) }
    if actions.openSearch != nil { list.append(.search) }
    if actions.browser(in: state) != nil { list.append(.browser) }
    if actions.openRemoteBrowser != nil {
      list.append(.remote(profile: state.remoteBrowserProfile, others: state.otherRemoteBrowserProfiles, chrome: state.usesRemoteChrome))
    } else if let issue = state.remoteBrowserIssue {
      list.append(.recovery(issue, enabled: actions.recoverRemoteBrowser != nil))
    }
    return list
  }
  func menuEntries(preferred: String?, locale: Locale, remember: @escaping (String) -> Void) -> [TabMenuEntry] {
    launchers(preferred: preferred).flatMap { item -> [TabMenuEntry] in
      let help: String? = switch item {
      case .remote, .recovery: item.detail
      default: nil
      }
      let open = TabMenuEntry.action(.init(title: item.menuTitle, symbol: item.symbol, identifier: "tab-new-\(item.id)", help: help, enabled: item.enabled) { item.open(using: actions) })
      guard !item.choices.isEmpty else { return [open] }
      @MainActor func sub(_ title: String.LocalizationValue, _ sym: String, _ id: String, _ pfx: String, _ names: [String], _ run: @escaping @MainActor (String) -> Void) -> [TabMenuEntry] {
        [open, .submenu(locale.loc(title), names.map { name in .action(.init(title: name, identifier: pfx + name) { run(name) }) }, symbol: sym, identifier: id)]
      }
      switch item {
      case .terminal(_, let sel):
        return sub("Other Terminals", "terminal", "tab-new-other-terminals", "tab-new-terminal-", item.choices.filter { $0 != sel }) {
          remember($0)
          actions.newTerminal?($0)
        }
      case .remote: return sub("Other Browser Profiles", "person.2", "tab-new-remote-browser-profiles", "tab-new-remote-browser-", item.choices) { actions.openRemoteBrowser?($0) }
      default: return [open]
      }
    }
  }
}
private struct NewTabPageStyle: Equatable {
  let (title, body, label, caption): (NativeFont, NativeFont, NativeFont, NativeFont)
  let (primary, secondary, surface, border, hover): (NativeColor, NativeColor, NativeColor, NativeColor, NativeColor)
  let (borderWidth, rtl, isDark): (CGFloat, Bool, Bool)
  init(_ ctx: TabCtx) {
    (title, body, label, caption) = (ctx.font(.title2, weight: .semibold), ctx.font(.body), ctx.font(.callout, weight: .medium), ctx.font(.caption1))
    (primary, secondary, surface, border, hover) = (ctx.tint(.primary), ctx.tint(Theme.secondary), ctx.tint(.surface), ctx.tint(.border), ctx.tint(.hover))
    (borderWidth, rtl, isDark) = (ctx.colorSchemeContrast == .increased ? 1.5 : 0.5, ctx.isRightToLeft, ctx.colorScheme == .dark)
  }
}
private final class NewTabSurface: NativeLayoutView {
  private let (canvas, grid) = (ThemeBackdrop(.canvas, in: .init()), NewTabPageGrid())
  private let (scroll, obs): (NativeScrollPane, NativeObservation)
  private var (selection, store): (StoredPreference<String>?, UserDefaults?) = (nil, nil)
  override init(frame: CGRect) {
    (scroll, obs) = (NativeScrollPane(content: grid), NativeObservation())
    super.init(frame: frame)
    identify("newtab-page")
    addSubviews([canvas, scroll])
  }
  func show(_ opts: NewTabOptions, in ctx: TabCtx) {
    canvas.configure(.canvas, in: ctx)
    if store !== ctx.settingsDefaults {
      (store, selection) = (ctx.settingsDefaults, StoredPreference(PreferredTerminal.key, default: "", store: ctx.settingsDefaults))
    }
    guard let sel = selection else { return }
    let (style, compact) = (NewTabPageStyle(ctx), ctx.layoutWidth == .compact)
    obs.bind(key: ObjectIdentifier(sel), { sel.value }) { [weak self] name in
      self?.grid.show(opts.state.sessionTitle, opts.launchers(preferred: name.isEmpty ? nil : name), opts.actions, compact, style) { sel.value = $0 }
      self?.scroll.requestLayout()
    }
  }
}
private final class NewTabPageGrid: NativeLayoutView {
  private let (heading, subtitle, empty) = (NativeLabel(lines: 1), NativeLabel(lines: 1), NativeLabel(lines: 0))
  private var (cards, title, launchers, actions, compact, style) = ([String: NewTabLauncherCard](), nil as String?, [NewTabLauncher](), NewTabPageActions(), false, nil as NewTabPageStyle?)
  private var chooseTerminal: (String) -> Void = { _ in }
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubviews([heading, subtitle, empty])
    configureAccessibility(role: .group, isElement: true)
    heading.isHeading = true
    heading.configureAccessibility(isElement: true)
  }
  func show(_ title: String?, _ launchers: [NewTabLauncher], _ actions: NewTabPageActions, _ compact: Bool, _ style: NewTabPageStyle, _ chooseTerminal: @escaping (String) -> Void) {
    let chg = self.title != title || self.launchers != launchers || self.compact != compact || self.style != style
    (self.title, self.launchers, self.actions, self.compact, self.chooseTerminal) = (title, launchers, actions, compact, chooseTerminal)
    guard chg else { return }
    (self.style, subtitle.isHidden, empty.isHidden) = (style, title == nil, !launchers.isEmpty)
    heading.tabStyle(sloc("New Tab"), style.title, style.primary, rtl: style.rtl)
    subtitle.tabStyle(title.map { sloc("Opens in \($0)") } ?? "", style.body, style.secondary, rtl: style.rtl)
    empty.tabStyle(sloc("Nothing in this session opens in a tab."), style.body, style.secondary, rtl: style.rtl)
    tabPrune(in: &cards, keep: Set(launchers.map(\.id)))
    for item in launchers {
      let card = tabSync(in: &cards, item.id) {
        NewTabLauncherCard().tabWith { card in
          card.open = { [weak self] val in if let acts = self?.actions { val.open(using: acts) } }
          card.choose = { [weak self] val, name in
            if case .terminal = val { chooseTerminal(name) } else { self?.actions.openRemoteBrowser?(name) }
          }
        }
      }
      card.show(item, style: style)
    }
    let els = [heading, subtitle, empty].filter { !$0.isHidden } + launchers.compactMap { cards[$0.id] }
    setAccessibleElements(els)
    tabNavOrder(els)
    invalidateMeasurement()
  }
  override func preferredSize(in lim: ControlSizeLimit) -> CGSize {
    let wid = lim.width ?? 640
    return CGSize(width: wid, height: layoutPass(wid, placing: false))
  }
  override func arrange(in rect: CGRect) { _ = layoutPass(rect.width, placing: true) }
  private func layoutPass(_ width: CGFloat, placing: Bool) -> CGFloat {
    guard width > 0, let style else { return 0 }
    let pad = compact ? Space.large : Space.section
    let room = min(640, max(0, width - 2 * pad))
    let (left, gap) = ((width - room) / 2, Space.medium)
    var top = pad
    func place(_ lbl: NativeLabel, _ spacing: CGFloat) {
      let hgt = lbl.height(for: room)
      if placing { lbl.place(x: left, y: top, width: room, height: hgt) }
      top += hgt + spacing
    }
    place(heading, subtitle.isHidden ? Space.section : Space.small)
    if !subtitle.isHidden { place(subtitle, Space.section) }
    if !empty.isHidden { place(empty, 0) }
    let cols = max(1, Int((room + gap) / (170 + gap)))
    let cellW = max(0, (room - CGFloat(cols - 1) * gap) / CGFloat(cols))
    for start in stride(from: 0, to: launchers.count, by: cols) {
      let row = launchers[start..<min(start + cols, launchers.count)].compactMap { cards[$0.id] }
      let hgt = row.map { $0.height(cellW) }.max() ?? 0
      if placing {
        for (idx, card) in row.enumerated() {
          card.place(x: left + CGFloat(style.rtl ? cols - idx - 1 : idx) * (cellW + gap), y: top, width: cellW, height: hgt)
        }
      }
      top += hgt + (start + cols < launchers.count ? gap : 0)
    }
    return ceil(top + pad)
  }
}
private final class NewTabLauncherCard: NativeLayoutView {
  private let (primary, iconBadge, symbol, title, detail) = (NativeButton("", role: .link), NativeView(), NativeIcon(), NativeLabel(lines: 0), NativeLabel(lines: 2))
  private var (chooser, hoverTracker, launcher, style): (NativeView?, NativeHoverTracker?, NewTabLauncher?, NewTabPageStyle?) = (nil, nil, nil, nil)
  private var measured: (width: CGFloat, title: CGFloat, detail: CGFloat)?
  var (open, choose): (((NewTabLauncher) -> Void)?, ((NewTabLauncher, String) -> Void)?) = (nil, nil)
  override init(frame: CGRect) {
    super.init(frame: frame)
    addPassive([iconBadge, symbol, title, detail])
    addSubview(primary)
    configureAccessibility(role: .group, isElement: true)
    primary.setToolTip(nil)
    primary.onPress = { [weak self] in if let cur = self?.launcher, cur.enabled { self?.open?(cur) } }
    hoverTracker = onHover { [weak self] inside in self?.applySurface(hovered: inside) }
  }
  private func applySurface(hovered: Bool) {
    guard let style else { return }
    setSurface(background: hovered && launcher?.enabled == true ? style.hover : style.surface, border: style.border, borderWidth: style.borderWidth, cornerRadius: Theme.Radius.medium)
  }
  func show(_ next: NewTabLauncher, style: NewTabPageStyle) {
    guard launcher != next || self.style != style else { return }
    (measured, launcher, self.style, primary.isEnabled) = (nil, next, style, next.enabled)
    let tint = next.iconColor(isDark: style.isDark)
    title.tabStyle(next.title, style.label, style.primary, rtl: style.rtl)
    detail.tabStyle(next.detail, style.caption, style.secondary, rtl: style.rtl)
    iconBadge.setSurface(background: tint.applyingOpacity(style.isDark ? 0.16 : 0.12), cornerRadius: Theme.Radius.small)
    symbol.show(symbol: next.symbol, pointSize: (style.title.pointSize * 0.72).rounded(), weight: .medium, tintColor: tint)
    primary.configureAccessibility(id: "newtab-\(next.id)", label: "\(next.title), \(next.detail)", isElement: true)
    setOpacity(next.enabled ? 1 : 0.5)
    applySurface(hovered: hoverTracker?.isHovered == true)
    updateChooser(for: next)
    setAccessibleElements([primary, chooser].compactMap { $0 })
    requestLayout()
  }
  func height(_ width: CGFloat) -> CGFloat {
    let (pad, text) = (Space.large, textHeights(max(0, width - 2 * Space.large)))
    return 2 * pad + max(96, symbolHeight + Space.medium + text.title + Space.extraSmall + text.detail)
  }
  private func textHeights(_ width: CGFloat) -> (width: CGFloat, title: CGFloat, detail: CGFloat) {
    if let measured, measured.width == width { return measured }
    let res = (width, title.height(for: width), detail.height(for: width))
    measured = res
    return res
  }
  private var symbolHeight: CGFloat { ceil(style?.title.pointSize ?? 22) + 10 }
  override func arrange(in rect: CGRect) {
    let (pad, wid, rtl) = (Space.large, max(0, rect.width - 2 * Space.large), style?.rtl == true)
    let (text, side) = (textHeights(wid), min(wid, symbolHeight))
    let badgeX = rtl ? rect.width - pad - side : pad
    let glyphSide = min(side, ceil((style?.title.pointSize ?? 22) * 0.8))
    let inset = ((side - glyphSide) / 2).rounded()
    iconBadge.place(x: badgeX, y: pad, width: side, height: side)
    symbol.place(x: badgeX + inset, y: pad + inset, width: glyphSide, height: glyphSide)
    title.place(x: pad, y: iconBadge.frame.maxY + Space.medium, width: wid, height: text.title)
    detail.place(x: pad, y: title.frame.maxY + Space.extraSmall, width: wid, height: text.detail)
    primary.place(in: rect)
    guard let chooser else { return }
    let (ins, size) = (Space.medium, chooser.intrinsicContentSize)
    let (choiceW, choiceH) = (min(max(0, rect.width - ins - (pad + side + Space.small)), max(36, size.width)), max(platformValue(mac: 22, ios: 44), size.height))
    chooser.place(x: rtl ? ins : rect.width - choiceW - ins, y: max(0, pad + (symbolHeight - choiceH) / 2), width: choiceW, height: choiceH)
  }
  private func updateChooser(for item: NewTabLauncher) {
    guard !item.choices.isEmpty else {
      detachView(&chooser)
      return
    }
    let sel: String? = if case .terminal(_, let name) = item { name } else { nil }
    let (title, lbl, id) = (sel ?? sloc("Other Profiles"), sel == nil ? sloc("Other Profiles") : sloc("Terminal to open"), sel == nil ? "newtab-remote-browser-profiles" : "newtab-terminal-choice")
    let items = item.choices.map { name in NativeMenuItem(title: name, identifier: name, isSelected: name == sel) { [weak self] in if let cur = self?.launcher { self?.choose?(cur, name) } } }
    let btn: NativeView
    if let sel {
      let pick = (chooser as? NativeChoicePicker) ?? NativeChoicePicker(id: id)
      (pick.items, pick.selectedID, pick.onSelect) = (items, sel, { [weak self] name in if let cur = self?.launcher { self?.choose?(cur, name) } })
      pick.setToolTip(sloc("Choose the terminal that opens"))
      btn = pick
    } else {
      let menu = (chooser as? NativeMenuButton) ?? NativeMenuButton()
      menu.show(title, symbol: "", help: title)
      menu.items = { items }
      btn = menu
    }
    TabPlatform.configureSmallChooserControl(btn, captionFont: style?.caption)
    btn.identify(id, label: lbl)
    if chooser !== btn {
      chooser?.removeFromSuperview()
      addSubview(btn)
      chooser = btn
    }
  }
}
