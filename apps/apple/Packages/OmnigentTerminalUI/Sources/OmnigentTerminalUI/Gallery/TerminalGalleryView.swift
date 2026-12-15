public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Every terminal surface state against fake connections, for previews, screenshots and manual
/// testing. Nothing here talks to a server.
public final class TerminalGalleryView: NativeView {
  /// A gallery page.
  public enum Page: String, CaseIterable, Identifiable, Sendable {
    /// An interactive echo shell.
    case echo
    /// A synthesized harness TUI (alternate screen, mouse, truecolor).
    case harnessTUI
    /// The recorded embedded Omnigent REPL TUI.
    case recordedTUI
    /// Connecting, reconnecting, closed, failed and read-only states.
    case states
    /// The terminal list with create, close and attach.
    case list
    /// Appearance settings.
    case settings

    /// The stable identity.
    public var id: String { rawValue }

    /// The tab title.
    public var title: String {
      switch self {
      case .echo: "Echo shell"
      case .harnessTUI: "Harness TUI"
      case .recordedTUI: "Recorded REPL"
      case .states: "States"
      case .list: "Terminals"
      case .settings: "Settings"
      }
    }
  }

  private var page: Page
  private var model: TerminalGalleryModel?
  private var content: NativeView?
  #if os(macOS)
    private let picker = NSSegmentedControl()
  #else
    private let picker = TerminalPicker()
  #endif

  /// Creates the gallery. The connections start only after attachment to a window.
  public init(initialPage: Page = .echo) {
    page = initialPage
    super.init(frame: .zero)
    addSubview(picker)
    let pages = Page.allCases
    #if os(macOS)
      picker.segmentCount = pages.count
      picker.trackingMode = .selectOne
      for (index, item) in pages.enumerated() { picker.setLabel(item.title, forSegment: index) }
      picker.selectedSegment = pages.firstIndex(of: page) ?? 0
      picker.setAccessibilityLabel("Page")
      picker.target = self
      picker.action = #selector(changePage)
    #else
      picker.accessibilityLabel = "Page"
      picker.changed = { [weak self] index in self?.select(index) }
      picker.display(pages.map(\.title), selection: pages.firstIndex(of: page) ?? 0)
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func select(_ index: Int) {
    guard Page.allCases.indices.contains(index), page != Page.allCases[index] else { return }
    page = Page.allCases[index]
    #if os(iOS)
      picker.display(Page.allCases.map(\.title), selection: index)
    #endif
    show()
  }

  private func show() {
    let current = model ?? TerminalGalleryModel()
    model = current
    content?.removeFromSuperview()
    let next: NativeView
    switch page {
    case .echo: next = gallerySurface(current.echo)
    case .harnessTUI: next = gallerySurface(current.harness)
    case .recordedTUI: next = gallerySurface(current.recorded)
    case .states: next = TerminalStatesGrid(model: current)
    case .list: next = TerminalListDemo(model: current)
    case .settings: next = TerminalSettingsView()
    }
    content = next
    addSubview(next)
    arrange()
  }

  #if os(macOS)
    public override var isFlipped: Bool { true }

    @objc private func changePage() { select(picker.selectedSegment) }

    public override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if unsafe window != nil, content == nil { show() }
    }

    public override func layout() {
      super.layout()
      arrange()
    }
  #else
    public override func didMoveToWindow() {
      super.didMoveToWindow()
      if window != nil, content == nil { show() }
    }

    public override func layoutSubviews() {
      super.layoutSubviews()
      arrange()
    }
  #endif

  private func arrange() {
    let size = picker.intrinsicContentSize
    let width = min(max(0, bounds.width - 16), size.width)
    picker.frame = CGRect(x: (bounds.width - width) / 2, y: 8, width: width, height: size.height)
    let top = picker.frame.maxY + 8
    content?.frame = CGRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top))
  }
}

private func gallerySurface(_ result: Result<TerminalSurfaceController, GhosttyError>) -> NativeView
{
  switch result {
  case .success(let controller): SessionTerminalView(controller: controller)
  case .failure(let error): TerminalUnavailableView(message: error.description)
  }
}

/// Four small terminals, one for each connection state.
private final class TerminalStatesGrid: NativeView {
  private var cells: [(TerminalText, NativeView)] = []

  init(model: TerminalGalleryModel) {
    super.init(frame: .zero)
    for (name, result) in model.states {
      let label = TerminalText.terminalLabel(name)
      label.font = .preferredFont(forTextStyle: .caption1)
      let terminal = gallerySurface(result)
      addSubview(label)
      addSubview(terminal)
      cells.append((label, terminal))
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  #if os(macOS)
    override var isFlipped: Bool { true }
    override func layout() {
      super.layout()
      arrange()
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      arrange()
    }
  #endif

  private func arrange() {
    let width = max(0, bounds.width / 2 - 12)
    let height = max(0, bounds.height / 2 - 12)
    for (index, cell) in cells.enumerated() {
      let left = 8 + CGFloat(index % 2) * (width + 8)
      let top = 8 + CGFloat(index / 2) * (height + 8)
      let labelHeight = cell.0.height(for: width)
      cell.0.frame = CGRect(x: left, y: top, width: width, height: labelHeight)
      cell.1.frame = CGRect(
        x: left, y: cell.0.frame.maxY + 4, width: width, height: max(0, height - labelHeight - 4))
    }
  }
}

private final class TerminalListDemo: NativeView {
  private let model: TerminalGalleryModel
  private let watch = NativeObservation()
  private var current: String?
  private var surface: NativeView?
  private let empty = TerminalText.terminalLabel("No terminal selected")
  private let shells = ["zsh", "bash"]
  private lazy var list = TerminalListView(
    items: model.listItems, shellChoices: shells, canEdit: true, errorMessage: nil,
    selection: NativeValue(
      get: { [model] in model.listSelection },
      set: { [model] in model.listSelection = $0 }),
    onCreate: { [model] in model.create($0) }, onClose: { [model] in model.close($0) })

  init(model: TerminalGalleryModel) {
    self.model = model
    super.init(frame: .zero)
    addSubview(list)
    addSubview(empty)
    watch.observe { [weak self] in self?.synchronize() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func synchronize() {
    list.update(items: model.listItems, shellChoices: shells, canEdit: true, errorMessage: nil)
    let next = model.listSelection
    guard current != next else { return }
    current = next
    surface?.removeFromSuperview()
    surface = nil
    empty.isHidden = next != nil
    if let next {
      let detail = gallerySurface(model.listController(for: next))
      addSubview(detail)
      surface = detail
    }
    arrange()
  }

  #if os(macOS)
    override var isFlipped: Bool { true }
    override func layout() {
      super.layout()
      arrange()
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      arrange()
    }
  #endif

  private func arrange() {
    let detail: CGRect
    if bounds.width >= 650 {
      list.frame = CGRect(x: 0, y: 0, width: 280, height: bounds.height)
      detail = CGRect(x: 280, y: 0, width: bounds.width - 280, height: bounds.height)
    } else {
      let height = min(230, bounds.height * 0.4)
      list.frame = CGRect(x: 0, y: 0, width: bounds.width, height: height)
      detail = CGRect(x: 0, y: height, width: bounds.width, height: bounds.height - height)
    }
    surface?.frame = detail
    empty.frame = detail
  }
}

#Preview("Echo shell") { TerminalGalleryView(initialPage: .echo) }
#Preview("Harness TUI") { TerminalGalleryView(initialPage: .harnessTUI) }
#Preview("States") { TerminalGalleryView(initialPage: .states) }
#Preview("Terminal list") { TerminalGalleryView(initialPage: .list) }
