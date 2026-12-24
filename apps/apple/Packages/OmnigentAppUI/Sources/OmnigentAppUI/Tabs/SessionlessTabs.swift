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

struct SessionlessNewTab: PageAdapter {
  let tabs: WindowTabs
  let isPresented: NativeValue<Bool>
  var local: Void = ()
  var identity: AnyHashable { ObjectIdentifier(tabs.session) }

  func render(in page: PageAdapterContent<Self>) {
    guard isPresented.value else {
      page.dismissSheet()
      return
    }
    let dismiss: @MainActor () -> Void = { isPresented.value = false }
    page.present(
      SessionlessNewTabPage(tabs: tabs, close: dismiss), id: identity,
      title: String(localized: "New Tab", locale: page.context.locale),
      size: CGSize(width: 460, height: 500), onDismiss: dismiss)
  }
}

struct SessionlessTabOption: Equatable, Identifiable {
  let id: String
  let title: String
  let workspace: String

  init(id: String, title: String, workspace: String) {
    self.id = id
    self.title = title
    self.workspace = workspace
  }

  init(_ session: OmnigentCoreFFI.SessionSummary) {
    self.init(id: session.id, title: session.title, workspace: session.workspace)
  }

  func matches(_ search: String) -> Bool {
    search.isEmpty || title.localizedCaseInsensitiveContains(search)
      || workspace.localizedCaseInsensitiveContains(search)
      || id.localizedCaseInsensitiveContains(search)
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

// MARK: - Sessionless Picker

struct SessionlessNewTabPage: PageContent {
  let tabs: WindowTabs
  let close: @MainActor () -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    let picker = SessionlessPicker(in: context)
    update(picker, in: context)
    return picker
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? SessionlessPicker)?.show(self, in: context)
  }
}

private final class SessionlessPicker: NativeLayoutView {
  private let heading: NativeLabel
  private let done = NativeButton("Done")
  private let newSession = NativeButton("New Session", symbol: "square.and.pencil")
  private let browser: NativeLabel
  private let instruction: NativeLabel
  private let search = NativeSearchField("", id: "newtab-session-search")
  private let list = NativeListView<Int, String>(style: .plain, rowHeight: .fixed(46))
  private let empty = CenteredEmptyLabel()
  private var options: [SessionlessTabOption] = []
  private var filtered: [SessionlessTabOption] = []
  private var filteredByID: [String: SessionlessTabOption] = [:]
  private var query = ""
  private var locale = Locale.current
  private var hasShown = false
  private var screen: SessionlessNewTabPage?

  init(in context: NativeViewContext) {
    heading = NativeLabel("", font: context.font(.title2), lines: 1)
    browser = NativeLabel("", font: context.font(.headline), lines: 1)
    instruction = NativeLabel("", font: context.font(.callout), secondary: true)
    super.init(frame: .zero)
    identify("newtab-session-picker")
    heading.isHeading = true
    done.onPress = { [weak self] in self?.screen?.close() }
    newSession.onPress = { [weak self] in
      guard let screen = self?.screen else { return }
      screen.close()
      screen.tabs.groups.show(.newSession)
    }

    search.onChange = { [weak self] in self?.filter($0) }
    search.onMoveSelection = { [weak self] down in self?.moveSelection(down ? 1 : -1) }
    search.onSubmit = { [weak self] in self?.activateSelection() }
    search.onEscape = { [weak self] in self?.screen?.close() }

    list.intercellSpacing = CGSize(width: 0, height: 2)
    list.selectionMode = .single(allowsEmpty: true)
    list.activationPolicy = .singleClick
    list.activatesOnReturn = true
    list.activatesOnSpace = true
    list.emptyView = empty
    #if os(iOS)
      list.tableView.keyboardDismissMode = .onDrag
    #endif
    list.makeRow = { _ in SessionlessRowView() }
    list.configureRow = { [weak self] view, id, state in
      guard let self, let option = self.filteredByID[id], let row = view as? SessionlessRowView
      else { return }
      row.show(option, enabled: state.isEnabled, locale: self.locale)
    }
    list.onActivate = { [weak self] id, _ in self?.activate(id) }

    let column = NativeStack(spacing: 12, insets: .init(16))
    let header = NativeStack(.horizontal, spacing: 8, alignment: .center)
    header.append(heading, share: 1)
    header.append(done)
    for view in [
      header, newSession, NativeRule(.horizontal),
      NativeStack(
        .horizontal, spacing: 6, alignment: .center,
        views: [NativeIcon(symbol: TabKind.remoteBrowser.systemImage, pointSize: 16), browser]),
      instruction, search,
    ] { column.append(view) }
    column.append(list, share: 1)
    addSubview(column)
    if AppPlatform.isMac {
      attachmentDidChange = { [weak self] attached in
        if attached { self?.search.focus() }
      }
    }
  }

