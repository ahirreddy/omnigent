public import AppKit
public import Foundation
public import OmnigentPlatform

func loc(_ key: String.LocalizationValue, _ locale: Locale = .current) -> String {
  String(localized: key, locale: locale)
}
class StackRow: NativeLayoutView {
  let root: NativeStack
  init(
    _ axis: NativeStack.Axis = .horizontal, spacing: CGFloat = 0,
    alignment: NativeStack.Alignment? = nil, views: [NativeView] = []
  ) {
    root = NativeStack(axis, spacing: spacing, alignment: alignment, views: views)
    super.init(frame: .zero)
    addSubview(root)
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    root.preferredSize(in: limit)
  }
}
class FlowRow: NativeLayoutView {
  func height(at width: CGFloat, place: Bool) -> CGFloat { 0 }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? 400
    return CGSize(width: width, height: height(at: width, place: false))
  }
  override func arrange(in rect: CGRect) { _ = height(at: rect.width, place: true) }
}
extension NativeLabel {
  static func styled(
    _ text: String = "", _ style: NSFont.TextStyle = .body, secondary: Bool = false, lines: Int = 0
  ) -> NativeLabel {
    NativeLabel(text, font: .preferredFont(forTextStyle: style), secondary: secondary, lines: lines)
  }
}
extension NativeView {
  func applyRTL(_ rtl: Bool) { applyLayoutDirection(rtl ? .rightToLeft : .leftToRight) }
}
extension URL {
  nonisolated var displayHost: String { host(percentEncoded: false) ?? absoluteString }
}
extension NativeSettingsContent {
  static func row<Content: NativeView>(
    reuseID: String? = nil, make: @escaping @MainActor @Sendable () -> Content,
    update: @escaping @MainActor @Sendable (Content, NativeViewContext) -> Void
  ) -> Self {
    Self(
      reuseID: reuseID, makeView: make, update: update,
      height: { $0.contentSizeThatFits(width: $1).height })
  }
  static func value(
    _ title: String, _ value: String? = nil, error: Bool = false, selectable: Bool = false,
    mode: NSLineBreakMode = .byWordWrapping
  ) -> Self {
    SettingsValueRow.content(title, value: value, error: error, selectable: selectable, mode: mode)
  }
  static func notice(_ text: String, locked: Bool = false) -> Self {
    Self(
      makeView: {
        let stack = NativeStack(.horizontal, spacing: 8, alignment: .start)
        stack.append(NativeIcon(symbol: "lock.shield", pointSize: 16), fixed: 16)
        stack.append(NativeLabel(), share: 1)
        return stack
      },
      update: { view, env in
        guard let icon = view.subviews.first, let lbl = view.subviews.last as? NativeLabel else {
          return
        }
        view.applyRTL(env.isRightToLeft)
        lbl.align(env.isRightToLeft ? .right : .left)
        (lbl.value, lbl.isSecondary, icon.isHidden) = (text, !locked, !locked)
        lbl.font = .preferredFont(forTextStyle: locked ? .body : .callout)
        (view as? NativeLayoutView)?.invalidateMeasurement()
      }, height: { max(16, $0.contentSizeThatFits(width: $1).height) })
  }
}

