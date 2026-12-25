import Foundation
import Observation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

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
        && (mode == .recent || !sessionID.trimmedSpaces.isEmpty)
    }

    func runImport(_ input: ImportSessionsPane) {
      guard let host, let perform = input.actions.importSessions, canImport(input) else { return }
      isImporting = true
      let exact = mode == .session ? sessionID.trimmedSpaces : nil
      Task { [source, limit] in
        result = await perform(host, source, limit, exact)
        isImporting = false
      }
    }
  }

  static func controls(_ input: NativeValue<Self>, in context: NativeViewContext) -> NativeView {
    let draft = Draft()
    return ObservedContent(
      { Options(hosts: input.value.hosts, sources: input.value.sources, mode: draft.mode) },
      { options in
        draft.host = liveHost(draft.host, in: options.hosts)
        if options.mode == .session {
          draft.source = singleSource(draft.source, in: options.sources)
        }
        let footer =
          options.mode == .recent
          ? "Sessions already imported are skipped."
          : "The harness's own id for the session, as its CLI shows it."
        guard !options.hosts.isEmpty else {
          return context.group(
            "Import from a machine", footer: footer,
            [
              context.formDetail(
                "No machine is online. Run omnigent host on the machine with your sessions.")
            ])
        }
        return settingsForm(in: context) { col in
          let bound = NativeValue.constant(draft)
          let sources = options.sources.filter { options.mode == .recent || $0.id != "all" }
          let submit = context.submitButton("Import", enabled: { draft.canImport(input.value) }) {
            draft.runImport(input.value)
          }
          let criteria: NativeView
          if options.mode == .session {
            let field = ContentField("Enter a session ID", text: bound.sessionID, in: context)
            field.onSubmit = submit.submit
            field.field.configureAccessibility(
              id: "settings.import.session-id", label: "Session ID")
            criteria = ContentPair(context.caption("Session ID"), field)
          } else {
            criteria = col.choice(
              "Most recent", identifier: "settings.import.limit", selection: bound.limit,
              choices: [25, 50, 100, 200, 500, 1000]
            ) { "\($0) sessions" }
          }
          let result = ObservedContent {
            draft.result.map {
              contentLabel($0, font: context.font(.body), color: .secondaryText, selectable: true)
            }
          }
          return [
            context.group(
              "Import from a machine", footer: footer,
              [
                col.pickOptional(
                  "Machine", id: "settings.import.host", selection: bound.host,
                  options: options.hosts),
                col.choice(
                  "Import", identifier: "settings.import.mode", selection: bound.mode,
                  choices: ImportMode.allCases, title: \.title),
                col.pick(
                  "Harness", id: "settings.import.harness", selection: bound.source,
                  options: sources),
                criteria,
                context.bar([context.spinner(bound.isImporting), submit], leading: result),
              ])
          ]
        }
      })
  }

  static func liveHost(_ host: String?, in hosts: [SettingChoice]) -> String? {
    hosts.contains { $0.id == host } ? host : hosts.first?.id
  }

  static func singleSource(_ source: String, in sources: [SettingChoice]) -> String {
    guard source == "all" else { return source }
    let named = sources.filter { $0.id != "all" }
    return (named.first { $0.id == "claude" } ?? named.first)?.id ?? source
  }
}

enum ImportMode: String, CaseIterable, Identifiable {
  case recent
  case session
  var id: Self { self }
  var title: String { self == .recent ? "Recent sessions" : "Session by ID" }
}

/// One harness in the import review.
nonisolated public struct ImportReviewHarnessState: Hashable, Sendable, Identifiable {
  /// The harness (`claude-native`).
  public var id: String
  /// Display label (e.g. "Claude Code").
  public var label: String
  /// Credential source, or `nil` when none is detected.
  public var credential: String?
  /// Detected MCP servers.
  public var mcpServers: [String]
  /// Detected skills.
  public var skills: [String]
  /// Detected plugins.
  public var plugins: [String]
  /// Read notices explaining missing items.
  public var notices: [String]
  /// Creates a harness.
  public init(
    id: String, label: String, credential: String?, mcpServers: [String], skills: [String],
    plugins: [String], notices: [String] = []
  ) {
    (self.id, self.label, self.credential, self.mcpServers) = (id, label, credential, mcpServers)
    (self.skills, self.plugins, self.notices) = (skills, plugins, notices)
  }
}

