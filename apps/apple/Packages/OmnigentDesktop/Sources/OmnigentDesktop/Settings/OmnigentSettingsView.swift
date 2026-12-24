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

  /// Builds standalone Settings. The main app uses tabs directly in its own sidebar.
  public func makeView(in context: NativeViewContext = .init()) -> SettingsTabWindow {
    SettingsTabWindow(tabs: tabs, selection: selection, in: context)
  }

  /// Every tab, in order: General and Notifications, the app's, then Local Server and Advanced.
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
  /// A one-line description for Settings.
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

/// The built-in Settings tabs' ids (their titles); the app's extra tabs use their own titles.
public enum SettingsTabID {
  /// General.
  public static let general = "General"
  /// Notifications.
  public static let notifications = "Notifications"
  /// Local Server.
  public static let localServer = "Local Server"
  /// Advanced.
  public static let advanced = "Advanced"
}

/// The title and lazily created pane of a Settings category.
public struct SettingsTabItem: Identifiable {
  /// The tab title, also its identity.
  public let title: String
  /// An SF Symbol.
  public let systemImage: String
  /// A split view takes the whole width instead of a readable column.
  public let isWide: Bool
  private let make: @MainActor (NativeViewContext) -> NSView
  private let refresh: @MainActor (NSView, NativeViewContext) -> Void

  /// Creates a tab. Only the visible pane is built.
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

  /// The title.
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

/// Standalone Settings, with a category selector above the current pane.
public final class SettingsTabWindow: NativeLayoutView {
  private let tabs: [SettingsTabItem]
  private let selection: NativeValue<String>?
  private let selector: NSSegmentedControl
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
    selector = NSSegmentedControl(
      labels: tabs.map(\.title), trackingMode: .selectOne,
      target: nil, action: nil)
    super.init(frame: .zero)
    selector.segmentDistribution = .fillEqually
    selector.target = self
    selector.action = #selector(selected)
    for (index, tab) in tabs.enumerated() {
      selector.setImage(
        NSImage(systemSymbolName: tab.systemImage, accessibilityDescription: nil), forSegment: index
      )
    }
    addSubview(selector)
    observation.bind {
      selection?.value
    } update: { [weak self] value in
      self?.show(tabs.firstIndex(where: { $0.id == value }) ?? 0)
    }
  }

  @objc private func selected() {
    let index = selector.selectedSegment
    guard tabs.indices.contains(index) else { return }
    selection?.value = tabs[index].id
    show(index)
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
      in: CGRect(
        x: (rect.width - width) / 2, y: 12, width: width,
        height: selector.fittingSize.height))
    guard let selectedIndex else { return }
    let available = tabs[selectedIndex].isWide ? rect.width : min(rect.width, Self.formWidth)
    let top = selector.frame.maxY + 8
    pane?.place(
      in: CGRect(
        x: (rect.width - available) / 2, y: top, width: available,
        height: max(0, rect.height - top)))
  }
}

/// An AppKit settings group, with either a standard card or a complete custom layout.
public struct DesktopSettingsSection {
  let title: LocalizedStringResource?
  let footer: LocalizedStringResource?
  let rows: [NativeSettingsContent]
  let drawsCard: Bool

  /// A heading, native controls separated by dividers, and an optional explanation.
  public init(
    _ title: LocalizedStringResource? = nil, footer: LocalizedStringResource? = nil,
    rows: [NativeSettingsContent]
  ) {
    self.title = title
    self.footer = footer
    self.rows = rows
    drawsCard = true
  }

  /// A full-width native section that provides its own headings and groups.
  public init(content: NativeSettingsContent) {
    rows = [content]
    title = nil
    footer = nil
    drawsCard = false
  }

  /// Presents the same observed groups in a settings category or a standalone window.
  @MainActor public static func form(
    in context: NativeViewContext = .init(),
    sections: @escaping @MainActor (NativeViewContext) -> [Self]
  ) -> NSView {
    MacGeneralSettingsForm(in: context, sections: sections)
  }
}

