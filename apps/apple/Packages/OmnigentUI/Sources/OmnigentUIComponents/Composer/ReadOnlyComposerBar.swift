import SwiftUI

/// The reason a session cannot take messages, and the option to continue in a copy.
struct ReadOnlyComposerBar: View {
  let reason: String?
  var isCLI = false
  var fork: (@MainActor () -> Void)?

  @Environment(\.cliPalette) private var palette
  private var cliSize = CLIFontSize()

  var body: some View {
    NativeReadOnlyComposer(reason: reason, cliPoints: isCLI ? cliSize.points : nil, fork: fork)
      .frame(maxWidth: .infinity, minHeight: Theme.Control.target)
      .padding(.vertical, ComposerBarMetrics.outerPadding)
      .readingColumn()
      .background { if isCLI { palette.composerBand.color } }
  }
}

struct NativeReadOnlyComposer {
  let reason: String?
  let cliPoints: CGFloat?
  let fork: (@MainActor () -> Void)?
}

struct UnavailableComposerNotice: View {
  let reason: String
  let fork: (@MainActor () -> Void)?

  var body: some View {
    HStack {
      Label(reason, systemImage: "lock")
        .font(.caption)
        .foregroundStyle(.secondary)
        .accessibilityIdentifier("composer-unavailable")
      if let fork { ForkToContinueButton(action: fork) }
    }
    .padding(.horizontal, Theme.Spacing.small)
    .padding(.top, Theme.Spacing.extraSmall)
  }
}

/// The fork action also appears beside an unavailable editor in card layout.
struct ForkToContinueButton {
  let action: @MainActor () -> Void
}

#if os(macOS)
  extension NativeReadOnlyComposer: NSViewRepresentable {
    func makeNSView(context: Context) -> NativeReadOnlyComposerView { .init(frame: .zero) }
    func updateNSView(_ view: NativeReadOnlyComposerView, context: Context) {
      view.show(self, environment: context.environment)
    }
    func sizeThatFits(
      _ proposal: ProposedViewSize, nsView: NativeReadOnlyComposerView, context: Context
    ) -> CGSize? { nsView.size(fitting: proposal.width) }
  }

  extension ForkToContinueButton: NSViewRepresentable {
    func makeNSView(context: Context) -> NativeReadOnlyForkButton { .init(frame: .zero) }
    func updateNSView(_ button: NativeReadOnlyForkButton, context: Context) {
      button.show(action: action, environment: context.environment)
    }
    func sizeThatFits(
      _ proposal: ProposedViewSize, nsView: NativeReadOnlyForkButton, context: Context
    ) -> CGSize? { nsView.intrinsicContentSize }
  }
#else
  extension NativeReadOnlyComposer: UIViewRepresentable {
    func makeUIView(context: Context) -> NativeReadOnlyComposerView { .init(frame: .zero) }
    func updateUIView(_ view: NativeReadOnlyComposerView, context: Context) {
      view.show(self, environment: context.environment)
    }
    func sizeThatFits(
      _ proposal: ProposedViewSize, uiView: NativeReadOnlyComposerView, context: Context
    ) -> CGSize? { uiView.size(fitting: proposal.width) }
  }

  extension ForkToContinueButton: UIViewRepresentable {
    func makeUIView(context: Context) -> NativeReadOnlyForkButton { .init(frame: .zero) }
    func updateUIView(_ button: NativeReadOnlyForkButton, context: Context) {
      button.show(action: action, environment: context.environment)
    }
    func sizeThatFits(
      _ proposal: ProposedViewSize, uiView: NativeReadOnlyForkButton, context: Context
    ) -> CGSize? { uiView.intrinsicContentSize }
  }
#endif
