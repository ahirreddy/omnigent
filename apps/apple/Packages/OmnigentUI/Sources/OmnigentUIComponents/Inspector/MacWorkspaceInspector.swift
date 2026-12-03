#if os(macOS)
  import AppKit
  import OmnigentWorkspaceUI
  import SwiftUI

  struct MacWorkspaceInspector<Panel: View>: View {
    let session: String
    let selection: InspectorTab?
    let retainsFiles: Bool
    let commands: InspectorTrailingControls
    let sections: [InspectorMenuSection]
    let isMaximized: Bool
    let heading: String?
    var search: ContentSearchPanel?
    let panel: Panel

    var body: some View { InspectorEnvironmentBridge(model: self) }
  }

  @MainActor @Observable private final class InspectorEnvironment {
    var values = EnvironmentValues()
    @ObservationIgnored var initialized = false
  }

  private struct InspectorEnvironmentBridge<Panel: View>: View {
    let model: MacWorkspaceInspector<Panel>
    @State private var inherited = InspectorEnvironment()

    var body: some View {
      InspectorPanelRepresentable(model: model, inherited: inherited)
        .background {
          InspectorEnvironmentReader(inherited: inherited).equatable().frame(width: 0, height: 0)
            .accessibilityHidden(true)
        }
    }
  }

  // The retained slot inherits arbitrary environment keys independently of header updates.
  private struct InspectorEnvironmentReader: NSViewRepresentable, Equatable {
    let inherited: InspectorEnvironment
    @Environment(\.self) private var values
    init(inherited: InspectorEnvironment) { self.inherited = inherited }
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.inherited === rhs.inherited }
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) {
      inherited.values = values
      inherited.initialized = true
    }
  }

  private struct InspectorPanelRepresentable<Panel: View>: NSViewRepresentable {
    let model: MacWorkspaceInspector<Panel>
    let inherited: InspectorEnvironment
    func makeNSView(context: Context) -> MacInspectorPanelView<Panel> { MacInspectorPanelView() }
    func updateNSView(_ view: MacInspectorPanelView<Panel>, context: Context) {
      if !inherited.initialized {
        inherited.values = context.environment
        inherited.initialized = true
      }
      view.show(model, environment: context.environment, inherited: inherited)
    }
    func sizeThatFits(
      _ proposal: ProposedViewSize, nsView: MacInspectorPanelView<Panel>, context: Context
    ) -> CGSize? {
      proposal.replacingUnspecifiedDimensions(by: .zero)
    }
  }

  @MainActor @Observable private final class PanelPayload<Panel: View> {
    var panel: Panel
    init(_ panel: Panel) { self.panel = panel }
  }
  private struct PanelContents<Panel: View>: View {
    let payload: PanelPayload<Panel>
    var body: some View { payload.panel }
  }
  private struct InspectorSlotContent<Panel: View>: View {
    let payload: PanelPayload<Panel>
    let inherited: InspectorEnvironment
    var body: some View {
      let values = inherited.values
      PanelContents(payload: payload).transformEnvironment(\.self) { $0 = values }
    }
  }

  final class MacInspectorPanelView<Panel: View>: NSView {
    private typealias PanelContentHost = NSHostingView<InspectorSlotContent<Panel>>
    private let header = MacWorkspaceInspectorHeader()
    private var session: String?
    private var files: PanelContentHost?
    private var current: PanelContentHost?
    private var active: NSView?
    private var surface = NSColor.windowBackgroundColor

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
      super.init(frame: frame)
      addSubview(header)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    fileprivate func show(
      _ model: MacWorkspaceInspector<Panel>, environment: EnvironmentValues,
      inherited: InspectorEnvironment
    ) {
      if session != model.session {
        if active is MacContentSearchView {
          active?.removeFromSuperview()
          active = nil
        }
        discard(&current)
        discard(&files)
        session = model.session
      }
      if !model.retainsFiles { discard(&files) }
      let color = NSColor(ThemeColor.surface.resolve(in: environment))
      if surface != color {
        surface = color
        needsDisplay = true
      }
      header.show(model, environment: environment)
      if let search = model.search {
        discard(&current)
        let view = active as? MacContentSearchView ?? MacContentSearchView()
        search.update(view, environment: environment)
        display(view)
        return
      }
      let showFiles = model.selection == .files && model.retainsFiles
      let next: PanelContentHost
      if showFiles {
        discard(&current)
        next = update(&files, root: model.panel, inherited: inherited)
      } else {
        next = update(&current, root: model.panel, inherited: inherited)
      }
      display(next)
    }

    private func display(_ next: NSView) {
      if active !== next {
        active?.removeFromSuperview()
        active = next
        addSubview(next)
        needsLayout = true
      }
    }

    private func update(
      _ host: inout PanelContentHost?, root: Panel, inherited: InspectorEnvironment
    ) -> PanelContentHost {
      if let host {
        host.rootView.payload.panel = root
        return host
      }
      let view = PanelContentHost(
        rootView: InspectorSlotContent(payload: PanelPayload(root), inherited: inherited))
      view.sizingOptions = []
      host = view
      return view
    }

    private func discard(_ host: inout PanelContentHost?) {
      guard let view = host else { return }
      if active === view { active = nil }
      view.removeFromSuperview()
      host = nil
    }

    override func layout() {
      super.layout()
      let height = min(bounds.height, header.intrinsicContentSize.height)
      let headerFrame = NSRect(x: 0, y: 0, width: bounds.width, height: height)
      if header.frame != headerFrame { header.frame = headerFrame }
      let body = NSRect(x: 0, y: height, width: bounds.width, height: bounds.height - height)
      if let active, active.frame != body { active.frame = body }
    }

    override func draw(_ dirtyRect: NSRect) {
      surface.setFill()
      dirtyRect.fill()
    }
  }
#endif
