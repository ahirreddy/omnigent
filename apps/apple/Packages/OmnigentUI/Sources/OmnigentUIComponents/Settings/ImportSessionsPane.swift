import Foundation
import Observation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Pull a host's local harness sessions into the server.
struct ImportSessionsPane: SettingsPane {
  let hosts: [SettingChoice]
  let sources: [SettingChoice]
  let actions: ServerSettingsActions

  private struct Options: Equatable {
    let hosts: [SettingChoice]
    let sources: [SettingChoice]
    let mode: ImportMode
  }

  @Observable fileprivate final class Draft {
    var host: String?
    var source = "all"
    var limit = 25
    var mode = ImportMode.recent
    var sessionID = ""
    var result: String?
    var isImporting = false

    func canImport(_ input: ImportSessionsPane) -> Bool {
      host != nil && !isImporting && input.actions.importSessions != nil
        && (mode == .recent || !sessionID.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    func runImport(_ input: ImportSessionsPane) {
      guard let host, let perform = input.actions.importSessions, canImport(input) else { return }
      isImporting = true
      let exact = mode == .session ? sessionID.trimmingCharacters(in: .whitespaces) : nil
      Task { [source, limit] in
        result = await perform(host, source, limit, exact)
        isImporting = false
      }
    }
  }

  static func controls(_ input: NativeValue<Self>, in context: NativeViewContext) -> NativeView {
    let draft = Draft()
    return ObservedContent(
      reading: {
        Options(hosts: input.value.hosts, sources: input.value.sources, mode: draft.mode)
      },
      render: { options in
        draft.host = liveHost(draft.host, in: options.hosts)
        if options.mode == .session {
          draft.source = singleSource(draft.source, in: options.sources)
        }
        let footer =
          options.mode == .recent
          ? "Sessions already imported are skipped."
          : "The harness's own id for the session, as its CLI shows it."
        guard !options.hosts.isEmpty else {
          return settingsGroup(
            "Import from a machine", footer: footer, in: context,
            rows: [
              context.formDetail(
                "No machine is online. Run omnigent host on the machine with your sessions.")
            ])
        }
        let form = SettingsColumn(in: context)
        var rows = pickers(options, draft: draft, form: form)
        let submit = SettingsSubmit("Import", in: context) {
          draft.canImport(input.value)
        } action: {
          draft.runImport(input.value)
        }
        rows.append(criteria(options.mode, draft: draft, submit: submit, form: form, in: context))
        let result = ObservedContent {
          draft.result.map {
            contentLabel(
              $0, font: context.font(.body),
              color: .secondaryText, selectable: true)
          }
        }
        rows.append(
          context.settingsActions(
            [context.settingsProgress(NativeValue.constant(draft).isImporting), submit],
            leading: result))
        form.stack.append(
          settingsGroup("Import from a machine", footer: footer, in: context, rows: rows))
        form.apply(context)
        return form
      })
  }

  private static func criteria(
    _ mode: ImportMode, draft: Draft, submit: SettingsSubmit, form: SettingsColumn,
    in context: NativeViewContext
  ) -> NativeView {
    if mode == .session {
      let field = ContentField(
        "Enter a session ID", text: NativeValue.constant(draft).sessionID, in: context)
      field.onSubmit = submit.submit
      field.field.identify("settings.import.session-id")
      field.field.describeContent("Session ID")
      return ContentPair(context.settingsCaption("Session ID"), field)
    } else {
      return form.choice(
        "Most recent", identifier: "settings.import.limit",
        selection: NativeValue.constant(draft).limit,
        choices: [25, 50, 100, 200, 500, 1000]
      ) { "\($0) sessions" }
    }
  }

  private static func pickers(_ options: Options, draft: Draft, form: SettingsColumn)
    -> [NativeView]
  {
    let sources = options.sources.filter { options.mode == .recent || $0.id != "all" }
    return [
      form.choice(
        "Machine", identifier: "settings.import.host", selection: NativeValue.constant(draft).host,
        choices: options.hosts.map { Optional($0.id) }
      ) { id in
        options.hosts.first { $0.id == id }?.title ?? ""
      },
      form.choice(
        "Import", identifier: "settings.import.mode", selection: NativeValue.constant(draft).mode,
        choices: ImportMode.allCases, title: \.title),
      form.choice(
        "Harness", identifier: "settings.import.harness",
        selection: NativeValue.constant(draft).source,
        choices: sources.map(\.id)
      ) { id in sources.first { $0.id == id }?.title ?? "" },
    ]
  }

  /// The chosen machine while it stays online, else the first one, so Import never targets a
  /// machine the picker no longer lists.
  static func liveHost(_ host: String?, in hosts: [SettingChoice]) -> String? {
    hosts.contains { $0.id == host } ? host : hosts.first?.id
  }

  /// One session comes from one harness: "All" becomes Claude when offered, else the first.
  static func singleSource(_ source: String, in sources: [SettingChoice]) -> String {
    guard source == "all" else { return source }
    let named = sources.filter { $0.id != "all" }
    return (named.first { $0.id == "claude" } ?? named.first)?.id ?? source
  }

}
/// Import the most recent sessions, or one by its harness id.
enum ImportMode: String, CaseIterable, Identifiable {
  /// The most recent sessions.
  case recent
  /// One session by id.
  case session

  var id: Self { self }

  var title: String {
    switch self {
    case .recent: "Recent sessions"
    case .session: "Session by ID"
    }
  }
}

// MARK: - ImportReviewView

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