/// Desktop categories shared by the standalone settings window and the workspace sidebar.
public struct OmnigentSettingsView {
  private let desktop: DesktopController
  private let recentServers: [URL]
  private let browserSettings: @MainActor () -> [DesktopSettingsSection]
  private let extraTabs: [SettingsTabItem]
  private let selection: NativeValue<String>?
  /// Places edition-specific General groups after the built-in server and shortcut controls.
  public init(
    desktop: DesktopController, recentServers: [URL] = [],
    extraTabs: [SettingsTabItem] = [], selection: NativeValue<String>? = nil,
    browserSettings: @escaping @MainActor () -> [DesktopSettingsSection] = { [] }
  ) {
    (self.desktop, self.recentServers, self.extraTabs, self.selection, self.browserSettings) =
      (desktop, recentServers, extraTabs, selection, browserSettings)
  }
  /// Builds standalone Settings; the main app uses ``tabs`` directly in its own sidebar.
  public func makeView(in context: NativeViewContext = .init()) -> SettingsTabWindow {
    SettingsTabWindow(tabs: tabs, selection: selection, in: context)
  }
  /// Built-in and app-supplied Settings tabs in display order.
  public var tabs: [SettingsTabItem] {
    [
      .init(SettingsTabID.general, systemImage: "gearshape") { generalForm(in: $0) },
      .init(SettingsTabID.notifications, systemImage: "bell.badge") {
        NotificationSettingsTab(
          preferences: desktop.preferences, notifications: desktop.notifications
        ).makeView(in: $0)
      },
    ] + extraTabs + [
      .init(SettingsTabID.localServer, systemImage: "server.rack") {
        LocalServerSettingsTab(
          manager: desktop.localServer, preferences: desktop.localServerPreferences,
          showLogs: desktop.showServerLogs
        ).makeView(in: $0)
      },
      .init(SettingsTabID.advanced, systemImage: "gearshape.2") { advancedForm(in: $0) },
    ]
  }
  private func generalForm(in context: NativeViewContext) -> MacGeneralSettingsForm {
    var (managed, err): ([ManagedServer], ManagedPreferencesError?) = ([], nil)
    do { managed = try desktop.managedPreferences.servers().servers } catch { err = error }
    let (prefs, cut) = (desktop.preferences, desktop.floatingPanelShortcut)
    let row = DefaultServerRow.content(
      selection: NativeValue(get: { prefs.defaultServerURL }, set: { prefs.defaultServerURL = $0 }),
      managed: managed, recents: recentServers, error: err)
    return MacGeneralSettingsForm(in: context, retainsControls: true) { _ in
      let app =
        cut.isAvailable
        ? [DesktopSettingsSection("Desktop app", rows: [FloatingShortcutControls.content(cut)])]
        : []
      return [DesktopSettingsSection("Servers", rows: [row])] + app + browserSettings()
    }
  }
  private func advancedForm(in context: NativeViewContext) -> MacGeneralSettingsForm {
    let managed = desktop.managedPreferences
    let snapshot = Result { () throws(ManagedPreferencesError) in try managed.servers() }
    let features: String
    do { features = try managed.internalFeaturesEnabled() ? "On" : "Off" } catch {
      features = "Off (\(error.localizedSummary))"
    }
    let doms = managed.domains
    let note =
      doms.isEmpty
      ? "No managed preference domain is read."
      : "Read from the "
        + (doms.count == 1
          ? "\(doms[0]) preference domain."
          : "\(doms.formatted(.list(type: .and))) preference domains.")
    return MacGeneralSettingsForm(in: context) { ctx in
      var rows: [NativeSettingsContent] = []
      switch snapshot {
      case .success(let snap) where snap.servers.isEmpty:
        rows.append(.value(loc("No organization servers are configured.", ctx.locale)))
      case .success(let snap):
        rows += snap.servers.map { .value($0.displayName, $0.url.absoluteString) }
        if let dom = snap.serversDomain {
          rows.append(
            .value(loc("Source", ctx.locale), snap.serversAreForced ? "\(dom) (profile)" : dom))
        }
      case .failure(let err):
        rows.append(.value(loc("Ignored: \(err.localizedSummary)", ctx.locale), error: true))
      }
      rows.append(.value(loc("Internal features", ctx.locale), features))
      return [
        DesktopSettingsSection("Managed by your organization", footer: "\(note)", rows: rows),
        DesktopSettingsSection(
          "Troubleshooting",
          rows: [
            .actions([
              .init("Reset Window Position") {
                NSWindow.removeFrame(usingName: ServerWindowMetrics.frameAutosaveName)
              }
            ])
          ]),
      ]
    }
  }
}

extension ManagedPreferencesError {
  /// One-line description for Settings.
  public var localizedSummary: String {
    switch self {
    case .notAnArray(let dom): "\(dom) serverUrls is not a list"
    case .tooManyServers(let dom, let count):
      "\(dom) serverUrls has \(count) entries (at most \(ManagedPreferences.maximumServerCount))"
    case .invalidServer(let dom, let idx, let reason):
      "\(dom) serverUrls entry \(idx + 1) \(reason)"
    case .notABoolean(let dom, let key): "\(dom) \(key) is not a boolean"
    }
  }
}

