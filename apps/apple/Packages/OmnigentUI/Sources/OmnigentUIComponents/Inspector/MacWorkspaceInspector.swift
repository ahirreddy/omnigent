#if os(macOS)
  import AppKit
  import OmnigentPlatform

  struct MacInspectorSplit: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = InspectorSplitController
    let content: NSView

    func makeControl(context: Context) -> InspectorSplitController {
      let controller = InspectorSplitController()
      controller.install(content)
      return controller
    }

    func refresh(_ control: InspectorSplitController, context: Context) {
      control.main.content = content
    }
  }

  /// Hidden conversations keep the viewport used for their latest text layout.
  final class ConversationColumn: NativeSlot {
    // The split controller sets the column width, independently of its last viewport.
    override var intrinsicContentSize: NSSize {
      NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    var hiddenTab = false {
      didSet { if oldValue != hiddenTab { requestLayout() } }
    }

    override func arrange(in rect: CGRect) {
      if !hiddenTab || content?.frame.isEmpty != false { super.arrange(in: rect) }
    }
  }

  final class InspectorSplitController: NSSplitViewController {
    let main = ConversationColumn(frame: .zero)
    let inspector = NativeLayoutView(frame: .zero)
    let sizing = InspectorWindowSize.Probe()
    private let relay = InspectorColumnRelay()
    private var collapse: NSKeyValueObservation?
    private var defaults: NativeDefaultsObservation?
    private var initialWidth = true
    private var enabled = false
    private var width: CGFloat = 360
    private var column: NSSplitViewItem { splitViewItems[1] }

    func install(_ content: NSView) {
      splitView.isVertical = true
      splitView.dividerStyle = .thin
      let primary = NSViewController()
      primary.view = main
      main.content = content
      let mainItem = NSSplitViewItem(viewController: primary)
      mainItem.minimumThickness = 1
      addSplitViewItem(mainItem)
      let secondary = NSViewController()
      secondary.view = inspector
      let item = NSSplitViewItem(inspectorWithViewController: secondary)
      item.minimumThickness = 260
      item.maximumThickness = 600
      item.canCollapse = true
      // The workspace owns window growth. This nested split stays inside the chat column.
      item.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
      item.holdingPriority = .defaultHigh
      addSplitViewItem(item)
      inspector.sizeDidChange = { [weak self] in self?.updateWidth() }
      collapse = item.observe(\.isCollapsed, options: [.new]) { [weak self] _, change in
        guard let collapsed = change.newValue else { return }
        MainActor.assumeIsolated { self?.relay.report(!collapsed) }
      }
      readPreference()
      defaults = NativeDefaultsObservation(.standard) { [weak self] in
        self?.readPreference()
      }
    }

    private func readPreference() {
      let next = UserDefaults.standard.bool(forKey: InterfacePreferences.widenWindowForInspectorKey)
      guard enabled != next else { return }
      enabled = next
      updateWidth()
    }

    func setColumn(_ model: WorkspaceInspectorPresentation, visible: Bool) {
      let presented = model.isPresented
      relay.hand(NativeValue(get: { visible }, set: { presented.value = $0 }))
      let next = !relay.isPresented
      if column.isCollapsed != next { column.isCollapsed = next }
      relay.report(!column.isCollapsed)
      updateWidth()
    }

    func updateWidth() {
      let presented = !column.isCollapsed
      if presented && splitView.bounds.width > 360 && initialWidth {
        initialWidth = false
        splitView.setPosition(splitView.bounds.width - 360, ofDividerAt: 0)
      }
      if presented && inspector.frame.width >= 260 { width = inspector.frame.width }
      sizing.update(InspectorWindowSize(isPresented: presented, width: width, enabled: enabled))
    }
  }
#endif