/// The destination of a newly opened Mac window.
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
      height: { view, _ in view.fittingSize.height })
  }

  final class Row: NSStackView {
    private let label = NSTextField(wrappingLabelWithString: "")
    private let popup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let problem = NSTextField(wrappingLabelWithString: "")
    private var model: DefaultServerSetting?
    private var locale = Locale.current
    private var needsMenu = true
    private var selectedURL: URL?

    init() {
      super.init(frame: .zero)
      orientation = .vertical
      alignment = .leading
      spacing = 4
      label.setContentHuggingPriority(.defaultLow, for: .horizontal)
      popup.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      popup.lineBreakMode = .byTruncatingMiddle
      popup.setAccessibilityIdentifier("settings.default-server")
      let controls = NSStackView(views: [label, popup])
      controls.alignment = .centerY
      controls.spacing = 12
      addArrangedSubview(controls)
      problem.textColor = .secondaryLabelColor
      problem.font = .preferredFont(forTextStyle: .callout)
      addArrangedSubview(problem)
      for view in [controls, problem] {
        view.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
      }
      NotificationCenter.default.addObserver(
        self, selector: #selector(prepareMenu), name: NSPopUpButton.willPopUpNotification,
        object: popup)
    }

    required init?(coder: NSCoder) { nil }

    func apply(_ next: DefaultServerSetting, environment: NativeViewContext) {
      let localeChanged = locale != environment.locale
      locale = environment.locale
      let labelText = String(localized: "New windows open on", locale: locale)
      if label.stringValue != labelText {
        label.stringValue = labelText
        popup.setAccessibilityLabel(labelText)
      }
      popup.isEnabled = environment.isEnabled
      let newProblem =
        next.error.map {
          String(
            localized: "Your organization's server list was ignored: \($0.localizedSummary)",
            locale: locale)
        } ?? ""
      if problem.stringValue != newProblem { problem.stringValue = newProblem }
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
        let item = option(next.selection, title: closedTitle(next))
        menu.addItem(item)
        popup.select(item)
      }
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
      let menu = NSMenu()
      menu.addItem(option(nil, title: pickerTitle))
      if !model.managed.isEmpty {
        menu.addItem(
          .sectionHeader(title: String(localized: "Provided by your organization", locale: locale)))
        for server in model.managed { menu.addItem(option(server.url, title: server.displayName)) }
      }
      let recents = ManagedPreferences.excludingManaged(model.recents, managed: model.managed)
      if !recents.isEmpty {
        menu.addItem(.sectionHeader(title: String(localized: "Recent", locale: locale)))
        for url in recents { menu.addItem(option(url, title: recentTitle(url))) }
      }
      if let current = model.selection {
        let match = menu.items.first { ($0.representedObject as? URL) == current }
        let selected = match ?? option(current, title: current.absoluteString)
        if match == nil { menu.addItem(selected) }
        popup.menu = menu
        popup.select(selected)
      } else {
        popup.menu = menu
        popup.selectItem(at: 0)
      }
    }

    private func option(_ url: URL?, title: String) -> NSMenuItem {
      let item = NSMenuItem(title: title, action: #selector(choose(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = url
      return item
    }

    @objc private func choose(_ sender: NSMenuItem) {
      guard popup.isEnabled, let menu = popup.menu, menu.index(of: sender) >= 0 else { return }
      model?.selection = sender.representedObject as? URL
    }
  }
}

/// A scrolling document that keeps the controls and their field editors across model updates.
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
    let label = retained[key] as? NSTextField ?? NSTextField(wrappingLabelWithString: "")
    label.font = .preferredFont(forTextStyle: heading ? .headline : .caption1)
    label.textColor = heading ? .labelColor : .secondaryLabelColor
    label.alignment = environment.isRightToLeft ? .right : .left
    let text = String(localized: resource)
    if label.stringValue != text { label.stringValue = text }
    if heading { label.setAccessibilityRole(.init(rawValue: "AXHeading")) }
    entries.append(
      Entry(
        key: key, view: label, margin: 10, gap: gap,
        height: { width in
          ceil(
            label.cell?.cellSize(
              forBounds: CGRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)
            ).height ?? 0)
        }))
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
      if entry.view.frame != rect { entry.view.frame = rect }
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

/// The native General controls one server window can reuse when returning from its workspace.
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
        height: { row, _ in row.fittingSize.height })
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

