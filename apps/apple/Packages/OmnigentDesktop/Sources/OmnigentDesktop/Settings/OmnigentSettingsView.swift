public import AppKit
public import Foundation
public import OmnigentPlatform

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
    self.desktop = desktop
    self.recentServers = recentServers
    self.extraTabs = extraTabs
    self.selection = selection
    self.browserSettings = browserSettings
  }

  /// Builds standalone Settings; the main app uses ``tabs`` directly in its own sidebar.
  public func makeView(in context: NativeViewContext = .init()) -> SettingsTabWindow {
    SettingsTabWindow(tabs: tabs, selection: selection, in: context)
  }

  /// Built-in and app-supplied Settings tabs in display order.
  public var tabs: [SettingsTabItem] {
    let leading = [
      SettingsTabItem(SettingsTabID.general, systemImage: "gearshape") { context in
        GeneralSettingsTab(
          preferences: desktop.preferences, managed: desktop.managedPreferences,
          recentServers: recentServers, browserSettings: browserSettings,
          floatingPanel: desktop.floatingPanelShortcut
        ).makeView(in: context)
      },
      SettingsTabItem(SettingsTabID.notifications, systemImage: "bell.badge") { context in
        NotificationSettingsTab(
          preferences: desktop.preferences, notifications: desktop.notifications
        ).makeView(in: context)
      },
    ]
    let trailing = [
      SettingsTabItem(SettingsTabID.localServer, systemImage: "server.rack") { context in
        LocalServerSettingsTab(
          manager: desktop.localServer, preferences: desktop.localServerPreferences,
          showLogs: desktop.showServerLogs
        ).makeView(in: context)
      },
      SettingsTabItem(SettingsTabID.advanced, systemImage: "gearshape.2") { context in
        AdvancedSettingsTab(managed: desktop.managedPreferences).makeView(in: context)
      },
    ]
    return leading + extraTabs + trailing
  }
}

struct GeneralSettingsTab {
  let preferences: DesktopPreferences
  let managed: ManagedPreferences
  let recentServers: [URL]
  var browserSettings: @MainActor () -> [DesktopSettingsSection] = { [] }
  var floatingPanel: FloatingPanelShortcut?

  func makeView(in context: NativeViewContext = .init()) -> MacGeneralSettingsForm {
    let servers = Result { () throws(ManagedPreferencesError) in try managed.servers().servers }
    let selection = NativeValue(
      get: { preferences.defaultServerURL },
      set: { preferences.defaultServerURL = $0 })
    let row: DefaultServerSetting
    switch servers {
    case .success(let values):
      row = DefaultServerSetting(
        selection: selection, managed: values, recents: recentServers, error: nil)
    case .failure(let error):
      row = DefaultServerSetting(
        selection: selection, managed: [], recents: recentServers, error: error)
    }
    return MacGeneralSettingsForm(in: context, retainsControls: true) { _ in
      var sections = [DesktopSettingsSection("Servers", rows: [row.formContent])]
      if let floatingPanel, floatingPanel.isAvailable {
        sections.append(FloatingPanelShortcutSection(shortcut: floatingPanel).section)
      }
      return sections + browserSettings()
    }
  }
}

