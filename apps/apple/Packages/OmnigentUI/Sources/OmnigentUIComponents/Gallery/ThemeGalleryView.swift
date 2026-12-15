public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Each built-in theme in both appearances with its sidebar, canvas and status colors.
public struct ThemeGalleryView {
  /// Includes the built-in themes and the default custom theme.
  public init() {}

  /// Builds a scrollable grid of light and dark previews.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let grid = ThemeGalleryGrid(frame: .zero)
    grid.show(in: context)
    return NativeScrollPane(content: grid)
  }

  /// Redraws the theme previews for the current display settings.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    ((view as? NativeScrollPane)?.content as? ThemeGalleryGrid)?.show(in: context)
  }
}

private final class ThemeGalleryGrid: NativeLayoutView {
  private var cards: [NativeView] = []
  private let spacing: CGFloat = 16

  func show(in context: NativeViewContext) {
    for card in cards { card.removeFromSuperview() }
    cards = (OmnigentTheme.builtIn + [CustomTheme.default.theme()]).map { theme in
      let samples = ContentPair(
        sample(theme, scheme: .light, in: context), sample(theme, scheme: .dark, in: context))
      let section = NativeStack(
        spacing: 6,
        views: [context.formHeading(theme.name), context.formDetail(theme.blurb), samples])
      addSubview(section)
      return section
    }
    invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    size(for: limit.width ?? 1000, placing: false)
  }

  override func arrange(in rect: CGRect) {
    _ = size(for: rect.width, placing: true)
  }

  private func size(for width: CGFloat, placing: Bool) -> CGSize {
    let available = max(0, width - 40)
    let columns = max(1, Int((available + spacing) / (540 + spacing)))
    let breadth = (available + spacing) / CGFloat(columns) - spacing
    var top: CGFloat = 20
    for start in stride(from: 0, to: cards.count, by: columns) {
      let row = cards[start..<min(start + columns, cards.count)]
      let height = row.map { $0.contentSizeThatFits(width: breadth).height }.max() ?? 0
      if placing {
        for (index, card) in row.enumerated() {
          let left = 20 + CGFloat(index) * (breadth + spacing)
          card.place(
            in: CGRect(
              x: isLayoutRightToLeft ? width - left - breadth : left, y: top, width: breadth,
              height: height))
        }
      }
      top += height + spacing
    }
    return CGSize(width: width, height: top + 20 - spacing)
  }

  private func sample(
    _ theme: OmnigentTheme, scheme: InterfaceScheme, in context: NativeViewContext
  ) -> NativeView {
    var environment = context
    environment.omnigentTheme = theme
    environment.colorScheme = scheme
    let line = NativeStack(.horizontal, alignment: .fill)
    #if os(macOS)
      line.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
    #else
      line.overrideUserInterfaceStyle = scheme == .dark ? .dark : .light
    #endif
    line.append(sidebar(in: environment), fixed: 108)
    line.append(canvas(in: environment), share: 1)
    line.catalogLayer.masksToBounds = true
    line.catalogLayer.cornerRadius = Theme.Radius.medium
    line.catalogLayer.borderWidth = 0.5
    line.catalogLayer.borderColor = NativeColor.secondaryText.withAlphaComponent(0.5).cgColor
    return SizedContent(line, width: 258, height: 116)
  }

  private func sidebar(in context: NativeViewContext) -> NativeView {
    let session = NativeStack(.horizontal)
    session.append(contentLabel("Session", font: context.font(.caption1)))
    session.appendSpace()
    session.append(dot(Theme.unread, in: context))
    let brand = Theme.brandAccent.resolve(in: context)
    let badge = NativeStack(
      insets: .init(horizontal: 5, vertical: 1),
      views: [
        contentLabel("Needs you", font: context.font(.caption2, weight: .semibold), color: brand)
      ])
    badge.backdrop = ThemeBackdrop(
      .card(tint: Theme.brandAccent.opacity(0.15)), in: context, radius: 8)
    let content = NativeStack(
      spacing: 6, insets: .init(8),
      views: [
        contentCaption("New session", symbol: "plus.bubble", in: context), session, badge,
      ])
    content.backdrop = ThemeBackdrop(.sidebar, in: context)
    return content
  }

  private func canvas(in context: NativeViewContext) -> NativeView {
    let actions = NativeStack(.horizontal, spacing: 4)
    actions.append(ContentAction("Share", in: context) {})
    actions.append(ContentAction("Send", in: context) {})
    for color in [Theme.success, Theme.warning, Theme.failure] {
      actions.append(dot(color, in: context))
    }
    let content = NativeStack(
      spacing: 6, insets: .init(8),
      views: [
        context.formDetail("Worked for 1m 46s"),
        contentLabel(
          "Links look like this.", font: context.font(.caption1),
          color: Theme.link.resolve(in: context)), actions,
      ])
    content.backdrop = ThemeBackdrop(.canvas, in: context)
    return content
  }

  private func dot(_ color: ThemeColor, in context: NativeViewContext) -> NativeView {
    let view = NativeView(frame: .zero)
    view.catalogLayer.cornerRadius = 3.5
    view.catalogLayer.backgroundColor = color.resolve(in: context).cgColor
    return SizedContent(view, width: 7, height: 7)
  }
}
