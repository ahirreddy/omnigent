import Foundation
import OmnigentPlatform
import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The screen owns its native view. A refreshed model updates the mounted controls in place.
protocol PageContent {
  func makeView(in context: NativeViewContext) -> NativeView
  func update(_ view: NativeView, in context: NativeViewContext)
}

extension UsageView: PageContent {}
extension AgentTreePanel: PageContent {}
extension CanvasView: PageContent {}
extension ExtensionPageView: PageContent {}
extension WorkflowsView: PageContent {}
extension WorkflowDetailView: PageContent {}
extension AutomationsView: PageContent {}
extension AutomationDetailView: PageContent {}
extension AutomationEditorSheet: PageContent {}
extension AutomationShareSheet: PageContent {}
extension AutomationsIntro: PageContent {}

/// Adapters keep their local state across snapshots from the same connection.
protocol PageAdapter: PageContent {
  associatedtype Local
  var local: Local { get set }
  var identity: AnyHashable { get }
  func render(in page: PageAdapterContent<Self>)
  func stop()
}

extension PageAdapter {
  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    PageAdapterContent(self, in: context)
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? PageAdapterContent<Self>)?.apply(self, in: context)
  }

  func stop() {}
}

private struct PageLoad {
  let key: AnyHashable
  let task: Task<Void, Never>
}

/// Each named read runs once per key while its page is attached and visible.
final class PageAdapterContent<Model: PageAdapter>: NativeSlot {
  private var model: Model
  private(set) var context: NativeViewContext
  private let changes = NativeObservation()
  private var owner: AnyHashable
  private var loads: [String: PageLoad] = [:]
  private var requested: Set<String> = []
  private var observing = false
  private var attached = false
  private var pageID: AnyHashable?
  private var pageType: ObjectIdentifier?
  private let main = NativeSlot()
  private var retained: [ObjectIdentifier: NativeView] = [:]
  private var bannerInstalled = false
  private let presentation = PageAdapterSheet()

  init(_ model: Model, in context: NativeViewContext) {
    self.model = model
    self.context = context
    owner = model.identity
    super.init(frame: .zero)
    self.context.presentationAnchor = self
    content = main
    attachmentDidChange = { [weak self] attached in
      guard let self else { return }
      self.attached = attached
      if attached { self.refresh() } else { self.stop() }
    }
    refresh()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func apply(_ next: Model, in context: NativeViewContext) {
    if owner == next.identity {
      let prior = model.local
      model = next
      model.local = prior
    } else {
      stop()
      model = next
      owner = next.identity
      pageType = nil
      retained.removeAll()
      main.content = nil
      content = main
      bannerInstalled = false
    }
    self.context = context
    self.context.presentationAnchor = self
    refresh()
  }

  private func refresh() {
    if !isVisible && observing { stop() }
    guard !context.isTabContentHidden else { return }
    changes.observe { [weak self] in
      guard let self else { return }
      self.observing = self.isVisible
      self.requested.removeAll(keepingCapacity: true)
      self.model.render(in: self)
      for (name, load) in self.loads where !self.requested.contains(name) {
        load.task.cancel()
        self.loads[name] = nil
      }
    }
  }

  var isVisible: Bool { attached && !context.isTabContentHidden }

  private func stop() {
    changes.cancel()
    observing = false
    for load in loads.values { load.task.cancel() }
    loads.removeAll()
    presentation.dismiss()
    model.stop()
  }

  func load<Key: Hashable>(
    _ name: String, key: Key, operation: @escaping @MainActor () async -> Void
  ) {
    guard isVisible else { return }
    requested.insert(name)
    if loads[name]?.key == AnyHashable(key) { return }
    loads[name]?.task.cancel()
    loads[name] = PageLoad(
      key: key,
      task: Task {
        guard !Task.isCancelled else { return }
        await operation()
      })
  }

  func show<Screen: PageContent>(_ screen: Screen, id: AnyHashable? = nil, retain: Bool = false) {
    let type = ObjectIdentifier(Screen.self)
    if pageType == type, pageID == id, let mounted = main.content {
      screen.update(mounted, in: context)
    } else {
      pageType = type
      pageID = id
      if retain, let saved = retained[type] {
        screen.update(saved, in: context)
        main.content = saved
      } else {
        let view = screen.makeView(in: context)
        main.content = view
        if retain { retained[type] = view }
      }
    }
  }

  func show(_ view: NativeView) {
    pageType = nil
    pageID = nil
    main.content = view
  }

  func banner(_ binding: NativeValue<TransientBanner?>) {
    guard !bannerInstalled else { return }
    content = nil
    content = main.transientBanner(binding, in: context)
    bannerInstalled = true
  }

  func unavailable(
    _ title: String, symbol: String, message: String? = nil,
    actions: [NativeView] = [], identifier: String? = nil
  ) {
    let column = NativeStack(spacing: 12, insets: .init(24), alignment: .center)
    column.appendSpace()
    column.append(contentIcon(symbol, size: 34))
    column.append(contentLabel(title, font: context.font(.headline)))
    if let message {
      column.append(contentLabel(message, font: context.font(.body), color: .secondaryText))
    }
    if !actions.isEmpty { column.append(NativeStack(.horizontal, spacing: 8, views: actions)) }
    column.appendSpace()
    column.identify(identifier)
    show(column)
  }

  func present<Screen: PageContent>(
    _ screen: Screen, id: AnyHashable, title: String, size: CGSize,
    onDismiss: @escaping @MainActor () -> Void
  ) {
    guard isVisible else { return }
    presentation.show(screen, id: id, layout: (title, size), in: context, onDismiss: onDismiss)
  }

  func dismissSheet() { presentation.dismiss() }
}

/// The presented sheet keeps a separate context, so nested alerts and pickers belong to it.
final class PageAdapterSheet {
  private var sheet: NativeSheet?
  private var identity: AnyHashable?
  private var context: NativeViewContext?
  private weak var view: NativeView?

  func show<Screen: PageContent>(
    _ screen: Screen, id: AnyHashable, layout: (title: String, size: CGSize),
    in context: NativeViewContext, onDismiss: @escaping @MainActor () -> Void
  ) {
    if identity == id, let view, let context = self.context {
      screen.update(view, in: context)
      return
    }
    guard sheet == nil else { return }
    identity = id
    sheet = context.presentSheet(
      layout.title, size: layout.size, showsDone: false,
      onDismiss: { [weak self] in
        guard let self else { return }
        self.sheet = nil
        self.identity = nil
        self.context = nil
        self.view = nil
        onDismiss()
      },
      content: { context in
        let view = screen.makeView(in: context)
        self.context = context
        self.view = view
        return view
      })
  }

  func dismiss() { sheet?.dismiss() }
}
