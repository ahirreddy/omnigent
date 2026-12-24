import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentRemoteBrowser
import OmnigentStores
import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

// MARK: - Sessionless New Tab

/// Inbox, grids and other session-less pages have no tab strip. Let the user choose the
/// session whose host should run the browser.
struct SessionlessNewTab: PageAdapter {
  let tabs: WindowTabs
  let isPresented: NativeValue<Bool>
  var local: Void = ()
  var identity: AnyHashable { ObjectIdentifier(tabs.session) }

  func render(in page: PageAdapterContent<Self>) {
    let dismiss: @MainActor () -> Void = { isPresented.value = false }
    #if os(macOS)
      if isPresented.value {
        page.show(SessionlessNewTabPanel(tabs: tabs, close: dismiss))
      } else {
        page.show(NativeView(frame: .zero))
      }
    #else
      guard isPresented.value else {
        page.dismissSheet()
        return
      }
      let picker = SessionlessNewTabPage(tabs: tabs, close: dismiss)
      page.present(
        picker, id: identity, title: "New Tab", size: CGSize(width: 460, height: 520),
        onDismiss: dismiss)
    #endif
  }
}

struct SessionlessTabOption: Equatable, Identifiable {
  let id: String
  let title: String
  let workspace: String

  func matches(_ search: String) -> Bool {
    search.isEmpty || title.localizedCaseInsensitiveContains(search)
      || workspace.localizedCaseInsensitiveContains(search)
      || id.localizedCaseInsensitiveContains(search)
  }
}

extension SessionlessTabOption {
  init(_ session: OmnigentCoreFFI.SessionSummary) {
    self.init(id: session.id, title: session.title, workspace: session.workspace)
  }
}

extension WindowTabs {
  func sessionlessTabOptions(matching search: String = "") -> [SessionlessTabOption] {
    let sandbox = session.remoteBrowsers?.backend == nil && !session.sandboxChromeHosts.isEmpty
    let chrome = session.remoteBrowsers?.backend == .chrome || sandbox
    return session.connection.sessionList.sessionsByID.values.filter {
      !$0.isArchived && !$0.id.hasPrefix("temp:") && $0.configuration?.parentId == nil
        && (!chrome || remoteBrowserMode(permissionLevel: $0.permissionLevel) == .control)
        && (!sandbox || session.sandboxChromeHosts.contains($0.configuration?.hostId ?? ""))
        && (search.isEmpty || SessionlessTabOption($0).matches(search))
    }.sorted { $0.updatedAt == $1.updatedAt ? $0.id < $1.id : $0.updatedAt > $1.updatedAt }
      .map(SessionlessTabOption.init)
  }
}

