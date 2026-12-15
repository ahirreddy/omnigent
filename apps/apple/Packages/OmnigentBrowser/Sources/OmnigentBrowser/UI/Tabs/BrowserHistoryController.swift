#if os(macOS)
  public import AppKit
  import Observation
  import OmnigentPlatform

  @Observable private final class HistorySearch {
    var query = ""
    var selection: Set<UUID> = []
  }

  /// Search, visit selection and removal for one profile's history.
  public final class BrowserHistoryController: NSViewController {
    private var localeChange: NotificationCenter.ObservationToken?
    private let store: BrowserHistoryStore
    private let open: (URL, Bool) -> Void
    private let clearData: (() -> Void)?
    private let search = HistorySearch()
    private let changes = NativeObservation()
    private let panel = HistoryPanel()

    /// Opens a visit in this tab or a new one, and optionally offers data management.
    public init(
      store: BrowserHistoryStore, open: @escaping (URL, Bool) -> Void,
      clearData: (() -> Void)? = nil
    ) {
      self.store = store
      self.open = open
      self.clearData = clearData
      super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Keeps table selection and query through store changes.
    public override func loadView() {
      view = panel
      localeChange = NotificationCenter.default.addObserver(
        of: Locale.self, for: .currentLocaleDidChange
      ) { [weak self] _ in
        self?.refresh()
      }
      NotificationCenter.default.addObserver(
        self, selector: #selector(refresh),
        name: .NSSystemTimeZoneDidChange, object: nil)
      refresh()
    }

    @objc private func refresh() {
      changes.observe { [weak self] in self?.apply() }
    }

    private func apply() {
      let selection = NativeValue(
        get: { [search] in search.selection }, set: { [search] in search.selection = $0 })
      let query = NativeValue(
        get: { [search] in search.query }, set: { [search] in search.query = $0 })
      let list = MacBrowserHistoryList(
        visits: store.visits(matching: search.query), selection: selection,
        open: { [weak panel, open] url, newTab in
          open(url, newTab)
          if !newTab, let panel { BrowserSheets.dismiss(from: panel) }
        }, remove: { [store] in store.remove(visitIDs: [$0]) })
      let clear = clearData.map { action in
        { [weak panel] in if let panel { BrowserSheets.dismiss(from: panel, completion: action) } }
      }
      let sheet = MacBrowserHistorySheet(
        list: list, query: query, error: store.lastError?.localizedDescription,
        removeSelected: { [store, search] ids in
          store.remove(visitIDs: ids)
          search.selection = []
        }, clearData: clear,
        done: { [weak panel] in if let panel { BrowserSheets.dismiss(from: panel) } })
      panel.update(sheet, environment: NativeViewContext())
    }
  }
#endif
