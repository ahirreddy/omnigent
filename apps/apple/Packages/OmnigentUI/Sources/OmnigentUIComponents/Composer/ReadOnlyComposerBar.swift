import SwiftUI

/// The touch composer of a session that can't take messages (read-only, archived or closed): the
/// reason in place of a field that could never send.
struct ReadOnlyComposerBar: View {
  let reason: String?
  /// The CLI band's font and colors, when the transcript uses CLI style.
  var isCLI = false
  var fork: (@MainActor () -> Void)?

  @Environment(\.cliPalette) private var palette

  var body: some View {
    VStack(spacing: Theme.Spacing.extraSmall) {
      Label {
        Text(reason ?? "This session is read-only.")
          .fixedSize(horizontal: false, vertical: true)
      } icon: {
        Image(systemName: "lock").accessibilityHidden(true)
      }
      .modifier(ReadOnlyText(isCLI: isCLI))
      if let fork { ForkToContinueButton(action: fork) }
    }
    .foregroundStyle(isCLI ? AnyShapeStyle(palette.placeholder.color) : AnyShapeStyle(.secondary))
    .multilineTextAlignment(.center)
    .frame(maxWidth: .infinity, minHeight: Theme.Control.target)
    .padding(.vertical, ComposerBarMetrics.outerPadding)
    .readingColumn()
    .background { if isCLI { palette.composerBand.color } }
    .accessibilityElement(children: fork == nil ? .combine : .contain)
    .accessibilityIdentifier("composer-read-only")
  }
}

/// Continues the conversation in a copy the reader owns.
struct ForkToContinueButton: View {
  let action: @MainActor () -> Void

  var body: some View {
    Button("Fork to continue", systemImage: "arrow.triangle.branch", action: action)
      .controlSize(.small)
      .accessibilityIdentifier("composer-fork-to-continue")
  }
}

private struct ReadOnlyText: ViewModifier {
  let isCLI: Bool

  func body(content: Content) -> some View {
    if isCLI {
      content.cliFont()
    } else {
      content.font(.footnote)
    }
  }
}