  private func loc(_ key: String.LocalizationValue) -> String {
    String(localized: key, locale: locale)
  }

  func show(_ source: SessionlessNewTabPage, in context: NativeViewContext) {
    screen = source
    let issue = source.tabs.session.remoteBrowserLaunchIssue
    let localeChanged = !hasShown || locale != context.locale
    if localeChanged {
      locale = context.locale
      heading.value = loc("New Tab")
      done.setTitle(loc("Done"))
      newSession.setTitle(loc("New Session"))
      browser.value = loc("Remote Browser")
      let placeholder = loc("Find a session")
      search.placeholder = placeholder
      search.searchField.configureAccessibility(label: placeholder)
      list.tableView.configureAccessibility(label: loc("Sessions"))
    }
    let message =
      issue?.detail ?? loc("Choose the session whose host will stream the browser.")
    if instruction.value != message {
      instruction.value = message
      invalidateMeasurement()
    }
    let rows = source.tabs.sessionlessTabOptions()
    let canOpen = issue != .missingConnector
    guard !hasShown || localeChanged || rows != options || list.isEnabled != canOpen else { return }
    hasShown = true
    options = rows
    list.isEnabled = canOpen
    refreshList()
  }

  private func filter(_ value: String) {
    guard query != value else { return }
    query = value
    refreshList()
  }

  private func refreshList() {
    filtered = query.isEmpty ? options : options.filter { $0.matches(query) }
    filteredByID = Dictionary(filtered.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let kept = list.selection.filter { filteredByID[$0] != nil }
    empty.label.value =
      query.isEmpty
      ? loc("Open or create a session to use its remote browser.") : loc("No matching sessions.")
    empty.requestLayout()
    list.apply(rows: filtered.map(\.id))
    list.setSelection(kept)
    if kept.isEmpty, let first = filtered.first { list.reveal(first.id, position: .nearest) }
  }

  private func moveSelection(_ delta: Int) {
    if list.isEnabled, !filtered.isEmpty {
      _ = list.moveSelection(by: list.selection.isEmpty ? 1 : delta)
    }
  }

  private func activateSelection() {
    if let target = filtered.first(where: { list.selection.contains($0.id) })?.id
      ?? filtered.first?.id
    {
      activate(target)
    }
  }

  private func activate(_ id: String) {
    guard list.isEnabled, filteredByID[id] != nil, let screen else { return }
    screen.close()
    screen.tabs.openRemoteBrowserFromPicker(in: id)
  }
}

private final class CenteredEmptyLabel: NativeLayoutView {
  let label = NativeLabel("", font: .preferredFont(forTextStyle: .callout), secondary: true)

  override init(frame: CGRect) {
    super.init(frame: frame)
    label.align(.center)
    hitTestBehavior = .ignoreAll
    addSubview(label)
  }

  override func arrange(in rect: CGRect) {
    let size = label.contentSizeThatFits(width: rect.width)
    label.place(
      x: 0, y: max(0, floor((rect.height - size.height) / 2)), width: rect.width,
      height: size.height)
  }
}

private final class SessionlessRowView: NativeLayoutView {
  private let name = NativeLabel("", font: .preferredFont(forTextStyle: .body), lines: 1)
  private let path = NativeLabel(
    "", font: .preferredFont(forTextStyle: .caption1), secondary: true, lines: 1)

  override init(frame: CGRect) {
    super.init(frame: frame)
    for label in [name, path] {
      label.configureAccessibility(isElement: false)
      addSubview(label)
    }
    configureAccessibility(role: .button, isElement: true)
  }

  override func arrange(in rect: CGRect) {
    let width = max(0, rect.width - 12)
    let titleHeight = name.intrinsicContentSize.height
    name.place(x: 6, y: 4, width: width, height: titleHeight)
    path.place(x: 6, y: 6 + titleHeight, width: width, height: path.intrinsicContentSize.height)
  }

  func show(_ option: SessionlessTabOption, enabled: Bool, locale: Locale) {
    name.value =
      option.title.isEmpty ? String(localized: "Untitled session", locale: locale) : option.title
    path.value = option.workspace.isEmpty ? option.id : option.workspace
    setOpacity(enabled ? 1 : 0.45)
    configureAccessibility(
      id: "newtab-remote-session/" + option.id, label: "\(name.value), \(path.value)")
  }
}
