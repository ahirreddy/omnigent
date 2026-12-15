import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

func inspectorSpinner(compact: Bool = false) -> NativeView {
  #if os(macOS)
    let spinner = NSProgressIndicator()
    spinner.style = .spinning
    spinner.controlSize = compact ? .mini : .small
    spinner.startAnimation(nil)
  #else
    let spinner = UIActivityIndicatorView(style: .medium)
    spinner.startAnimating()
  #endif
  let edge: CGFloat = compact ? 14 : 20
  return SizedContent(spinner, width: edge, height: edge)
}

func inspectorCentered(_ views: NativeView...) -> NativeView {
  let stack = NativeStack(
    .vertical, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.medium), alignment: .center
  )
  stack.appendSpace()
  for view in views { stack.append(view) }
  stack.appendSpace()
  return stack
}

func inspectorEmpty(_ title: String, symbol: String, in context: NativeViewContext) -> NativeView {
  inspectorCentered(
    contentIcon(symbol, size: 34),
    contentLabel(title, font: context.font(.headline)))
}

func inspectorBadge(
  _ title: String, symbol: String? = nil, tint: ThemeColor = .secondary,
  in context: NativeViewContext
) -> NativeView {
  let ink = tint.resolve(in: context)
  let row = NativeStack(
    .horizontal, spacing: Theme.Spacing.extraSmall,
    insets: .init(horizontal: 7, vertical: 3))
  row.backdrop = ThemeBackdrop(.card(tint: tint.opacity(0.12)), in: context, radius: 12)
  if let symbol { row.append(contentIcon(symbol, size: 12, color: ink)) }
  row.append(contentLabel(title, font: context.font(.caption1), color: ink, lines: 1), share: 1)
  row.describeContent(title)
  row.explain(title)
  return row
}