/// Long server names and URLs stack at narrow widths without dropping either value.
final class SettingsValueRow: NSView {
  static func content(
    _ title: String, value: String? = nil, error: Bool = false, selectable: Bool = false,
    lineBreakMode: NSLineBreakMode = .byWordWrapping
  ) -> NativeSettingsContent {
    NativeSettingsContent(
      makeView: { SettingsValueRow() },
      update: { row, environment in
        row.apply(title, value: value, error: error, selectable: selectable, in: environment)
        row.value.lineBreakMode = lineBreakMode
        row.value.maximumNumberOfLines = lineBreakMode == .byTruncatingMiddle ? 1 : 0
      },
      height: { row, width in row.height(at: width) }
    )
  }

  private let title = NSTextField(wrappingLabelWithString: "")
  private let value = NSTextField(wrappingLabelWithString: "")
  private var rtl = false
  override var isFlipped: Bool { true }

  init() {
    super.init(frame: .zero)
    addSubview(title)
    addSubview(value)
    title.setAccessibilityElement(false)
    value.setAccessibilityElement(false)
    setAccessibilityElement(true)
    setAccessibilityRole(.staticText)
  }

  required init?(coder: NSCoder) { nil }

  func apply(
    _ name: String, value content: String?, error: Bool, selectable: Bool,
    in environment: NativeViewContext
  ) {
    rtl = environment.isRightToLeft
    title.stringValue = name
    title.alignment = rtl ? .right : .left
    title.font = .preferredFont(forTextStyle: .body)
    title.textColor = content == nil ? .secondaryLabelColor : .labelColor
    if error && content == nil { title.textColor = .systemRed }
    value.font = title.font
    value.textColor = selectable ? .labelColor : .secondaryLabelColor
    if error { value.textColor = .systemRed }
    value.isSelectable = selectable
    if value.stringValue != content ?? "" { value.stringValue = content ?? "" }
    value.setAccessibilityElement(selectable)
    setAccessibilityRole(selectable ? .group : .staticText)
    value.isHidden = content == nil
    setAccessibilityLabel(name)
    setAccessibilityValue(content)
    needsLayout = true
  }

  func height(at width: CGFloat, place: Bool = false) -> CGFloat {
    func height(_ field: NSTextField) -> CGFloat {
      let rect = CGRect(x: 0, y: 0, width: max(1, width), height: .greatestFiniteMagnitude)
      return ceil(field.cell?.cellSize(forBounds: rect).height ?? 0)
    }
    let labelHeight = height(title)
    let labelWidth = ceil(title.intrinsicContentSize.width)
    let stacked = !value.isHidden && labelWidth + 12 + value.intrinsicContentSize.width > width
    let valueHeight = value.isHidden ? 0 : height(value)
    let total = stacked ? labelHeight + 4 + valueHeight : max(labelHeight, valueHeight)
    if place {
      let firstWidth = stacked || value.isHidden ? width : labelWidth
      title.frame = CGRect(
        x: rtl ? width - firstWidth : 0, y: 0, width: firstWidth, height: labelHeight)
      if !value.isHidden {
        let remaining = stacked ? width : width - firstWidth - 12
        value.alignment = stacked ? title.alignment : (rtl ? .left : .right)
        value.frame = CGRect(
          x: rtl ? 0 : width - remaining, y: stacked ? labelHeight + 4 : 0,
          width: remaining, height: valueHeight)
      }
    }
    return total
  }

  override func layout() {
    super.layout()
    _ = height(at: bounds.width, place: true)
  }
}

private final class ResetPositionRow: NSStackView {
  private let button = NSButton(title: "", target: nil, action: nil)

  init() {
    super.init(frame: .zero)
    orientation = .vertical
    button.target = self
    button.action = #selector(resetPosition)
    addArrangedSubview(button)
  }

  required init?(coder: NSCoder) { nil }

  func apply(_ environment: NativeViewContext) {
    alignment = environment.isRightToLeft ? .trailing : .leading
    button.title = String(localized: "Reset Window Position", locale: environment.locale)
    button.isEnabled = environment.isEnabled
  }

  @objc private func resetPosition() {
    NSWindow.removeFrame(usingName: ServerWindowMetrics.frameAutosaveName)
  }
}
