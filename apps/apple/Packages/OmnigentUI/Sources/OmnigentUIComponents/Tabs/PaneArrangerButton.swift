public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// A live map for arranging the panes of a workspace or a session grid.
public struct PaneArrangerButton {
  let layout: PaneLayout<String>
  let focused: String
  let title: (String) -> String
  let select: (String) -> Void
  let apply: (PaneLayout<String>, String) -> Void
  let split: ((String, TerminalSplitAxis) -> Void)?
  let available: [TabItemState]
  let insert: ((String, String, TabPaneEdge) -> Void)?
  let hide: ((String) -> Void)?
  let closeTitle: LocalizedStringResource
  let closeTab: ((String) -> Void)?
  /// Create the layout control for the panes currently visible.
  public init(
    layout: PaneLayout<String>, focused: String, title: @escaping (String) -> String,
    select: @escaping (String) -> Void, apply: @escaping (PaneLayout<String>, String) -> Void,
    split: ((String, TerminalSplitAxis) -> Void)? = nil, available: [TabItemState] = [],
    insert: ((String, String, TabPaneEdge) -> Void)? = nil, hide: ((String) -> Void)? = nil,
    closeTitle: LocalizedStringResource = "Close Tab", closeTab: ((String) -> Void)? = nil
  ) {
    self.layout = layout
    self.focused = focused
    self.title = title
    self.select = select
    self.apply = apply
    self.split = split
    self.available = available
    self.insert = insert
    self.hide = hide
    self.closeTitle = closeTitle
    self.closeTab = closeTab
  }

  /// Creates the layout button and its window-bound editor anchor.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let anchor = PaneArrangementAnchor()
    let button = ContentAction(
      "Layout", symbol: "rectangle.3.group", iconOnly: true, in: context
    ) { [weak anchor] in
      anchor?.open()
    }
    button.explain("Arrange Panes")
    button.identify("arrange-panes")
    button.addSubview(anchor)
    anchor.show(self, in: context)
    return button
  }

  /// Updates the open editor when panes change.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    let anchor = view.subviews.compactMap { $0 as? PaneArrangementAnchor }.first
    anchor?.show(self, in: context)
    (view as? ContentAction)?.isEnabled = context.isEnabled
  }
}

final class PaneArrangementAnchor: NativeSlot {
  private var source: PaneArrangerButton?
  private var context = NativeViewContext()
  #if os(iOS)
    private var sheet: NativeSheet?
    private weak var editor: BoundControl<MobilePaneLayoutEditor>?
    private var afterDismiss: (() -> Void)?
  #endif

  func show(_ model: PaneArrangerButton?, in context: NativeViewContext) {
    self.source = model
    self.context = context
    self.context.presentationAnchor = self
    #if os(macOS)
      if content != nil {
        if model == nil { content = nil } else { open() }
      }
    #else
      guard let model else {
        sheet?.dismiss()
        return
      }
      editor?.apply(controller(for: model), in: context)
    #endif
  }

  func open() {
    guard let source else { return }
    #if os(macOS)
      let sheet = MacPaneEditorSheet(source: source) { [weak self] in self?.content = nil }
      mount(sheet.panel, in: context)
    #else
      guard sheet == nil else { return }
      sheet = context.presentSheet(
        "Arrange Panes", showsDone: false,
        onDismiss: { [weak self] in
          guard let self else { return }
          sheet = nil
          let action = afterDismiss
          afterDismiss = nil
          action?()
        },
        content: { environment in
          let view = controller(for: source).makeView(in: environment)
          editor = view
          return view
        })
    #endif
  }

  #if os(iOS)
    private func controller(for source: PaneArrangerButton) -> MobilePaneLayoutEditor {
      MobilePaneLayoutEditor(
        source: source, dismiss: { [weak self] in self?.sheet?.dismiss() },
        close: source.closeTab.map { close in
          { [weak self] key in
            // The tab can need a confirmation sheet of its own.
            self?.afterDismiss = { close(key) }
            self?.sheet?.dismiss()
          }
        })
    }
  #endif
}
