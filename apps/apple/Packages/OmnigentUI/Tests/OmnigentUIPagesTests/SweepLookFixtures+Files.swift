import CoreGraphics
import Foundation
import OmnigentPlatform

@testable import OmnigentUIComponents
@testable import OmnigentWorkspaceUI

/// Generic data for the sweep's file preview and side chat screens.
@MainActor
extension SweepLookFixtures {
  /// A Markdown file with its table of contents open.
  static func markdownContents(in values: NativeViewContext) -> NativeView {
    let key = "workspace.markdownContents"
    let saved = UserDefaults.standard.object(forKey: key)
    defer { UserDefaults.standard.set(saved, forKey: key) }
    UserDefaults.standard.set(true, forKey: key)
    let file = """
      # Release checklist

      Run these before tagging a build.

      ## Tests
      The fast tier and the flows for the areas touched.

      ### Rechecks
      Run a flaky flow again before calling it.

      ## Notes
      Write one line per change.
      """
    let pane = MarkdownPreviewPane(frame: .zero)
    let renderer = WorkspaceMarkdownRenderer(id: "look") { source, context in
      MarkdownView(source).makeView(in: context)
    }
    pane.show(file, context: values.setting(\.workspaceMarkdownRenderer, renderer))
    return pane
  }

  /// A new side chat's composer with the session's model and effort menus.
  static func sideChatSettings(in values: NativeViewContext) -> NativeView {
    let configuration = ComposerConfiguration(
      harness: "claude-sdk",
      modelOptions: [
        ModelOption(id: "opus", displayName: "Opus", supportedReasoningEfforts: ["low", "high"]),
        ModelOption(id: "sonnet", displayName: "Sonnet", supportedReasoningEfforts: ["low"]),
      ],
      selectedModelId: "sonnet", selectedEffort: "low")
    return PendingSideChatView(
      draft: .constant("Why does the retry wait?"),
      parent: CreatingSession(id: "conv_a", title: "Fix the upload retry"), isStarting: false,
      failure: nil, send: {}, dismissFailure: {}, openParent: { _ in },
      settings: PendingSideChatSettings(
        configuration: configuration, selectModel: { _ in }, selectEffort: { _ in })
    ).makeView(in: values)
  }
}
