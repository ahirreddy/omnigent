import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension CatalogEntry {
  /// A component: a column that grows to fit unless `canvas` says otherwise.
  static func component(
    _ area: CatalogArea, _ name: String, _ title: String, summary: String,
    systemImage: String = "square.dashed", canvas: CatalogCanvas = .column(width: 640),
    keywords: [String] = [], states: [CatalogState],
    live: (@MainActor (CatalogContext) -> NativeView)? = nil
  ) -> Self {
    Self(
      .components, area, name, title: title, summary: summary, systemImage: systemImage,
      canvas: canvas, keywords: keywords, states: states, live: live)
  }

  /// A whole page, sized by the device.
  static func page(
    _ area: CatalogArea, _ name: String, _ title: String, summary: String,
    systemImage: String = "macwindow", canvas: CatalogCanvas = .anyDevice,
    keywords: [String] = [], states: [CatalogState],
    live: (@MainActor (CatalogContext) -> NativeView)? = nil
  ) -> Self {
    Self(
      .pages, area, name, title: title, summary: summary, systemImage: systemImage, canvas: canvas,
      keywords: keywords, states: states, live: live)
  }

  /// A flow from a script.
  static func flow<Model>(
    _ area: CatalogArea, _ name: String, _ title: String, summary: String,
    systemImage: String = "arrow.triangle.turn.up.right.diamond",
    canvas: CatalogCanvas = .anyDevice, keywords: [String] = [],
    script: CatalogFlowScript<Model>, live: (@MainActor (CatalogContext) -> NativeView)? = nil
  ) -> Self {
    Self(
      .flows, area, name, title: title, summary: summary, systemImage: systemImage, canvas: canvas,
      keywords: keywords, states: script.states, live: live)
  }
}

/// A titled sample value, for building one state per sample.
struct CatalogSampleItem<Value> {
  let id: String
  let title: String
  let value: Value

  init(_ id: String, _ title: String, _ value: Value) {
    self.id = id
    self.title = title
    self.value = value
  }
}

/// A captioned sample inside a component state, for showing variants together.
func catalogSample(_ title: String, view: NativeView, in context: NativeViewContext) -> NativeView {
  NativeStack(
    spacing: Theme.Spacing.small,
    views: [
      contentLabel(title, font: context.font(.caption1, weight: .medium), color: .secondaryText),
      view,
    ])
}

func catalogStack(_ views: [NativeView], spacing: CGFloat = Theme.Spacing.extraLarge) -> NativeStack
{
  NativeStack(spacing: spacing, insets: .init(Theme.Spacing.extraLarge), views: views)
}

/// No-op actions beyond the gallery's own, for catalog states.
enum CatalogActions {
  static let inbox = InboxActions(
    open: { _ in }, markRead: { _ in }, reply: { _, _ in }, respond: { _, _ in })

  static let sidebar = GalleryActions.sidebar { _ in }

  static let newTab = NewTabPageActions(
    newSideChat: {}, newTerminal: { _ in }, openBrowser: {}, openRemoteBrowser: { _ in })
}

/// A sample control stays mounted as the flow's state changes around an edit.
final class CatalogRegion: NativeSlot {
  private let observation = NativeObservation()

  init(_ render: @escaping @MainActor (NativeView?) -> NativeView?) {
    super.init(frame: .zero)
    observation.observe { [weak self] in
      guard let self else { return }
      self.content = render(self.content)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
}

func catalogCard(
  _ view: NativeView, radius: CGFloat = Theme.Radius.large, in context: NativeViewContext
) -> NativeView {
  let card = NativeStack(views: [view])
  card.backdrop = ThemeBackdrop(.card(tint: .surface, stroke: .border), in: context, radius: radius)
  return catalogStack([card])
}
