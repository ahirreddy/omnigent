#if os(macOS)
  import Foundation
  import OmnigentViewTesting
  import AppKit
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents

  /// The CLI composer with a real draft, the way a screen hosts it.
  @MainActor
  struct CLIComposerHost {
    let state: ComposerViewState
    let actions: ComposerActions
    let layoutStyle: ComposerLayoutStyle
    let preferences: TranscriptPreferences
    let draft: String

    func makeView(in context: NativeViewContext) -> NSView {
      let composer = CLIComposer(draft: .local(draft), state: state, actions: actions)
      var editor: NSView?
      return ObservedContent(
        reading: { preferences.appearance(style: .cli) },
        render: { appearance in
          var values = context
          values.composerLayoutStyle = layoutStyle
          values.transcriptAppearance = appearance
          if let editor {
            composer.update(editor, in: values)
          } else {
            editor = composer.makeView(in: values)
          }
          return editor
        })
    }
  }

  /// Hosts the CLI composer off screen with its own preferences.
  @MainActor
  func cliComposerScreen(
    _ state: ComposerViewState, actions: ComposerActions, layoutStyle: ComposerLayoutStyle = .card,
    layout: LayoutWidth = .regular, draft: String = "", width: CGFloat = 800
  ) throws -> OffscreenWindow<NSView> {
    let defaults = try #require(UserDefaults(suiteName: "cli-composer-\(UUID().uuidString)"))
    return transcriptScreen(
      CLIComposerHost(
        state: state, actions: actions, layoutStyle: layoutStyle,
        preferences: TranscriptPreferences(defaults: defaults), draft: draft
      ).makeView(in:),
      width: width, height: 300, layout: layout)
  }
#endif
