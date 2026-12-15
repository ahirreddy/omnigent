import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The search field remains mounted as filtering replaces the board's columns.
final class ProjectBoardHeader: NativeLayoutView {
  private let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
  private let icon = NativeSlot(frame: .zero)
  private let title = contentLabel("", font: NativeViewContext().font(.headline), lines: 1)
  private let settings = ContentAction(
    "Project settings", symbol: "slider.horizontal.3",
    iconOnly: true, in: .init()
  ) {}
  private let actionsButton = ContentAction(
    "Project actions", symbol: "ellipsis.circle",
    iconOnly: true, in: .init()
  ) {}
  private let search = BoardSearch(frame: .zero)
  private let create = ContentAction("New Session", symbol: "plus.bubble", in: .init()) {}
  private weak var board: ProjectBoardPane?

  override init(frame frameRect: CGRect) {
    super.init(frame: frameRect)
    addSubview(row)
    row.append(icon)
    row.append(title, share: 1)
    row.append(settings)
    row.append(actionsButton)
    row.append(search, share: 1)
    row.append(create)
    settings.identify("project-board-settings")
    actionsButton.identify("project-board-actions")
    create.identify("project-board-new-session")
    #if os(macOS)
      create.isBordered = true
      create.bezelStyle = .push
      title.setAccessibilityRole(.init(rawValue: "AXHeading"))
      actionsButton.invoke = { [weak self] in self?.showMenu() }
    #else
      title.accessibilityTraits.insert(.header)
      actionsButton.showsMenuAsPrimaryAction = true
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(_ board: ProjectBoardPane) {
    self.board = board
    let context = board.context
    let project = board.state.project
    let actions = board.model.projectActions
    title.font = context.font(.headline)
    title.setContent(project.name)
    if let emoji = project.icon {
      icon.content = contentLabel(emoji, font: context.font(.title2))
    } else {
      icon.content = contentIcon("folder.fill", size: 20, color: context.controlAccent)
    }
    settings.isHidden = board.isPaged || actions.openProjectSettings == nil
    settings.invoke = { actions.openProjectSettings?(project) }
    create.isHidden = board.actions.toggleComposer == nil
    create.invoke = board.actions.toggleComposer ?? {}
    create.explain(
      board.state.isComposerShown ? "Hide the composer" : "Start a session in this project")
    let label = "Project actions for \(project.name)"
    let value = board.state.isComposerShown ? "Shown" : "Hidden"
    for button in [settings, create, actionsButton] { button.isEnabled = context.isEnabled }
    #if os(macOS)
      actionsButton.setAccessibilityLabel(label)
      create.setAccessibilityValue(value)
      create.bezelColor = context.controlAccent
    #else
      actionsButton.accessibilityLabel = label
      create.accessibilityValue = value
      var config = UIButton.Configuration.filled()
      config.image = UIImage(systemName: "plus.bubble")
      config.imagePadding = 6
      config.title = board.isPaged ? nil : "New Session"
      create.configuration = config
      create.tintColor = context.controlAccent
      showMenu()
    #endif
    if !board.isPaged, let filter = board.actions.setFilter {
      let text = NativeValue(get: { [value = board.state.filter] in value }, set: filter)
      let field = SearchField("Filter sessions", text: text, identifier: "project-board-filter")
      search.mount(field, in: context)
    } else {
      search.content = nil
    }
    search.isHidden = search.content == nil
    row.invalidateMeasurement()
  }

  private func showMenu() {
    guard let board else { return }
    var actions = board.model.projectActions
    actions.newSessionInProject = nil
    actions.setGroupSort = nil
    actions.reorderProjects = nil
    if !board.isPaged { actions.openProjectSettings = nil }
    let project = board.state.project
    let model = ProjectMenu(
      project: project, projects: [], sort: .recent, actions: actions,
      rename: { [weak board] in board?.rename() },
      confirmDelete: { [weak board] in board?.delete() })
    #if os(macOS)
      model.nativeMenu(in: board.context).popUp(
        positioning: nil,
        at: CGPoint(x: 0, y: actionsButton.bounds.maxY), in: actionsButton)
    #else
      actionsButton.menu = model.nativeMenu(in: board.context) { [weak board] in
        board?.state.project.id == project.id
      }
    #endif
  }

  private var insets: ContentInsets {
    .init(horizontal: Theme.Spacing.large, vertical: Theme.Spacing.medium)
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? 720
    let height = max(30, row.contentSizeThatFits(width: width - insets.horizontal).height)
    return CGSize(width: width, height: height + insets.vertical)
  }

  override func arrange(in rect: CGRect) {
    let area = insets.inset(rect, rtl: isLayoutRightToLeft)
    row.place(in: area)
  }
}

private final class BoardSearch: NativeSlot {
  override func arrange(in rect: CGRect) {
    let edge: CGRectEdge = isLayoutRightToLeft ? .minXEdge : .maxXEdge
    content?.place(in: rect.divided(atDistance: min(240, rect.width), from: edge).slice)
  }
}

final class ProjectBoardQuickView: NativeLayoutView {
  static let widthKey = "omnigent:project-session-panel-width"
  static let minimum: CGFloat = 360
  var resize: (CGFloat) -> Void = { _ in }
  let content = NativeSlot(frame: .zero)
  private let title = contentLabel("", font: NativeViewContext().font(.headline), lines: 1)
  private let open = ContentAction(
    "Open full session", symbol: "arrow.up.left.and.arrow.down.right",
    iconOnly: true, in: .init()
  ) {}
  private let close = ContentAction("Close", symbol: "xmark", iconOnly: true, in: .init()) {}
  private let main = NativeStack()
  private let grip = NativeLayoutView(frame: .zero)
  private let divider = contentDivider(vertical: true)
  #if os(macOS)
    private typealias Pan = NSPanGestureRecognizer
  #else
    private typealias Pan = UIPanGestureRecognizer
  #endif

