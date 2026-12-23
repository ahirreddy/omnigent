import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Owns the panel and leaves the conversation mounted through changes to its presentation.
struct WorkspaceInspectorPresentation {
  let state: ConversationViewState
  let actions: ConversationActions
  let slots: WorkspaceSlots
  let isPresented: NativeValue<Bool>
  let tab: NativeValue<InspectorTab>
  var hasSession = true
  var holdsTabSize = true
  var preferredWidth: NativeValue<CGFloat?>?

  func makeView(content: NativeView, in context: NativeViewContext = .init()) -> NativeView {
    InspectorChrome(content: content, model: self, in: context)
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? InspectorChrome)?.show(self, in: context)
  }

  var shortcuts: [(InspectorTab, AppShortcut)] {
    let tabs = InspectorTab.shown(slots)
    var items = tabs.enumerated().map { ($0.element, AppShortcuts.rightPanelTab($0.offset)) }
    if tabs.contains(.search) { items.append((.search, AppShortcuts.searchWorkspace)) }
    return items
  }

  func select(_ panel: InspectorTab) {
    tab.value = panel
    slots.visibleDocuments?.showPanel()
    isPresented.value = true
  }
}

enum PanelColumnLayout {
  static let panelWidth: ClosedRange<CGFloat> = 260...360
  static let panelShare: CGFloat = 0.45

  static func panelWidth(in width: CGFloat) -> CGFloat {
    min(panelWidth.upperBound, max(panelWidth.lowerBound, (width * panelShare).rounded(.down)))
  }

  static func frames(in bounds: CGRect, presented: Bool, rtl: Bool) -> (
    content: CGRect, panel: CGRect
  ) {
    let width = presented ? min(bounds.width, panelWidth(in: bounds.width)) : 0
    let split = bounds.divided(atDistance: width, from: rtl ? .minXEdge : .maxXEdge)
    return (split.remainder, split.slice)
  }
}

final class InspectorChrome: NativeLayoutView {
  private let observation = NativeObservation()
  private(set) var model: WorkspaceInspectorPresentation
  private(set) var context: NativeViewContext
  private var maximized = false
  private(set) var panel: NativeView?
  private var session: String?
  #if os(macOS)
    let split: BoundControl<MacInspectorSplit>
    private let escape = FullScreenEscapeWatcher.WatcherView()
  #else
    let conversation: UIView
    let divider = contentDivider(vertical: true)
    var sheet: InspectorSheet?
    private var compact: Bool { traitCollection.horizontalSizeClass == .compact }
  #endif

  init(content: NativeView, model: WorkspaceInspectorPresentation, in context: NativeViewContext) {
    self.model = model
    self.context = context
    #if os(macOS)
      split = MacInspectorSplit(content: content).makeView(in: context)
    #else
      conversation = content
    #endif
    super.init(frame: .zero)
    #if os(macOS)
      addSubview(split)
      addSubview(split.control.sizing)
      addSubview(escape)
      escape.exit = { [weak self] in self?.maximize(false) }
      attachmentDidChange = { [weak self] attached in
        if !attached { self?.split.control.stopSlide() }
      }
    #else
      addSubview(conversation)
      addSubview(divider)
      registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (view: Self, _) in
        view.refresh()
      }
      attachmentDidChange = { [weak self] _ in self?.refresh() }
    #endif
    show(model, in: context)
  }

  var handlesShortcuts: Bool {
    context.isActiveTabPane && !context.isTabContentHidden && model.hasSession
  }

  func show(_ source: WorkspaceInspectorPresentation, in context: NativeViewContext) {
    model = source
    self.context = context
    observation.bind { [weak self] in
      guard let self else { return false }
      return self.model.isPresented.value && !self.context.isTabContentHidden
    } update: { [weak self] _ in
      self?.refresh()
    }
  }

  private func maximize(_ value: Bool) {
    guard maximized != value else { return }
    maximized = value
    refresh()
  }

  private func refresh() {
    let presented = model.isPresented.value && !context.isTabContentHidden
    if !presented || session != model.state.header.id { maximized = false }
    #if os(macOS)
      let controller = split.control
      controller.main.hiddenTab = model.holdsTabSize && context.isTabContentHidden
      controller.setColumn(
        in: self, visible: presented && !maximized,
        allowsSlide: model.hasSession && !context.isTabContentHidden && !maximized)
      if !presented, let panel, unsafe panel.superview != nil {
        (panel as? InspectorPanelView)?.suspend()
        if controller.outgoingPanel !== panel { panel.removeFromSuperview() }
      }
      let discard = !presented && (!model.hasSession || context.isTabContentHidden)
    #else
      let discard = !presented
    #endif
    if discard || session != model.state.header.id {
      panel?.removeFromSuperview()
      panel = nil
      session = model.state.header.id
    }
    #if os(macOS)
      escape.isActive =
        maximized && handlesShortcuts && model.slots.visibleDocuments?.selected != nil
      if presented {
        let view = updatePanel(in: context)
        let parent: NativeView = maximized ? self : controller.inspector
        if unsafe view.superview !== parent {
          parent.addSubview(view)
          // Reopening or switching sessions can replace the panel without resizing its column.
          parent.needsLayout = true
        }
      }
    #else
      updatePresentation(presented: presented, compact: compact && !maximized)
    #endif
    requestLayout()
  }

  func updatePanel(in context: NativeViewContext) -> NativeView {
    let setting = NativeValue(
      get: { [weak self] in self?.maximized ?? false },
      set: { [weak self] in self?.maximize($0) })
    let source = WorkspaceInspector(
      state: model.state, actions: model.actions, slots: model.slots, tab: model.tab,
      maximized: setting)
    if let panel {
      source.update(panel, in: context)
      return panel
    }
    let view = source.makeView(in: context)
    panel = view
    return view
  }

  override func arrange(in rect: CGRect) {
    #if os(macOS)
      split.place(in: rect)
      if maximized { panel?.place(in: rect) }
    #else
      let inline = panel != nil && !compact && !maximized
      let frames = PanelColumnLayout.frames(in: rect, presented: inline, rtl: context.isRightToLeft)
      conversation.place(in: frames.content)
      if maximized { panel?.place(in: rect) }
      divider.isHidden = !inline
      if inline {
        let split = frames.panel.divided(
          atDistance: 1, from: context.isRightToLeft ? .maxXEdge : .minXEdge)
        divider.place(in: split.slice)
        panel?.place(in: split.remainder)
      }
    #endif
  }

  #if os(macOS)
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      if handlesShortcuts {
        let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if let panel = model.shortcuts.first(where: {
          $0.1.modifiers == flags && $0.1.key.input == key
        }) {
          model.select(panel.0)
          return true
        }
      }
      return super.performKeyEquivalent(with: event)
    }
  #else
    override var keyCommands: [UIKeyCommand] {
      guard handlesShortcuts else { return super.keyCommands ?? [] }
      return model.shortcuts.map { panel, shortcut in
        shortcut.command(panel.title, action: #selector(showPanel(_:)))
      }
    }

    @objc private func showPanel(_ command: UIKeyCommand) {
      guard handlesShortcuts,
        let panel = model.shortcuts.first(where: {
          $0.1.key.input == command.input && $0.1.modifiers == command.modifierFlags
        })
      else { return }
      model.select(panel.0)
    }
  #endif
}