extension ManagedPreferencesError {
  /// One-line description for Settings.
  public var localizedSummary: String {
    switch self {
    case .notAnArray(let domain): "\(domain) serverUrls is not a list"
    case .tooManyServers(let domain, let count):
      "\(domain) serverUrls has \(count) entries (at most \(ManagedPreferences.maximumServerCount))"
    case .invalidServer(let domain, let index, let reason):
      "\(domain) serverUrls entry \(index + 1) \(reason)"
    case .notABoolean(let domain, let key): "\(domain) \(key) is not a boolean"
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
    self.title = title
    self.systemImage = systemImage
    self.isWide = isWide
    make = content
    refresh =
      update ?? { view, context in
        (view as? MacGeneralSettingsForm)?.update(in: context)
        (view as? NotificationSettingsForm.Form)?.update(in: context)
      }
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
  private let tabs: [SettingsTabItem]
  private let selection: NativeValue<String>?
  private let selector = NativeSegments(label: String(localized: "Settings"))
  private let observation = NativeObservation()
  private let context: NativeViewContext
  private var selectedIndex: Int?
  private var pane: NSView?

  static let formWidth: CGFloat = 580
  static let formHeight: CGFloat = 680

  init(tabs: [SettingsTabItem], selection: NativeValue<String>?, in context: NativeViewContext) {
    self.tabs = tabs
    self.selection = selection
    self.context = context
    super.init(frame: .zero)
    selector.segmentDistribution = .fillEqually
    selector.show(tabs.map(\.title), selected: 0)
    for (index, tab) in tabs.enumerated() {
      selector.setImage(
        NSImage(systemSymbolName: tab.systemImage, accessibilityDescription: nil), forSegment: index
      )
    }
    selector.onSelect = { [weak self] index in
      guard let self, self.tabs.indices.contains(index) else { return }
      self.selection?.value = self.tabs[index].id
      self.show(index)
    }
    addSubview(selector)
    observation.bind {
      selection?.value
    } update: { [weak self] value in
      self?.show(tabs.firstIndex(where: { $0.id == value }) ?? 0)
    }
  }

  private func show(_ index: Int) {
    guard tabs.indices.contains(index), selectedIndex != index else { return }
    selectedIndex = index
    selector.selectedSegment = index
    pane?.removeFromSuperview()
    let view = tabs[index].makeView(in: context)
    addSubview(view)
    pane = view
    needsLayout = true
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
    guard let selectedIndex else { return }
    let available = tabs[selectedIndex].isWide ? rect.width : min(rect.width, Self.formWidth)
    let top = selector.frame.maxY + 8
    pane?.place(
      x: (rect.width - available) / 2, y: top, width: available, height: max(0, rect.height - top))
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
  ) {
    self.title = title
    self.footer = footer
    self.rows = rows
    drawsCard = true
  }

  /// Creates a full-width native section that draws its own headings and groups.
  public init(content: NativeSettingsContent) {
    rows = [content]
    title = nil
    footer = nil
    drawsCard = false
  }

  /// Presents observed groups in a settings category or standalone window.
  @MainActor public static func form(
    in context: NativeViewContext = .init(),
    sections: @escaping @MainActor (NativeViewContext) -> [Self]
  ) -> NSView {
    MacGeneralSettingsForm(in: context, sections: sections)
  }
}

/// Destination picker for newly opened Mac windows.
struct DefaultServerSetting {
  @NativeValue var selection: URL?
  let managed: [ManagedServer]
  let recents: [URL]
  let error: ManagedPreferencesError?

  var formContent: NativeSettingsContent {
    NativeSettingsContent(
      reuseID: "settings.default-server",
      makeView: { Row() },
      update: { view, environment in view.apply(self, environment: environment) },
      height: { view, width in view.contentSizeThatFits(width: width).height })
  }

  final class Row: NativeLayoutView {
    private let stack = NativeStack(.vertical, spacing: 4)
    private let controls = NativeStack(.horizontal, spacing: 12, alignment: .center)
    private let label = NativeLabel()
    private let popup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let problem = NativeLabel("", font: .preferredFont(forTextStyle: .callout), secondary: true)
    private var model: DefaultServerSetting?
    private var locale = Locale.current
    private var needsMenu = true
    private var selectedURL: URL?

    override init(frame: CGRect) {
      super.init(frame: frame)
      popup.lineBreakMode = .byTruncatingMiddle
      popup.identify("settings.default-server")
      controls.append(label, share: 1)
      controls.append(popup)
      stack.append(controls)
      stack.append(problem)
      addSubview(stack)
      NotificationCenter.default.addObserver(
        self, selector: #selector(prepareMenu), name: NSPopUpButton.willPopUpNotification,
        object: popup)
    }

    func apply(_ next: DefaultServerSetting, environment: NativeViewContext) {
      let localeChanged = locale != environment.locale
      locale = environment.locale
      let labelText = String(localized: "New windows open on", locale: locale)
      if label.value != labelText {
        label.value = labelText
        popup.configureAccessibility(label: labelText)
      }
      popup.isEnabled = environment.isEnabled
      let newProblem =
        next.error.map {
          String(
            localized: "Your organization's server list was ignored: \($0.localizedSummary)",
            locale: locale)
        } ?? ""
      problem.value = newProblem
      problem.isHidden = newProblem.isEmpty
      let changed =
        model == nil || localeChanged || model?.managed != next.managed
        || model?.recents != next.recents || selectedURL != next.selection
      model = next
      guard changed else { return }
      selectedURL = next.selection
      needsMenu = true
      if let menu = popup.menu {
        menu.removeAllItems()
        let item = menuEntry(next.selection, title: closedTitle(next)).makeNSMenuItem()
        menu.addItem(item)
        popup.select(item)
      }
      invalidateMeasurement()
    }

    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      stack.preferredSize(in: limit)
    }

    private var pickerTitle: String { String(localized: "Server picker", locale: locale) }

    private func closedTitle(_ model: DefaultServerSetting) -> String {
      guard let url = model.selection else { return pickerTitle }
      if let server = model.managed.first(where: { $0.url == url }) { return server.displayName }
      if model.recents.contains(url),
        !ManagedPreferences.excludingManaged([url], managed: model.managed).isEmpty
      {
        return recentTitle(url)
      }
      return url.absoluteString
    }

    private func recentTitle(_ url: URL) -> String {
      url.host(percentEncoded: false) ?? url.absoluteString
    }

    @objc private func prepareMenu() {
      guard needsMenu, let model else { return }
      needsMenu = false
      var entries = [menuEntry(nil, title: pickerTitle)]
      var urls: [URL?] = [nil]
      if !model.managed.isEmpty {
        let group = String(localized: "Provided by your organization", locale: locale)
        for server in model.managed {
          entries.append(menuEntry(server.url, title: server.displayName, group: group))
          urls.append(server.url)
        }
      }
      let recents = ManagedPreferences.excludingManaged(model.recents, managed: model.managed)
      if !recents.isEmpty {
        let group = String(localized: "Recent", locale: locale)
        for url in recents {
          entries.append(menuEntry(url, title: recentTitle(url), group: group))
          urls.append(url)
        }
      }
      if let current = model.selection, !urls.contains(current) {
        entries.append(menuEntry(current, title: current.absoluteString))
        urls.append(current)
      }
      let menu = NativeMenu.makeNSMenu(entries)
      let selectable = menu.items.filter { !$0.isSeparatorItem && $0.isEnabled }
      popup.menu = menu
      if let current = model.selection, let index = urls.firstIndex(of: current),
        selectable.indices.contains(index)
      {
        popup.select(selectable[index])
      } else {
        popup.selectItem(at: 0)
      }
    }

    private func menuEntry(_ url: URL?, title: String, group: String? = nil) -> NativeMenuItem {
      NativeMenuItem(title: title, group: group) { [weak self] in
        guard let self, self.popup.isEnabled else { return }
        self.model?.selection = url
      }
    }
  }
}

/// Scrolling document that retains controls and field editors across model updates.
final class MacGeneralSettingsForm: NSScrollView {
  private let observation = NativeObservation()
  private let sections: (NativeViewContext) -> [DesktopSettingsSection]
  private let owner: GeneralSettingsOwner
  private var context: NativeViewContext

