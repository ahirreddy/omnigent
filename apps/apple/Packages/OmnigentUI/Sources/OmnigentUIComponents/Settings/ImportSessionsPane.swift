import Foundation
import Observation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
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