/// Built-in Settings tab titles and identifiers.
public enum SettingsTabID {
  /// General tab identifier.
  public static let general = "General"
  /// Notifications tab identifier.
  public static let notifications = "Notifications"
  /// Local Server tab identifier.
  public static let localServer = "Local Server"
  /// Advanced tab identifier.
  public static let advanced = "Advanced"
}

/// Title and lazily created pane of a Settings category.
public struct SettingsTabItem: Identifiable {
  /// Tab title and stable identity.
  public let title: String
  /// SF Symbol name for the category.
  public let systemImage: String
  /// Whether the pane spans full width instead of a readable column.
  public let isWide: Bool
  private let make: @MainActor (NativeViewContext) -> NSView
  private let refresh: @MainActor (NSView, NativeViewContext) -> Void
  /// Creates a Settings tab whose pane is built lazily when selected.
  public init(
    _ title: String, systemImage: String, isWide: Bool = false,
    content: @escaping @MainActor (NativeViewContext) -> NSView,
    update: (@MainActor (NSView, NativeViewContext) -> Void)? = nil
  ) {
    (self.title, self.systemImage, self.isWide, make) = (title, systemImage, isWide, content)
    refresh = update ?? { ($0 as? MacGeneralSettingsForm)?.update(in: $1) }
  }
  /// Stable identifier equal to ``title``.
  public var id: String { title }
  /// Builds this pane in the window's current appearance and search context.
  @MainActor public func makeView(in context: NativeViewContext = .init()) -> NSView {
    make(context)
  }
  /// Reapplies search or appearance state without moving focus out of the form.
  @MainActor public func update(_ view: NSView, in context: NativeViewContext) {
    refresh(view, context)
  }
}

/// Standalone Settings container with a category selector above the active pane.
public final class SettingsTabWindow: NativeLayoutView {
  static let formWidth: CGFloat = 580
  static let formHeight: CGFloat = 680
  private let tabs: [SettingsTabItem]
  private let selection: NativeValue<String>?
  private let selector = NativeSegments(label: loc("Settings"))
  private let observation = NativeObservation()
  private let context: NativeViewContext
  private var selectedIndex: Int?
  private var pane: NSView?
  init(tabs: [SettingsTabItem], selection: NativeValue<String>?, in context: NativeViewContext) {
    (self.tabs, self.selection, self.context) = (tabs, selection, context)
    super.init(frame: .zero)
    selector.segmentDistribution = .fillEqually
    selector.show(tabs.map(\.title), selected: 0)
    for (idx, tab) in tabs.enumerated() {
      selector.setImage(
        NSImage(systemSymbolName: tab.systemImage, accessibilityDescription: nil), forSegment: idx)
    }
    selector.onSelect = { [weak self] idx in
      guard let self, self.tabs.indices.contains(idx) else { return }
      self.selection?.value = self.tabs[idx].id
      show(idx)
    }
    addSubview(selector)
    observation.bind {
      selection?.value
    } update: { [weak self] val in
      self?.show(tabs.firstIndex { $0.id == val } ?? 0)
    }
  }
  private func show(_ index: Int) {
    guard tabs.indices.contains(index), selectedIndex != index else { return }
    (selectedIndex, selector.selectedSegment) = (index, index)
    pane?.removeFromSuperview()
    let view = tabs[index].makeView(in: context)
    addSubview(view)
    (pane, needsLayout) = (view, true)
  }
  public override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(
      width: limit.width ?? max(Self.formWidth, selector.fittingSize.width + 32),
      height: limit.height ?? Self.formHeight)
  }
  public override func arrange(in rect: CGRect) {
    let width = min(max(0, rect.width - 24), selector.fittingSize.width)
    selector.place(
      x: (rect.width - width) / 2, y: 12, width: width, height: selector.fittingSize.height)
    guard let idx = selectedIndex else { return }
    let avail = tabs[idx].isWide ? rect.width : min(rect.width, Self.formWidth)
    let top = selector.frame.maxY + 8
    pane?.place(
      x: (rect.width - avail) / 2, y: top, width: avail, height: max(0, rect.height - top))
  }
}

