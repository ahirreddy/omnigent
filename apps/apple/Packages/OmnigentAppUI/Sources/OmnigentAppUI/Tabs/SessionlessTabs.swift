import CoreGraphics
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
    (self.id, self.title, self.workspace) = (id, title, workspace)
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
    }.sortedNewestFirst.map(SessionlessTabOption.init)
  }
}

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

private final class SessionlessPicker: NativeSlot {
  private let heading: NativeLabel
  private let done = NativeButton("Done")
  private let newSession = NativeButton("New Session", symbol: "square.and.pencil")
  private let browser: NativeLabel
  private let instruction: NativeLabel
  private let search = NativeSearchField("", id: "newtab-session-search")
  private let list = NativeListView<Int, String>(style: .plain, rowHeight: .fixed(46))
  private let empty: CenteredEmptyLabel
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
    empty = CenteredEmptyLabel(font: context.font(.callout))
    let (titleFont, pathFont) = (context.font(.body), context.font(.caption1))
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
    (list.selectionMode, list.activationPolicy) = (.single(allowsEmpty: true), .singleClick)
    (list.activatesOnReturn, list.activatesOnSpace, list.emptyView) = (true, true, empty)
    list.dismissKeyboardOnDrag()
    list.makeRow = { _ in SessionlessRowView(titleFont: titleFont, pathFont: pathFont) }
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
    content = column
    if AppPlatform.isMac {
      attachmentDidChange = { [weak self] attached in if attached { self?.search.focus() } }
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
    let message = issue?.detail ?? loc("Choose the session whose host will stream the browser.")
    if instruction.value != message {
      instruction.value = message
      invalidateMeasurement()
    }
    let (rows, canOpen) = (source.tabs.sessionlessTabOptions(), issue != .missingConnector)
    guard !hasShown || localeChanged || rows != options || list.isEnabled != canOpen else { return }
    (hasShown, options, list.isEnabled) = (true, rows, canOpen)
    refreshList()
  }
  private func filter(_ value: String) {
    guard query != value else { return }
    query = value
    refreshList()
  }
  private func refreshList() {
    filtered = query.isEmpty ? options : options.filter { $0.matches(query) }
    filteredByID = filtered.keyed(by: \.id)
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

private final class CenteredEmptyLabel: NativeSlot {
  let label: NativeLabel
  init(font: NativeFont) {
    label = NativeLabel("", font: font, secondary: true)
    super.init(frame: .zero)
    label.align(.center)
    hitTestBehavior = .ignoreAll
    let stack = NativeStack()
    stack.appendSpace()
    stack.append(label)
    stack.appendSpace()
    content = stack
  }
}

private final class SessionlessRowView: NativeSlot {
  private let name: NativeLabel
  private let path: NativeLabel
  init(titleFont: NativeFont, pathFont: NativeFont) {
    name = NativeLabel("", font: titleFont, lines: 1)
    path = NativeLabel("", font: pathFont, secondary: true, lines: 1)
    super.init(frame: .zero)
    for label in [name, path] { label.configureAccessibility(isElement: false) }
    content = NativeStack(
      spacing: 2, insets: ContentInsets(horizontal: 6, vertical: 4), views: [name, path])
    configureAccessibility(role: .button, isElement: true)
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
