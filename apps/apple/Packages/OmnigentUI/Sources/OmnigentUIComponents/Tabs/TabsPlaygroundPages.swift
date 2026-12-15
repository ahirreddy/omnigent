import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct SampleTerminal {
  let title: String
  let isAgent: Bool

  func makeView(in context: NativeViewContext) -> NativeView {
    let lines =
      isAgent
      ? [
        "\u{256D}\u{2500} Claude Code \u{2500}\u{256E}", "> Re-running the expiry test",
        "  \u{2713} cargo test -p omnigent-core refresh (14 passed)",
        "  \u{2026} writing tests/refresh_expiry.rs",
      ]
      : [
        "~/src/omnigent/client-core main", "$ cargo test -p omnigent-core",
        "   Compiling omnigent-core",
        "running 214 tests", "test refresh::expiry ... ok", "$ \u{2588}",
      ]
    let stack = NativeStack(.vertical, spacing: 2, insets: .init(Theme.Spacing.large))
    stack.backdrop = ThemeBackdrop(
      .card(tint: .system(NativeColor(white: 0.04, alpha: 1))), in: context)
    let font = NativeFont.monospacedSystemFont(
      ofSize: context.font(.callout).pointSize, weight: .regular)
    stack.append(contentLabel(lines.joined(separator: "\n"), font: font, color: .white))
    stack.appendSpace()
    return stack
  }
}

/// A web page's look for the scenario.
struct SamplePage {
  let tab: TabItemState

  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack()
    stack.backdrop = ThemeBackdrop(.canvas, in: context)
    let bar = NativeStack(
      .horizontal, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.small))
    for name in ["chevron.left", "chevron.right", "arrow.clockwise"] {
      bar.append(contentIcon(name, size: 13))
    }
    let address = NativeStack(.vertical, insets: .init(Theme.Spacing.extraSmall))
    address.backdrop = ThemeBackdrop(.card(tint: .hover), in: context, radius: Theme.Radius.medium)
    address.append(
      contentLabel(
        tab.link?.absoluteString ?? "https://example.com",
        font: context.font(.callout), color: .secondaryText, lines: 1))
    bar.append(address, share: 1)
    stack.append(bar)
    if tab.kind == .agentBrowser {
      stack.append(
        contentCaption("The agent is browsing. This view is read-only.", symbol: "eye", in: context)
      )
    }
    stack.append(contentDivider())
    let page = NativeStack(
      .vertical, spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.section))
    page.append(contentLabel(tab.title, font: context.font(.largeTitle, weight: .semibold)))
    page.append(
      contentLabel(
        "Omnigent runs coding agents on your servers and keeps you in the loop.",
        font: context.font(.body), color: .secondaryText))
    page.appendSpace()
    stack.append(page, share: 1)
    return stack
  }
}