/// AppKit settings group with either a standard card or a custom layout.
public struct DesktopSettingsSection {
  let title: LocalizedStringResource?
  let footer: LocalizedStringResource?
  let rows: [NativeSettingsContent]
  let drawsCard: Bool
  /// Creates a titled settings card with dividers between rows and an optional footer.
  public init(
    _ title: LocalizedStringResource? = nil, footer: LocalizedStringResource? = nil,
    rows: [NativeSettingsContent]
  ) { (self.title, self.footer, self.rows, drawsCard) = (title, footer, rows, true) }
  /// Creates a full-width native section that draws its own headings and groups.
  public init(content: NativeSettingsContent) {
    (rows, title, footer, drawsCard) = ([content], nil, nil, false)
  }
  /// Presents observed groups in a settings category or standalone window.
  @MainActor public static func form(
    in context: NativeViewContext = .init(),
    sections: @escaping @MainActor (NativeViewContext) -> [Self]
  ) -> NSView { MacGeneralSettingsForm(in: context, sections: sections) }
}

private final class DefaultServerRow: StackRow {
  private struct State: Equatable {
    let locale: Locale
    let managed: [ManagedServer]
    let recents: [URL]
    let url: URL?
  }
  static func content(
    selection: NativeValue<URL?>, managed: [ManagedServer], recents: [URL],
    error: ManagedPreferencesError?
  ) -> NativeSettingsContent {
    .row(
      reuseID: "settings.default-server", make: { DefaultServerRow() },
      update: { $0.apply(selection, managed: managed, recents: recents, error: error, env: $1) })
  }
  private let label = NativeLabel()
  private let popup = NSPopUpButton(frame: .zero, pullsDown: false)
  private let problem = NativeLabel.styled("", .callout, secondary: true)
  private var selection: NativeValue<URL?>?
  private var state: State?
  private var needsMenu = true
  init() {
    let controls = NativeStack(.horizontal, spacing: 12, alignment: .center)
    super.init(.vertical, spacing: 4)
    popup.lineBreakMode = .byTruncatingMiddle
    popup.identify("settings.default-server")
    controls.append(label, share: 1)
    controls.append(popup)
    root.append(controls)
    root.append(problem)
    NotificationCenter.default.addObserver(
      self, selector: #selector(prepareMenu), name: NSPopUpButton.willPopUpNotification,
      object: popup)
  }
  func apply(
    _ selection: NativeValue<URL?>, managed: [ManagedServer], recents: [URL],
    error: ManagedPreferencesError?, env: NativeViewContext
  ) {
    self.selection = selection
    let text = loc("New windows open on", env.locale)
    if label.value != text {
      label.value = text
      popup.configureAccessibility(label: text)
    }
    popup.isEnabled = env.isEnabled
    problem.value =
      error.map {
        loc("Your organization's server list was ignored: \($0.localizedSummary)", env.locale)
      }
      ?? ""
    problem.isHidden = problem.value.isEmpty
    let next = State(locale: env.locale, managed: managed, recents: recents, url: selection.value)
    guard state != next else { return }
    (state, needsMenu) = (next, true)
    if let menu = popup.menu {
      menu.removeAllItems()
      let item = menuEntry(next.url, closedTitle(next)).makeNSMenuItem()
      menu.addItem(item)
      popup.select(item)
    }
    invalidateMeasurement()
  }
  private func closedTitle(_ cur: State) -> String {
    guard let url = cur.url else { return loc("Server picker", cur.locale) }
    if let srv = cur.managed.first(where: { $0.url == url }) { return srv.displayName }
    let recent =
      cur.recents.contains(url)
      && !ManagedPreferences.excludingManaged([url], managed: cur.managed).isEmpty
    return recent ? url.displayHost : url.absoluteString
  }
  @objc private func prepareMenu() {
    guard needsMenu, let cur = state else { return }
    needsMenu = false
    let (org, recent) = (
      loc("Provided by your organization", cur.locale), loc("Recent", cur.locale)
    )
    var items: [(URL?, NativeMenuItem)] =
      [(nil, menuEntry(nil, loc("Server picker", cur.locale)))]
      + cur.managed.map { ($0.url, menuEntry($0.url, $0.displayName, group: org)) }
      + ManagedPreferences.excludingManaged(cur.recents, managed: cur.managed).map {
        ($0, menuEntry($0, $0.displayHost, group: recent))
      }
    if let url = cur.url, !items.contains(where: { $0.0 == url }) {
      items.append((url, menuEntry(url, url.absoluteString)))
    }
    let menu = NativeMenu.makeNSMenu(items.map(\.1))
    let selectable = menu.items.filter { !$0.isSeparatorItem && $0.isEnabled }
    popup.menu = menu
    if let url = cur.url, let idx = items.firstIndex(where: { $0.0 == url }),
      selectable.indices.contains(idx)
    {
      popup.select(selectable[idx])
    } else {
      popup.selectItem(at: 0)
    }
  }
  private func menuEntry(_ url: URL?, _ title: String, group: String? = nil) -> NativeMenuItem {
    NativeMenuItem(title: title, group: group) { [weak self] in
      if let self, popup.isEnabled { selection?.value = url }
    }
  }
}