/// Where the import review stands.
nonisolated public enum ImportReviewPhase: Hashable, Sendable {
  case connecting
  case checking
  case loaded(hostName: String, harnesses: [ImportReviewHarnessState])
  case failed(String)
}

/// Read-only review of credentials, MCP servers, skills, and plugins carried over from a host.
public struct ImportReviewView: SettingsContent {
  private let phase: ImportReviewPhase
  private let seeMore: (() -> Void)?
  private let confirm: () -> Void
  /// Creates the host import review view.
  public init(phase: ImportReviewPhase, seeMore: (() -> Void)?, confirm: @escaping () -> Void) {
    (self.phase, self.seeMore, self.confirm) = (phase, seeMore, confirm)
  }

  /// Builds the review controls for the pending import.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    hostForm { input in
      let tab = NativeValue<String?>.local(nil)
      let column = NativeStack(spacing: 14, insets: ContentInsets(16))
      column.identify("import-review")
      column.append(context.formHeading("Your setup is ready"))
      column.append(
        ObservedContent({ input.value.phase }, { Self.content($0, tab: tab, in: context) }),
        share: 1)
      let more = ObservedContent(
        { input.value.seeMore != nil },
        { $0 ? ContentAction("See More", in: context) { input.value.seeMore?() } : nil })
      let close = context.submitButton("Confirm", id: "import-review-confirm", primary: true) {
        input.value.confirm()
      }
      column.append(context.bar([close], leading: more))
      return column
    }
  }
  /// Refreshes review decisions while retaining the selected tab.
  public func update(_ view: NativeView, in context: NativeViewContext) { refreshForm(view) }

  private static func content(
    _ phase: ImportReviewPhase, tab: NativeValue<String?>, in context: NativeViewContext
  ) -> NativeView {
    switch phase {
    case .connecting: return LoadingCaptionView(title: "Connecting this Mac…")
    case .checking: return LoadingCaptionView(title: "Checking your harnesses…")
    case .failed(let message):
      return vStack(
        10, [context.formHeading("Couldn’t Read Your Harnesses"), context.errorView(message)])
    case .loaded(let host, let harnesses):
      guard let first = harnesses.first else {
        return contentCaption("Nothing to import from your harnesses", symbol: "tray", in: context)
      }
      let shown = NativeValue(
        { harnesses.first { $0.id == tab.value } ?? first }, { tab.value = $0.id })
      let form = settingsForm(in: context) { col in
        var rows: [NativeView] = [
          context.formDetail(
            "Found in your harnesses\(host.isEmpty ? "" : " on \(host)"). These carry over automatically."
          )
        ]
        if harnesses.count > 1 {
          rows.append(
            col.choice(
              "Harness", identifier: "import-review-harness", selection: shown, segmented: true,
              choices: harnesses, title: \.label))
        }
        rows.append(ObservedContent({ shown.value }, { harness($0, in: context) }))
        return rows
      }
      return NativeScrollPane(content: form)
    }
  }

  private static func harness(_ harness: ImportReviewHarnessState, in context: NativeViewContext)
    -> NativeView
  {
    var views: [NativeView] = []
    if let credential = harness.credential {
      views.append(
        context.group(
          "Credential", [ContentPair(context.caption(credential), context.noticeView("Detected"))]))
    }
    if harness.mcpServers.isEmpty && harness.skills.isEmpty && harness.plugins.isEmpty {
      views.append(context.formDetail("No MCPs, skills, or plugins detected"))
    }
    for (title, items, symbol) in [
      ("MCPs", harness.mcpServers, "server.rack"),
      ("Skills", harness.skills, "wand.and.stars"),
      ("Plugins", harness.plugins, "puzzlepiece.extension"),
      (nil as String?, harness.notices, "exclamationmark.triangle"),
    ] where !items.isEmpty {
      views.append(
        context.group(
          title.map { "\($0) · \(items.count)" },
          items.map { contentCaption($0, symbol: symbol, in: context) }))
    }
    return vStack(16, views)
  }
}
