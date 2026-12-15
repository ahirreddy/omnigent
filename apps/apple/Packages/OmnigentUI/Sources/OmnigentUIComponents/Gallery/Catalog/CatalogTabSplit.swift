import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The tab split view: two panes with their own tabs, the strip's pane sections, and the
/// primary chats that have no close button.
enum TabSplitCatalog {
  static var entries: [CatalogEntry] {
    [
      .page(
        .tabs, "split", "Tab Split View",
        summary: "Two panes side by side, each with its own tab, a draggable divider and focus.",
        systemImage: "rectangle.split.2x1", canvas: .device([.mac, .iPadPro13, .iPadPro11, .duo]),
        keywords: ["split", "panes", "side by side", "primary chat"],
        states: [
          CatalogState(
            "chat-browser", "Chat and browser",
            note: "The left pane has focus; the strip's sections sit over their panes."
          ) { context in TabsPlayground(split: true).makeView(in: context.environment) },
          CatalogState(
            "single", "One pane",
            note: "The chats have no close button: they leave with their session."
          ) { context in TabsPlayground().makeView(in: context.environment) },
        ],
        live: { context in TabsPlayground(split: true).makeView(in: context.environment) }),
      .component(
        .tabs, "split-strip", "Split Tab Strip",
        summary: "The strip of a split window: a section per pane, the other pane's tab lighter.",
        systemImage: "rectangle.split.2x1", canvas: .fixed(width: 1_100, height: 52),
        keywords: ["split", "strip", "panes"],
        states: [
          CatalogState("left-focused", "Left pane focused") {
            strip(focused: .leading, in: $0.environment)
          },
          CatalogState("right-focused", "Right pane focused") {
            strip(focused: .trailing, in: $0.environment)
          },
        ]),
    ]
  }

  @MainActor private static func strip(focused: TabPane, in context: NativeViewContext)
    -> NativeView
  {
    let model = TabsPlaygroundModel(split: true)
    model.focus(focused)
    let column = NativeStack(insets: .init(horizontal: Theme.Spacing.small, vertical: 0))
    column.backdrop = ThemeBackdrop(.card(tint: .surface), in: context, radius: 0)
    column.append(
      TabStrip(state: model.state, actions: model.actions).makeView(in: context), share: 1)
    return column
  }
}