final class MacGeneralSettingsForm: NSScrollView {
  private let observation = NativeObservation()
  private let sections: (NativeViewContext) -> [DesktopSettingsSection]
  private let owner: GeneralSettingsOwner
  private var context: NativeViewContext
  init(
    in context: NativeViewContext = .init(), retainsControls: Bool = false,
    sections: @escaping (NativeViewContext) -> [DesktopSettingsSection]
  ) {
    (self.sections, self.context) = (sections, context)
    owner = retainsControls ? context[GeneralSettingsOwner.self] : GeneralSettingsOwner()
    super.init(frame: .zero)
    (scrollerStyle, drawsBackground, hasVerticalScroller, autohidesScrollers) =
      (.overlay, false, true, true)
    update(in: context)
  }
  required init?(coder: NSCoder) { nil }
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if isAttachedToWindow {
      if documentView == nil { update(in: context) }
    } else if let doc = documentView as? SettingsDocument, let ret = owner.value,
      ret.scope == owner.window
    {
      observation.cancel()
      documentView = nil
      doc.leave()
      ret.document = doc
    }
  }
  func update(in context: NativeViewContext) {
    self.context = context
    if documentView == nil {
      let doc = owner.value?.document ?? SettingsDocument()
      owner.value?.document = nil
      doc.autoresizingMask = [.width]
      documentView = doc
    }
    observation.observe { [weak self] in
      guard let self, let doc = documentView as? SettingsDocument else { return }
      doc.apply(sections(self.context), in: self.context)
    }
  }
}