  override init(frame frameRect: CGRect) {
    super.init(frame: frameRect)
    let header = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(horizontal: Theme.Spacing.medium, vertical: 0))
    header.append(title, share: 1)
    header.append(open)
    header.append(close)
    main.append(header, fixed: 40)
    main.append(contentDivider())
    main.append(content, share: 1)
    addSubview(main)
    addSubview(divider)
    addSubview(grip)
    grip.addGestureRecognizer(Pan(target: self, action: #selector(panned(_:))))
    identify("project-board-quick-view")
    open.identify("project-board-quick-view-open")
    close.identify("project-board-quick-view-close")
    #if os(macOS)
      setAccessibilityRole(.group)
      setAccessibilityLabel("Session quick view")
    #else
      accessibilityLabel = "Session quick view"
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(_ id: String, board: ProjectBoardPane) {
    show(
      title: board.state.card(id)?.session.title ?? "Session", in: board.context,
      open: { [weak board] in board?.actions.open(id) },
      close: { [weak board] in board?.actions.quickView?(nil) })
  }

  func show(
    title: String, in context: NativeViewContext, open: @escaping @MainActor () -> Void,
    close: @escaping @MainActor () -> Void
  ) {
    self.title.setContent(title)
    self.title.font = context.font(.headline)
    self.open.invoke = open
    self.close.invoke = close
    main.backdrop = ThemeBackdrop(.canvas, in: context)
  }

  override func arrange(in rect: CGRect) {
    main.place(in: rect)
    let start: CGRectEdge = isLayoutRightToLeft ? .maxXEdge : .minXEdge
    divider.place(in: rect.divided(atDistance: 1, from: start).slice)
    grip.place(in: rect.divided(atDistance: 8, from: start).slice)
  }

  #if os(macOS)
    override func resetCursorRects() {
      addCursorRect(grip.frame, cursor: .resizeLeftRight)
    }
  #endif

  @objc private func panned(_ pan: Pan) {
    guard let parent = contentParent else { return }
    resize(pan.translation(in: parent).x)
    pan.setTranslation(.zero, in: parent)
  }
}
