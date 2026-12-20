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

  private final class SessionlessPicker: NativeLayoutView, UISearchBarDelegate,
    UITableViewDataSource, UITableViewDelegate
  {
    private let field = UISearchBar(frame: .zero)
    private let table = UITableView(frame: .zero, style: .plain)
    private let instruction = UILabel()
    private let empty = UILabel()
    private var options: [SessionlessTabOption] = []
    private var filtered: [SessionlessTabOption] = []
    private var enabled = true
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
      table.dataSource = self
      table.delegate = self
      table.register(UITableViewCell.self, forCellReuseIdentifier: "session")
      table.keyboardDismissMode = .onDrag
      table.separatorStyle = .none
      empty.textAlignment = .center
      table.backgroundView = empty
      column.append(table, share: 1)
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
      guard rows != options || enabled != canOpen || empty.text == nil else { return }
      options = rows
      enabled = canOpen
      filter(field.text ?? "")
    }

    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
      filter(searchText)
    }

    private func filter(_ query: String) {
      filtered = options.filter { $0.matches(query) }
      empty.text =
        query.isEmpty
        ? "Open or create a session to use its remote browser." : "No matching sessions."
      empty.isHidden = !filtered.isEmpty
      table.reloadData()
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
      filtered.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
      let cell = tableView.dequeueReusableCell(withIdentifier: "session", for: indexPath)
      let option = filtered[indexPath.row]
      var text = UIListContentConfiguration.subtitleCell()
      text.text = option.title.isEmpty ? "Untitled session" : option.title
      text.secondaryText = option.workspace.isEmpty ? option.id : option.workspace
      text.textProperties.numberOfLines = 1
      text.secondaryTextProperties.numberOfLines = 1
      text.secondaryTextProperties.color = .secondaryLabel
      cell.contentConfiguration = text
      cell.accessibilityIdentifier = "newtab-remote-session/" + option.id
      cell.accessibilityTraits = enabled ? .button : [.button, .notEnabled]
      cell.isUserInteractionEnabled = enabled
      return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
      tableView.deselectRow(at: indexPath, animated: false)
      guard enabled, let screen, filtered.indices.contains(indexPath.row) else { return }
      let id = filtered[indexPath.row].id
      screen.close()
      screen.tabs.openRemoteBrowserFromPicker(in: id)
    }
  }
#endif