final class SettingsDocument: NSView {
  private enum Part: Hashable {
    case header(Int)
    case footer(Int)
    case row(Int, Int, ObjectIdentifier)
    case control(NativeSettingsContent.ReuseID, Int)
  }
  private struct Entry {
    let key: Part
    let view: NSView
    let margin: CGFloat
    let gap: CGFloat
    let height: (CGFloat) -> CGFloat
  }
  private var entries: [Entry] = []
  private var retained: [Part: NSView] = [:]
  private var cards: [Range<Int>] = []
  private var cardFrames: [CGRect] = []
  private var separators: [CGRect] = []
  private var placing = false
  private weak var focusedControl: NSView?
  private var focusChange: NSKeyValueObservation?
  override var isFlipped: Bool { true }
  override func viewWillMove(toWindow newWindow: NSWindow?) {
    focusedControl = nil
    focusChange = newWindow?.observe(\.firstResponder, options: []) { [weak self] _, _ in
      Task { @MainActor in self?.revealFocusedControl() }
    }
    super.viewWillMove(toWindow: newWindow)
  }
  @objc private func revealFocusedControl() {
    let resp = unsafe window?.firstResponder
    let editor = resp as? NSTextView
    let ctrl =
      (editor?.isFieldEditor == true ? editor?.delegate as? NSView : nil) ?? resp as? NSView
    guard let ctrl, ctrl.isDescendant(of: self) else {
      focusedControl = nil
      return
    }
    guard focusedControl !== ctrl else { return }
    focusedControl = ctrl
    if !visibleRect.contains(convert(ctrl.bounds, from: ctrl)) { ctrl.scrollToVisible(ctrl.bounds) }
  }
  func leave() {
    (entries, cards, cardFrames, separators, subviews) = ([], [], [], [], [])
    retained = retained.filter { if case .control(_, 0) = $0.key { true } else { false } }
    setAccessibilityChildren([])
  }
  func apply(_ sections: [DesktopSettingsSection], in env: NativeViewContext) {
    (entries, cards) = ([], [])
    var (counts, gap): ([NativeSettingsContent.ReuseID: Int], CGFloat) = ([:], 20)
    for (idx, sec) in sections.enumerated() where !sec.rows.isEmpty {
      if let title = sec.title {
        appendLabel(.header(idx), title: title, heading: true, gap: gap, in: env)
        gap = 10
      }
      let (start, margin) = (entries.count, sec.drawsCard ? CGFloat(10) : 0)
      for (rowIdx, ctrl) in sec.rows.enumerated() {
        let part: Part =
          ctrl.reuseID.map {
            let count = counts[$0, default: 0]
            counts[$0] = count + 1
            return .control($0, count)
          } ?? .row(idx, rowIdx, ctrl.viewType)
        let view = retained[part] ?? ctrl.makeView()
        ctrl.update(view, env)
        (view as? NativeLayoutView)?.sizeDidChange = { [weak self] in self?.needsLayout = true }
        entries.append(
          Entry(
            key: part, view: view, margin: margin, gap: rowIdx == 0 ? gap + margin : 20,
            height: { ctrl.height(view, $0) }))
      }
      if sec.drawsCard { cards.append(start..<entries.count) }
      gap = sec.drawsCard ? 40 : 0
      if let footer = sec.footer {
        appendLabel(.footer(idx), title: footer, heading: false, gap: 16, in: env)
        gap = 32
      }
    }
    let current = Dictionary(uniqueKeysWithValues: entries.map { ($0.key, $0.view) })
    for (key, view) in retained where current[key] == nil { view.removeFromSuperview() }
    let ordered = entries.map(\.view)
    if !subviews.elementsEqual(ordered, by: { $0 === $1 }) {
      subviews = ordered
      setAccessibilityChildren(subviews)
      Task { @MainActor [weak self] in unsafe self?.window?.recalculateKeyViewLoop() }
    }
    (retained, needsLayout) = (current, true)
  }
  private func appendLabel(
    _ key: Part, title: LocalizedStringResource, heading: Bool, gap: CGFloat,
    in env: NativeViewContext
  ) {
    var res = title
    res.locale = env.locale
    let lbl = retained[key] as? NativeLabel ?? NativeLabel()
    lbl.font = .preferredFont(forTextStyle: heading ? .headline : .caption1)
    (lbl.isSecondary, lbl.value, lbl.isHeading) = (!heading, String(localized: res), heading)
    lbl.align(env.isRightToLeft ? .right : .left)
    entries.append(
      Entry(key: key, view: lbl, margin: 10, gap: gap, height: { lbl.height(for: $0) }))
  }
  override func layout() {
    super.layout()
    guard !placing, let clip = parentView, clip.bounds.width > 1 else { return }
    placing = true
    defer { placing = false }
    let width = clip.bounds.width
    var top: CGFloat = 0
    for item in entries {
      top += item.gap
      let left = 20 + item.margin
      let avail = max(1, width - 2 * left)
      let rect = CGRect(x: left, y: top, width: avail, height: ceil(max(0, item.height(avail))))
      item.view.place(in: rect)
      top = rect.maxY
    }
    cardFrames = cards.map {
      entries[$0.lowerBound].view.frame.union(entries[$0.upperBound - 1].view.frame)
        .insetBy(dx: -10, dy: -10)
    }
    separators = cards.flatMap { range in
      range.dropFirst().map {
        let rect = entries[$0].view.frame
        return CGRect(x: rect.minX, y: rect.minY - 10, width: rect.width, height: 1)
      }
    }
    let size = CGSize(width: width, height: max(clip.bounds.height, top + 24))
    if frame.size != size { setFrameSize(size) }
    needsDisplay = true
  }
  override func draw(_ dirtyRect: NSRect) {
    NSColor.labelColor.withAlphaComponent(0.035).setFill()
    for card in cardFrames where card.intersects(dirtyRect) {
      NSBezierPath(roundedRect: card, xRadius: 12, yRadius: 12).fill()
    }
    NSColor.separatorColor.withAlphaComponent(0.12).setFill()
    for sep in separators where sep.intersects(dirtyRect) { sep.fill() }
  }
}