#if os(iOS)
  struct SessionlessNewTabPage: PageContent {
    let tabs: WindowTabs
    let close: @MainActor () -> Void

    func makeView(in context: NativeViewContext) -> NativeView {
      let picker = SessionlessPicker(in: context)
      update(picker, in: context)
      return picker
    }

    func update(_ view: NativeView, in context: NativeViewContext) {
      (view as? SessionlessPicker)?.show(self)
    }
  }

  private final class SessionlessPicker: NativeLayoutView, UISearchBarDelegate {
    private let field = UISearchBar(frame: .zero)
    private let list = NativeListView<Int, String>(
      style: .plain, rowHeight: .automatic(estimated: 56))
    private let instruction = UILabel()
    private let empty = UILabel()
    private var options: [SessionlessTabOption] = []
    private var filteredByID: [String: SessionlessTabOption] = [:]
    private var screen: SessionlessNewTabPage?

    init(in context: NativeViewContext) {
      super.init(frame: .zero)
      identify("newtab-session-picker")
      let column = NativeStack(spacing: 12, insets: .init(16))
      let header = NativeStack(.horizontal, spacing: 8)
      let label = contentLabel("New Tab", font: context.font(.title2))
      label.accessibilityTraits.insert(.header)
      header.append(label, share: 1)
      header.append(ContentAction("Done", in: context) { [weak self] in self?.screen?.close() })
      column.append(header)
      column.append(
        ContentAction("New Session", symbol: "square.and.pencil", in: context) { [weak self] in
          guard let screen = self?.screen else { return }
          screen.close()
          screen.tabs.groups.show(.newSession)
        })
      column.append(
        NativeStack(
          .horizontal, spacing: 6,
          views: [
            contentIcon(TabKind.remoteBrowser.systemImage, size: 16),
            contentLabel("Remote Browser", font: context.font(.headline)),
          ]))
      for text in [instruction, empty] {
        text.font = context.font(.callout)
        text.numberOfLines = 0
        text.adjustsFontForContentSizeCategory = true
        text.textColor = .secondaryLabel
      }
      column.append(instruction)
      field.placeholder = "Find a session"
      field.searchBarStyle = .minimal
      field.accessibilityIdentifier = "newtab-session-search"
      field.delegate = self
      column.append(field, fixed: 48)
      list.tableView.keyboardDismissMode = .onDrag
      empty.textAlignment = .center
      list.emptyView = empty
      list.activationPolicy = .singleClick
      list.configureUIKitCell = { [weak self] cell, id, state in
        guard let option = self?.filteredByID[id] else { return }
        var text = UIListContentConfiguration.subtitleCell()
        text.text = option.title.isEmpty ? "Untitled session" : option.title
        text.secondaryText = option.workspace.isEmpty ? option.id : option.workspace
        text.textProperties.numberOfLines = 1
        text.secondaryTextProperties.numberOfLines = 1
        text.secondaryTextProperties.color = .secondaryLabel
        cell.contentConfiguration = text
        cell.accessibilityIdentifier = "newtab-remote-session/" + option.id
        cell.accessibilityTraits = state.isEnabled ? .button : [.button, .notEnabled]
        cell.isUserInteractionEnabled = state.isEnabled
      }
      list.onActivate = { [weak self] id, _ in
        guard let self, self.list.isEnabled, let screen = self.screen,
          self.filteredByID[id] != nil
        else { return }
        screen.close()
        screen.tabs.openRemoteBrowserFromPicker(in: id)
      }
      column.append(list, share: 1)
      addSubview(column)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show(_ source: SessionlessNewTabPage) {
      screen = source
      let issue = source.tabs.session.remoteBrowserLaunchIssue
      let message = issue?.detail ?? "Choose the session whose host will stream the browser."
      if instruction.text != message {
        instruction.text = message
        invalidateMeasurement()
      }
      let rows = source.tabs.sessionlessTabOptions()
      let canOpen = issue != .missingConnector
      guard rows != options || list.isEnabled != canOpen || empty.text == nil else { return }
      options = rows
      list.isEnabled = canOpen
      filter(field.text ?? "")
    }

    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
      filter(searchText)
    }

    private func filter(_ query: String) {
      let filtered = options.filter { $0.matches(query) }
      filteredByID = Dictionary(
        filtered.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
      empty.text =
        query.isEmpty
        ? "Open or create a session to use its remote browser." : "No matching sessions."
      list.apply(rows: filtered.map(\.id))
    }
  }
#endif

// MARK: - Sessionless New Tab Panel

#if os(macOS)
  struct SessionlessNewTabPanel: PageContent {
    let tabs: WindowTabs
    let close: () -> Void

    private var panel: MacAttachedPanel<SessionlessTabPanel> {
      let options = tabs.sessionlessTabOptions()
      let issue = tabs.session.remoteBrowserLaunchIssue
      return MacAttachedPanel { dismiss in
        SessionlessTabPanel(dismiss: dismiss)
      } update: { panel, environment in
        panel.show(
          options, issue: issue,
          locale: environment.locale, newSession: { tabs.groups.show(.newSession) },
          choose: { tabs.openRemoteBrowserFromPicker(in: $0) })
      } dismissed: {
        close()
      }
    }

    func makeView(in context: NativeViewContext) -> NativeView {
      panel.makeView(in: context)
    }

    func update(_ view: NativeView, in context: NativeViewContext) {
      (view as? BoundControl<MacAttachedPanel<SessionlessTabPanel>>)?.apply(panel, in: context)
    }
  }

  final class SessionlessTabPanel: NSPanel, NSSearchFieldDelegate {
    let search = NSSearchField()
    let choices = SessionlessTabList()
    private let heading = NSTextField(labelWithString: "")
    private let done = NSButton()
    private let newSession = NSButton()
    private let browser = NSTextField(labelWithString: "")
    private let instruction = NSTextField(wrappingLabelWithString: "")
    private let dismiss: MacAttachedPanel<SessionlessTabPanel>.Dismiss
    private var create: (() -> Void)?

    init(dismiss: @escaping MacAttachedPanel<SessionlessTabPanel>.Dismiss) {
      self.dismiss = dismiss
      super.init(
        contentRect: CGRect(x: 0, y: 0, width: 440, height: 420),
        styleMask: [.titled, .resizable], backing: .buffered, defer: false)
      contentMinSize = NSSize(width: 370, height: 320)
      isReleasedWhenClosed = false
      isRestorable = false
      setAccessibilityIdentifier("newtab-session-picker")
      initialFirstResponder = search
      search.delegate = self
      search.sendsSearchStringImmediately = true
      search.setAccessibilityIdentifier("newtab-session-search")
      done.target = self
      done.action = #selector(finish)
      done.bezelStyle = .push
      newSession.target = self
      newSession.action = #selector(createSession)
      newSession.bezelStyle = .push
      newSession.imagePosition = .imageLeading
      newSession.image = NSImage(
        systemSymbolName: "square.and.pencil", accessibilityDescription: nil)
      heading.font = .preferredFont(forTextStyle: .title2)
      heading.setAccessibilityRole(.init(rawValue: "AXHeading"))
      heading.cell?.setAccessibilityRole(.init(rawValue: "AXHeading"))
      browser.font = .preferredFont(forTextStyle: .headline)
      instruction.font = .preferredFont(forTextStyle: .callout)
      instruction.textColor = .secondaryLabelColor
      makeContent()
    }

    private func makeContent() {
      let header = NSStackView(views: [heading, NSView(), done])
      let line = NSBox()
      line.boxType = .separator
      let icon = NSImageView()
      icon.image = NSImage(
        systemSymbolName: TabKind.remoteBrowser.systemImage, accessibilityDescription: nil)
      icon.setAccessibilityElement(false)
      let browserHeading = NSStackView(views: [icon, browser])
      let column = NSStackView(views: [
        header, newSession, line, browserHeading, instruction, search, choices,
      ])
      column.orientation = .vertical
      column.alignment = .leading
      column.spacing = 12
      column.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
      contentView = column
      for fullWidth in [header, line, instruction, search, choices] as [NSView] {
        fullWidth.widthAnchor.constraint(equalTo: column.widthAnchor, constant: -32).isActive = true
      }
      choices.setContentHuggingPriority(.defaultLow, for: .vertical)
    }

    func show(
      _ options: [SessionlessTabOption], issue: RemoteBrowserLaunchIssue?, locale: Locale,
      newSession: @escaping () -> Void, choose: @escaping (String) -> Void
    ) {
      create = newSession
      let name = String(localized: "New Tab", locale: locale)
      title = name
      heading.stringValue = name
      done.title = String(localized: "Done", locale: locale)
      self.newSession.title = String(localized: "New Session", locale: locale)
      browser.stringValue = String(localized: "Remote Browser", locale: locale)
      instruction.stringValue =
        issue?.detail
        ?? String(
          localized: "Choose the session whose host will stream the browser.", locale: locale)
      search.placeholderString = String(localized: "Find a session", locale: locale)
      search.setAccessibilityLabel(search.placeholderString)
      choices.show(options, enabled: issue != .missingConnector, locale: locale) { [weak self] id in
        self?.dismiss { choose(id) }
      }
    }

    func controlTextDidChange(_ note: Notification) { choices.filter(search.stringValue) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool
    {
      switch command {
      case #selector(NSResponder.moveDown(_:)): choices.move(1)
      case #selector(NSResponder.moveUp(_:)): choices.move(-1)
      case #selector(NSResponder.insertNewline(_:)): choices.activateSelection()
      case #selector(NSResponder.cancelOperation(_:)): cancelOperation(nil)
      default: return false
      }
      return true
    }

    @objc private func createSession() { dismiss(create) }
    @objc private func finish() { dismiss(nil) }
    override func cancelOperation(_ sender: Any?) { dismiss(nil) }
  }
#endif

// MARK: - Sessionless Tab List

#if os(macOS)
  final class SessionlessTabList: NativeLayoutView {
    var table: NSTableView { list.tableView }
    private let list = NativeListView<Int, String>(style: .plain, rowHeight: .fixed(42))
    private let empty = CenteredEmptyLabel()
    private var options: [SessionlessTabOption] = []
    private var filtered: [SessionlessTabOption] = []
    private var filteredByID: [String: SessionlessTabOption] = [:]
    private var query = ""
    private var active = true
    private var locale: Locale?
    private var choose: ((String) -> Void)?

    override init(frame: CGRect) {
      super.init(frame: frame)
      list.intercellSpacing = CGSize(width: 0, height: 2)
      list.selectionMode = .single(allowsEmpty: true)
      list.activatesOnReturn = true
      list.activatesOnSpace = true
      list.emptyView = empty
      list.makeRow = { [weak self] _ in
        let button = SessionlessTabButton()
        button.choose = { [weak self] id in self?.activate(id) }
        return button
      }
      list.configureRow = { [weak self] view, id, state in
        guard let self, let option = self.filteredByID[id],
          let button = view as? SessionlessTabButton
        else { return }
        button.show(option, enabled: state.isEnabled, locale: self.locale ?? .current)
      }
      list.onActivate = { [weak self] id, _ in self?.activate(id) }
      addSubview(list)
    }

    override var intrinsicContentSize: CGSize {
      NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    func show(
      _ options: [SessionlessTabOption], enabled: Bool, locale: Locale,
      choose: @escaping (String) -> Void
    ) {
      self.choose = choose
      guard self.options != options || active != enabled || self.locale != locale else { return }
      self.options = options
      active = enabled
      self.locale = locale
      list.isEnabled = enabled
      list.tableView.setAccessibilityLabel(String(localized: "Sessions", locale: locale))
      refresh()
    }

    func filter(_ value: String) {
      guard query != value else { return }
      query = value
      refresh()
    }

    private func refresh() {
      filtered = query.isEmpty ? options : options.filter { $0.matches(query) }
      filteredByID = Dictionary(
        filtered.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
      let kept = list.selection.filter { filteredByID[$0] != nil }
      empty.label.stringValue =
        query.isEmpty
        ? String(
          localized: "Open or create a session to use its remote browser.",
          locale: locale ?? .current)
        : String(localized: "No matching sessions.", locale: locale ?? .current)
      empty.requestLayout()
      list.apply(rows: filtered.map(\.id))
      list.setSelection(kept)
      if kept.isEmpty, let first = filtered.first {
        list.reveal(first.id, position: .nearest)
      }
    }

    func move(_ delta: Int) {
      guard active, !filtered.isEmpty else { return }
      _ = list.moveSelection(by: list.selection.isEmpty ? 1 : delta)
    }

    func activateSelection() {
      let target =
        filtered.first(where: { list.selection.contains($0.id) })?.id ?? filtered.first?.id
      guard let target else { return }
      activate(target)
    }

    private func activate(_ id: String) {
      guard active, filteredByID[id] != nil else { return }
      choose?(id)
    }
  }

  private final class CenteredEmptyLabel: NativeLayoutView {
    let label = NSTextField(wrappingLabelWithString: "")

    override init(frame: CGRect) {
      super.init(frame: frame)
      label.alignment = .center
      label.textColor = .secondaryLabelColor
      addSubview(label)
    }

    override func arrange(in rect: CGRect) {
      let size = label.contentSizeThatFits(width: rect.width)
      let y = max(0, floor((rect.height - size.height) / 2))
      label.place(x: 0, y: y, width: rect.width, height: size.height)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }

  private final class SessionlessTabButton: MacActionButton {
    private let name = NSTextField(labelWithString: "")
    private let path = NSTextField(labelWithString: "")
    private var sessionID = ""
    var choose: ((String) -> Void)?

    override init(frame: CGRect) {
      super.init(frame: frame)
      title = ""
      isBordered = false
      target = self
      action = #selector(openSession)
      name.font = .preferredFont(forTextStyle: .body)
      path.font = .preferredFont(forTextStyle: .caption1)
      for label in [name, path] {
        label.maximumNumberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        label.setAccessibilityElement(false)
        addSubview(label)
      }
      setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override var isFlipped: Bool { true }

    override func layout() {
      super.layout()
      let width = max(0, bounds.width - 12)
      let titleHeight = name.intrinsicContentSize.height
      name.frame = CGRect(x: 6, y: 4, width: width, height: titleHeight)
      path.frame = CGRect(
        x: 6, y: 6 + titleHeight, width: width, height: path.intrinsicContentSize.height)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    func show(_ option: SessionlessTabOption, enabled: Bool, locale: Locale) {
      sessionID = option.id
      isEnabled = enabled
      name.stringValue =
        option.title.isEmpty ? String(localized: "Untitled session", locale: locale) : option.title
      path.stringValue = option.workspace.isEmpty ? option.id : option.workspace
      name.textColor = enabled ? .labelColor : .disabledControlTextColor
      path.textColor = enabled ? .secondaryLabelColor : .disabledControlTextColor
      let id = "newtab-remote-session/" + option.id
      let label = name.stringValue + ", " + path.stringValue
      setAccessibilityIdentifier(id)
      cell?.setAccessibilityIdentifier(id)
      setAccessibilityLabel(label)
      cell?.setAccessibilityLabel(label)
    }

    @objc private func openSession() { if isEnabled { choose?(sessionID) } }
  }
#endif
