import OmnigentPlatform
import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A split's header follows pane changes independently of its retained tab page.
struct WorkspacePane: PageContent {
  let tab: AppTab
  let store: TabStore?
  let session: ServerSession
  let browser: (any BrowserTabHosting)?
  var updateContent: @MainActor (NativeView, NativeViewContext) -> Void = { _, _ in }
  let content: @MainActor (NativeViewContext) -> NativeView

  func makeView(in context: NativeViewContext) -> NativeView {
    PaneSurface(self, in: context)
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? PaneSurface)?.apply(self, in: context)
  }

  fileprivate func header() -> PaneHeaderControls? {
    guard let store, let number = store.splitLayout?.paneNumbers[tab.id] else { return nil }
    let numbers: SideChatNumbers? =
      if case .sideChatSession = tab.content { SideChatNumbers(store.tabs) } else { nil }
    let item = TabAdapter.item(tab, session: session, browser: browser, sideChats: numbers)
    let state = PaneHeaderState(
      id: tab.id, number: number, title: item.displayTitle, symbol: item.kind.systemImage,
      focused: store.selectedID == tab.id, canClose: store.canClose(tab.id))
    return PaneHeaderControls(state: state, store: store) { [session, browser] candidate, numbers in
      TabAdapter.item(candidate, session: session, browser: browser, sideChats: numbers)
    }
  }
}

private final class PaneSurface: NativeLayoutView {
  private let observation = NativeObservation()
  private var pane: WorkspacePane
  private var context: NativeViewContext
  private var body: NativeView
  #if os(macOS)
    private var header: MacPaneHeaderBar?
  #else
    private var header: PaneHeaderBar?
  #endif

  init(_ pane: WorkspacePane, in context: NativeViewContext) {
    self.pane = pane
    self.context = context
    body = pane.content(context).countsRenders("tab")
    super.init(frame: .zero)
    addSubview(body)
    registerPreview()
    #if os(iOS)
      registerForTraitChanges([
        UITraitHorizontalSizeClass.self, UITraitPreferredContentSizeCategory.self,
      ]) { (view: Self, _) in
        view.refreshHeader()
      }
    #endif
    attachmentDidChange = { [weak self] attached in
      if attached { self?.refreshHeader() } else { self?.observation.cancel() }
    }
    refreshHeader()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func apply(_ next: WorkspacePane, in context: NativeViewContext) {
    let replace =
      next.tab.id != pane.tab.id || next.tab.content != pane.tab.content
      || next.session !== pane.session
    pane = next
    self.context = context
    if replace {
      body.removeFromSuperview()
      body = next.content(context).countsRenders("tab")
      addSubview(body)
      requestLayout()
    } else {
      next.updateContent(body, context)
    }
    registerPreview()
    refreshHeader()
  }

  private func registerPreview() {
    #if os(iOS)
      let content = pane.tab.content
      let allowed =
        content.kind.allowsOverviewPicture
        && content.conversationID.map { pane.session.tabs.viewMode($0) != .terminal } != false
      context.registerTabPreview(of: body, id: pane.tab.id, allowed: allowed)
    #endif
  }

  private func refreshHeader() {
    guard !context.isTabContentHidden else {
      observation.cancel()
      return
    }
    observation.observe { [weak self] in
      guard let self else { return }
      #if os(iOS)
        let compact = self.traitCollection.horizontalSizeClass == .compact
      #else
        let compact = false
      #endif
      guard !compact, let model = self.pane.header() else {
        self.header?.removeFromSuperview()
        self.header = nil
        self.requestLayout()
        return
      }
      if let header = self.header {
        model.update(header, in: self.context)
      } else {
        let header = model.makeView(in: self.context)
        self.header = header
        self.addSubview(header)
      }
      self.requestLayout()
    }
  }

  override func arrange(in rect: CGRect) {
    #if os(iOS)
      let metrics = UIFontMetrics(forTextStyle: .caption1)
      let extent = metrics.scaledValue(for: 27, compatibleWith: traitCollection)
    #else
      let extent: CGFloat = 27
    #endif
    let height = header == nil ? 0 : min(rect.height, extent)
    header?.place(in: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: height))
    body.place(
      in: CGRect(
        x: rect.minX, y: rect.minY + height, width: rect.width, height: rect.height - height))
  }
}