  init(
    in context: NativeViewContext = .init(), retainsControls: Bool = false,
    sections: @escaping (NativeViewContext) -> [DesktopSettingsSection]
  ) {
    self.sections = sections
    self.context = context
    owner = retainsControls ? context[GeneralSettingsOwner.self] : GeneralSettingsOwner()
    super.init(frame: .zero)
    scrollerStyle = .overlay
    drawsBackground = false
    hasVerticalScroller = true
    autohidesScrollers = true
    update(in: context)
  }

  required init?(coder: NSCoder) { nil }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if unsafe window != nil {
      if documentView == nil { update(in: context) }
    } else if let document = documentView as? SettingsDocument, let retention = owner.value,
      retention.scope == owner.window
    {
      observation.cancel()
      documentView = nil
      document.leave()
      retention.document = document
    }
  }

  func update(in context: NativeViewContext) {
    self.context = context
    if documentView == nil {
      let document = owner.value?.document ?? SettingsDocument()
      owner.value?.document = nil
      document.autoresizingMask = [.width]
      documentView = document
    }
    observation.observe { [weak self] in
      guard let self, let document = documentView as? SettingsDocument else { return }
      document.apply(sections(self.context), in: self.context)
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

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    focusedControl = nil
    focusChange = newWindow?.observe(\.firstResponder, options: []) { [weak self] _, _ in
      Task { @MainActor in self?.revealFocusedControl() }
    }
    super.viewWillMove(toWindow: newWindow)
  }

  @objc private func revealFocusedControl() {
    let responder = unsafe window?.firstResponder
    let editor = responder as? NSTextView
    let control =
      (editor?.isFieldEditor == true ? editor?.delegate as? NSView : nil) ?? responder as? NSView
    guard let control, control.isDescendant(of: self) else {
      focusedControl = nil
      return
    }
    guard focusedControl !== control else { return }
    focusedControl = control
    if !visibleRect.contains(convert(control.bounds, from: control)) {
      control.scrollToVisible(control.bounds)
    }
  }

  override var isFlipped: Bool { true }

  func leave() {
    entries.removeAll()
    cards.removeAll()
    cardFrames.removeAll()
    separators.removeAll()
    retained = retained.filter { key, _ in
      if case .control(_, 0) = key { return true }
      return false
    }
    subviews = []
    setAccessibilityChildren([])
  }

  func apply(_ sections: [DesktopSettingsSection], in environment: NativeViewContext) {
    entries.removeAll(keepingCapacity: true)
    cards.removeAll(keepingCapacity: true)
    var instances: [NativeSettingsContent.ReuseID: Int] = [:]
    var gap: CGFloat = 20
    for (index, section) in sections.enumerated() where !section.rows.isEmpty {
      if let title = section.title {
        appendLabel(.header(index), title: title, heading: true, gap: gap, in: environment)
        gap = 10
      }
      let start = entries.count
      let margin: CGFloat = section.drawsCard ? 10 : 0
      for (row, control) in section.rows.enumerated() {
        let part: Part
        if let id = control.reuseID {
          part = .control(id, instances[id, default: 0])
          instances[id, default: 0] += 1
        } else {
          part = .row(index, row, control.viewType)
        }
        let view = retained[part] ?? control.makeView()
        control.update(view, environment)
        (view as? NativeLayoutView)?.sizeDidChange = { [weak self] in self?.needsLayout = true }
        entries.append(
          Entry(
            key: part, view: view, margin: margin, gap: row == 0 ? gap + margin : 20,
            height: { control.height(view, $0) }))
      }
      if section.drawsCard { cards.append(start..<entries.count) }
      gap = section.drawsCard ? 40 : 0
      if let footer = section.footer {
        appendLabel(.footer(index), title: footer, heading: false, gap: 16, in: environment)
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
    retained = current
    needsLayout = true
  }

  private func appendLabel(
    _ key: Part, title: LocalizedStringResource, heading: Bool, gap: CGFloat,
    in environment: NativeViewContext
  ) {
    var resource = title
    resource.locale = environment.locale
    let label = retained[key] as? NativeLabel ?? NativeLabel()
    label.font = .preferredFont(forTextStyle: heading ? .headline : .caption1)
    label.isSecondary = !heading
    label.align(environment.isRightToLeft ? .right : .left)
    label.value = String(localized: resource)
    label.isHeading = heading
    entries.append(
      Entry(key: key, view: label, margin: 10, gap: gap, height: { label.height(for: $0) }))
  }

  override func layout() {
    super.layout()
    guard !placing, let clip = unsafe superview, clip.bounds.width > 1 else { return }
    placing = true
    defer { placing = false }
    let inset: CGFloat = 20
    let width = clip.bounds.width
    var top: CGFloat = 0
    for entry in entries {
      top += entry.gap
      let left = inset + entry.margin
      let available = max(1, width - 2 * left)
      let rect = CGRect(
        x: left, y: top, width: available, height: ceil(max(0, entry.height(available))))
      entry.view.place(in: rect)
      top = rect.maxY
    }
    cardFrames = cards.map { range in
      entries[range.lowerBound].view.frame.union(entries[range.upperBound - 1].view.frame)
        .insetBy(dx: -10, dy: -10)
    }
    separators = cards.flatMap { range in
      range.dropFirst().map { index in
        let rect = entries[index].view.frame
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
    for divider in separators where divider.intersects(dirtyRect) { divider.fill() }
  }
}

/// Retains General settings controls for one server window across workspace navigation.
@MainActor
public final class MacGeneralSettingsRetention {
  private(set) var scope: ServerWindowID?
  var document: SettingsDocument?

  /// Creates empty storage for one window.
  public init() {}

  /// Connects a Settings page to the General controls of its owning window.
  public func bind(to next: ServerWindowID, in context: inout NativeViewContext) {
    if scope != next {
      scope = next
      document = nil
    }
    context[GeneralSettingsOwner.self] = GeneralSettingsOwner(value: self, window: next)
  }
}

struct GeneralSettingsOwner: NativeContextKey {
  weak var value: MacGeneralSettingsRetention?
  var window: ServerWindowID?
  static var defaultValue: Self { Self() }
}

struct AdvancedSettingsTab {
  let managed: ManagedPreferences

  func makeView(in context: NativeViewContext = .init()) -> MacGeneralSettingsForm {
    let snapshot = Result { () throws(ManagedPreferencesError) in try managed.servers() }
    let internalFeatures: String
    do {
      internalFeatures = try managed.internalFeaturesEnabled() ? "On" : "Off"
    } catch {
      internalFeatures = "Off (\(error.localizedSummary))"
    }
    return MacGeneralSettingsForm(in: context) { context in
      let locale = context.locale
      var rows: [NativeSettingsContent] = []
      switch snapshot {
      case .success(let snapshot) where snapshot.servers.isEmpty:
        rows.append(
          SettingsValueRow.content(
            String(localized: "No organization servers are configured.", locale: locale)))
      case .success(let snapshot):
        for server in snapshot.servers {
          rows.append(
            SettingsValueRow.content(server.displayName, value: server.url.absoluteString))
        }
        if let domain = snapshot.serversDomain {
          rows.append(
            SettingsValueRow.content(
              String(localized: "Source", locale: locale),
              value: snapshot.serversAreForced ? "\(domain) (profile)" : domain))
        }
      case .failure(let error):
        rows.append(
          SettingsValueRow.content(
            String(localized: "Ignored: \(error.localizedSummary)", locale: locale), error: true))
      }
      rows.append(
        SettingsValueRow.content(
          String(localized: "Internal features", locale: locale), value: internalFeatures))
      let reset = NativeSettingsContent(
        makeView: { ResetPositionRow() },
        update: { row, environment in row.apply(environment) },
        height: { row, width in row.contentSizeThatFits(width: width).height })
      return [
        DesktopSettingsSection(
          "Managed by your organization", footer: "\(domainsFootnote)", rows: rows),
        DesktopSettingsSection("Troubleshooting", rows: [reset]),
      ]
    }
  }

  private var domainsFootnote: String {
    switch managed.domains.count {
    case 0: "No managed preference domain is read."
    case 1: "Read from the \(managed.domains[0]) preference domain."
    default: "Read from the \(managed.domains.formatted(.list(type: .and))) preference domains."
    }
  }
}

/// Label-value row that stacks vertically at narrow widths without dropping either value.
final class SettingsValueRow: NativeLayoutView {
  static func content(
    _ title: String, value: String? = nil, error: Bool = false, selectable: Bool = false,
    lineBreakMode: NSLineBreakMode = .byWordWrapping
  ) -> NativeSettingsContent {
    NativeSettingsContent(
      makeView: { SettingsValueRow() },
      update: { row, environment in
        row.apply(title, value: value, error: error, selectable: selectable, in: environment)
        row.value.maximumNumberOfLines = lineBreakMode == .byTruncatingMiddle ? 1 : 0
        row.value.lineBreakMode = lineBreakMode
      },
      height: { row, width in row.height(at: width) }
    )
  }

  private let title = NativeLabel("", font: .preferredFont(forTextStyle: .body))
  private let value = NativeLabel("", font: .preferredFont(forTextStyle: .body))
  private var rtl = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(title)
    addSubview(value)
    title.configureAccessibility(isElement: false)
    value.configureAccessibility(isElement: false)
    configureAccessibility(role: .staticText, isElement: true)
  }

  func apply(
    _ name: String, value content: String?, error: Bool, selectable: Bool,
    in environment: NativeViewContext
  ) {
    rtl = environment.isRightToLeft
    title.value = name
    title.align(rtl ? .right : .left)
    title.textColor = (error && content == nil) ? .systemRed : (content == nil ? .secondaryLabel : .primaryLabel)
    value.textColor = error ? .systemRed : (selectable ? .primaryLabel : .secondaryLabel)
    value.isSelectable = selectable
    value.value = content ?? ""
    value.configureAccessibility(isElement: selectable)
    value.isHidden = content == nil
    configureAccessibility(
      label: name, value: content, role: selectable ? .group : .staticText)
    requestLayout()
  }

  func height(at width: CGFloat, place: Bool = false) -> CGFloat {
    let labelHeight = title.height(for: width)
    let labelWidth = title.lineWidth
    let stacked = !value.isHidden && labelWidth + 12 + value.lineWidth > width
    let valueHeight = value.isHidden ? 0 : value.height(for: width)
    let total = stacked ? labelHeight + 4 + valueHeight : max(labelHeight, valueHeight)
    if place {
      let firstWidth = stacked || value.isHidden ? width : labelWidth
      title.place(x: rtl ? width - firstWidth : 0, y: 0, width: firstWidth, height: labelHeight)
      if !value.isHidden {
        let remaining = stacked ? width : width - firstWidth - 12
        value.align(stacked ? title.alignment : (rtl ? .left : .right))
        value.place(
          x: rtl ? 0 : width - remaining, y: stacked ? labelHeight + 4 : 0,
          width: remaining, height: valueHeight)
      }
    }
    return total
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? 400
    return CGSize(width: width, height: height(at: width))
  }

  override func arrange(in rect: CGRect) {
    _ = height(at: rect.width, place: true)
  }
}

private final class ResetPositionRow: NativeLayoutView {
  private let button = NativeButton("") {
    NSWindow.removeFrame(usingName: ServerWindowMetrics.frameAutosaveName)
  }
  private var rtl = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(button)
  }

  func apply(_ environment: NativeViewContext) {
    rtl = environment.isRightToLeft
    button.setTitle(String(localized: "Reset Window Position", locale: environment.locale))
    button.isEnabled = environment.isEnabled
    invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let size = button.contentSizeThatFits(width: limit.width)
    return CGSize(width: limit.width ?? size.width, height: size.height)
  }

  override func arrange(in rect: CGRect) {
    let size = button.contentSizeThatFits(width: rect.width)
    button.place(x: rtl ? rect.width - size.width : 0, y: 0, width: size.width, height: size.height)
  }
}
