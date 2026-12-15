public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// One harness in the import review.
nonisolated public struct ImportReviewHarnessState: Hashable, Sendable, Identifiable {
  /// The harness (`claude-native`).
  public var id: String
  /// "Claude Code".
  public var label: String
  /// Where its credential comes from ("Signed in"); `nil` without one.
  public var credential: String?
  /// Its MCP servers.
  public var mcpServers: [String]
  /// Its skills.
  public var skills: [String]
  /// Its plugins.
  public var plugins: [String]
  /// Why some of it couldn't be read.
  public var notices: [String]

  /// Creates a harness.
  public init(
    id: String, label: String, credential: String?, mcpServers: [String], skills: [String],
    plugins: [String], notices: [String] = []
  ) {
    self.id = id
    self.label = label
    self.credential = credential
    self.mcpServers = mcpServers
    self.skills = skills
    self.plugins = plugins
    self.notices = notices
  }
}

/// Where the import review stands.
nonisolated public enum ImportReviewPhase: Hashable, Sendable {
  /// The host isn't online yet.
  case connecting
  /// Its harnesses are being read.
  case checking
  /// What the host's harnesses carry over.
  case loaded(hostName: String, harnesses: [ImportReviewHarnessState])
  /// The read failed.
  case failed(String)
}

/// What a newly connected host carries over (the web's `ImportContextModal`): per harness, the
/// credential it found and its MCP servers, skills and plugins. Review only: nothing to choose.
public struct ImportReviewView: SettingsContent {
  private let phase: ImportReviewPhase
  private let seeMore: (() -> Void)?
  private let confirm: () -> Void

  /// Creates the review.
  /// - Parameters:
  ///   - phase: Where it stands.
  ///   - seeMore: Opens Settings › Harnesses; `nil` hides See More.
  ///   - confirm: Closes the review.
  public init(phase: ImportReviewPhase, seeMore: (() -> Void)?, confirm: @escaping () -> Void) {
    self.phase = phase
    self.seeMore = seeMore
    self.confirm = confirm
  }

  /// Builds the review controls for the pending import.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    ContentFormHost(self) { input in
      let tab = NativeValue<String?>.local(nil)
      let column = NativeStack(spacing: 14, insets: ContentInsets(16))
      column.identify("import-review")
      column.append(context.formHeading("Your setup is ready"))
      column.append(
        ObservedContent(
          reading: { input.value.phase },
          render: { phase in
            Self.content(phase, tab: tab, in: context)
          }), share: 1)
      let more = ObservedContent(
        reading: { input.value.seeMore != nil },
        render: { visible in
          guard visible else { return nil }
          return ContentAction("See More", in: context) { input.value.seeMore?() }
        })
      let close = SettingsSubmit(
        "Confirm", identifier: "import-review-confirm", primary: true,
        in: context, enabled: { true }, action: { input.value.confirm() })
      column.append(context.settingsActions([close], leading: more))
      return column
    }
  }

  /// Refreshes review decisions while retaining the selected tab.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? ContentFormHost<Self>)?.input.value = self
  }

  private static func content(
    _ phase: ImportReviewPhase, tab: NativeValue<String?>,
    in context: NativeViewContext
  ) -> NativeView {
    switch phase {
    case .connecting: return LoadingCaptionView(title: "Connecting this Mac…")
    case .checking: return LoadingCaptionView(title: "Checking your harnesses…")
    case .failed(let message):
      return NativeStack(
        spacing: 10,
        views: [
          context.formHeading("Couldn’t Read Your Harnesses"), context.settingsError(message),
        ])
    case .loaded(let host, let harnesses):
      guard let first = harnesses.first else {
        return contentCaption("Nothing to import from your harnesses", symbol: "tray", in: context)
      }
      let form = SettingsColumn(in: context)
      let origin = host.isEmpty ? "" : " on \(host)"
      form.stack.append(
        context.formDetail("Found in your harnesses\(origin). These carry over automatically."))
      let shown = NativeValue(
        get: { harnesses.first { $0.id == tab.value } ?? first },
        set: { tab.value = $0.id })
      if harnesses.count > 1 {
        form.stack.append(
          form.choice(
            "Harness", identifier: "import-review-harness", selection: shown,
            segmented: true, choices: harnesses, title: \.label))
      }
      form.stack.append(
        ObservedContent(reading: { shown.value }, render: { harness($0, in: context) }))
      form.apply(context)
      return NativeScrollPane(content: form)
    }
  }

  private static func harness(_ harness: ImportReviewHarnessState, in context: NativeViewContext)
    -> NativeView
  {
    let column = NativeStack(spacing: 16)
    if let credential = harness.credential {
      let status = contentCaption(
        "Detected", symbol: "checkmark.circle.fill", in: context,
        color: .systemGreen)
      column.append(
        settingsGroup(
          "Credential", in: context,
          rows: [
            ContentPair(context.settingsCaption(credential), status)
          ]))
    }
    if harness.mcpServers.isEmpty && harness.skills.isEmpty && harness.plugins.isEmpty {
      column.append(context.formDetail("No MCPs, skills, or plugins detected"))
    }
    func list(_ title: String?, _ items: [String], _ symbol: String) {
      guard !items.isEmpty else { return }
      let rows = items.map { contentCaption($0, symbol: symbol, in: context) }
      column.append(settingsGroup(title.map { "\($0) · \(items.count)" }, in: context, rows: rows))
    }
    list("MCPs", harness.mcpServers, "server.rack")
    list("Skills", harness.skills, "wand.and.stars")
    list("Plugins", harness.plugins, "puzzlepiece.extension")
    list(nil, harness.notices, "exclamationmark.triangle")
    return column
  }
}