/// Retains General settings controls for one server window across workspace navigation.
@MainActor public final class MacGeneralSettingsRetention {
  private(set) var scope: ServerWindowID?
  var document: SettingsDocument?
  /// Creates empty storage for one window.
  public init() {}
  /// Connects a Settings page to the General controls of its owning window.
  public func bind(to next: ServerWindowID, in context: inout NativeViewContext) {
    if scope != next { (scope, document) = (next, nil) }
    context[GeneralSettingsOwner.self] = GeneralSettingsOwner(value: self, window: next)
  }
}
struct GeneralSettingsOwner: NativeContextKey {
  weak var value: MacGeneralSettingsRetention?
  var window: ServerWindowID?
  static var defaultValue: Self { Self() }
}
final class SettingsValueRow: FlowRow {
  static func content(
    _ title: String, value: String? = nil, error: Bool = false, selectable: Bool = false,
    mode: NSLineBreakMode = .byWordWrapping
  ) -> NativeSettingsContent {
    .row(
      make: { SettingsValueRow() },
      update: { row, env in
        row.apply(title, value: value, error: error, selectable: selectable, in: env)
        (row.value.maximumNumberOfLines, row.value.lineBreakMode) =
          (mode == .byTruncatingMiddle ? 1 : 0, mode)
      })
  }
  private let title = NativeLabel.styled()
  private let value = NativeLabel.styled()
  private var rtl = false
  override init(frame: CGRect) {
    super.init(frame: frame)
    for lbl in [title, value] {
      addSubview(lbl)
      lbl.configureAccessibility(isElement: false)
    }
    configureAccessibility(role: .staticText, isElement: true)
  }
  func apply(
    _ name: String, value content: String?, error: Bool, selectable: Bool, in env: NativeViewContext
  ) {
    (rtl, title.value) = (env.isRightToLeft, name)
    title.align(rtl ? .right : .left)
    title.textColor =
      (error && content == nil) ? .systemRed : (content == nil ? .secondaryLabel : .primaryLabel)
    value.textColor = error ? .systemRed : (selectable ? .primaryLabel : .secondaryLabel)
    (value.isSelectable, value.value, value.isHidden) = (selectable, content ?? "", content == nil)
    value.configureAccessibility(isElement: selectable)
    configureAccessibility(label: name, value: content, role: selectable ? .group : .staticText)
    requestLayout()
  }
  override func height(at width: CGFloat, place: Bool) -> CGFloat {
    let (lblH, lblW) = (title.height(for: width), title.lineWidth)
    let stacked = !value.isHidden && lblW + 12 + value.lineWidth > width
    let valH = value.isHidden ? 0 : value.height(for: width)
    if place {
      let firstW = stacked || value.isHidden ? width : lblW
      title.place(x: rtl ? width - firstW : 0, y: 0, width: firstW, height: lblH)
      if !value.isHidden {
        let rem = stacked ? width : width - firstW - 12
        value.align(stacked ? title.alignment : (rtl ? .left : .right))
        value.place(x: rtl ? 0 : width - rem, y: stacked ? lblH + 4 : 0, width: rem, height: valH)
      }
    }
    return stacked ? lblH + 4 + valH : max(lblH, valH)
  }
}
