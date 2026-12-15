import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// What a trigger's worker fields say, as the web's `TriggerWorkerSettingsFields`.
enum AutomationWorkerText {
  /// A new trigger's note on what the fields above run.
  static let pollingIntro =
    "The agent, model, effort, and permissions above run the polling session, which checks for new matches. A lighter model keeps frequent checks cheaper."
  /// The "" permission when matching sessions follow the polling session's mode.
  static let inheritedPermission = "Same as polling session"

  /// The group's name: one task session takes every match, else a session each.
  static func groupName(taskSession: Bool) -> String {
    taskSession ? "Task session" : "Matching sessions"
  }

  /// An edited trigger's note on the polling session's own settings.
  static func pollingNote(reusesSession: Bool) -> String {
    reusesSession
      ? "The current polling session keeps these. Check Start a new session on the next run to change them."
      : "The next run starts a new polling session with these."
  }

  /// The note under the fields: who takes them, and what Default and the modes mean.
  static func footer(
    creating: Bool, taskSession: Bool, followsPolling: Bool, inheritsPolling: Bool,
    offersModes: Bool
  ) -> String {
    var text: String
    switch (creating, taskSession) {
    case (true, true): text = "The task session started for the first match uses these. "
    case (true, false): text = "Each session started for a matching item uses these. "
    case (false, true):
      text =
        "Applies to the next task session. The current task session and the polling session keep their settings; archive the task session so the next match starts one with these. "
    case (false, false):
      text =
        "Applies to new sessions started for matching items. Existing sessions, including the polling session, keep their settings. "
    }
    if followsPolling { text += "They match the polling session until you change them. " }
    text += "Default uses the selected harness\u{2019}s configuration."
    if inheritsPolling {
      text += " Pick another mode so they don\u{2019}t run in the polling session\u{2019}s."
    }
    if offersModes { text += " Modes that skip approval aren\u{2019}t available here." }
    return text
  }

  /// Why a saved mode stops matching sessions from starting.
  static func unapplied(_ mode: String, modesApply: Bool) -> String {
    let reason =
      modesApply
      ? "which this harness doesn\u{2019}t offer here" : "which this server can\u{2019}t apply"
    return "Matching sessions are set to start in \(mode), \(reason), so they won\u{2019}t start."
  }
}

/// A trigger's worker fields under Advanced settings: the model, effort and permissions its
/// matching sessions start with, and on an edit their harness.
extension AutomationEditorSheet {
  /// A field of the workers; the first change on a new trigger stops it following the polling
  /// session.
  private func workerBinding(_ field: WritableKeyPath<AutomationTriggerWorker, String>)
    -> NativeValue<String>
  {
    NativeValue(
      get: { (draft.trigger?.worker ?? context.workerDefaults)?[keyPath: field] ?? "" },
      set: { value in
        guard var worker = draft.trigger?.worker ?? context.workerDefaults else { return }
        worker[keyPath: field] = value
        if field == \.model,
          !(context.workerOptions?.efforts ?? []).contains(where: { $0.id == worker.effort })
        {
          worker.effort = ""
        }
        draft.trigger?.worker = worker
      })
  }

  var workerRows: [AdvancedRow] {
    guard let trigger = draft.trigger, let options = context.workerOptions,
      let shown = trigger.worker ?? context.workerDefaults
    else { return [] }
    let creating = !context.isEditing
    var rows: [AdvancedRow] = []
    if !creating {
      let reuses = draft.continuesSession && context.hasContinuingSession && !draft.startNewSession
      rows.append(
        AdvancedRow("polling", nil) {
          groupHeading(
            "Polling session", AutomationWorkerText.pollingNote(reusesSession: reuses), in: $0)
        })
    }
    rows.append(
      AdvancedRow("worker", nil) {
        groupHeading(
          AutomationWorkerText.groupName(taskSession: trigger.taskSession),
          creating ? AutomationWorkerText.pollingIntro : nil, in: $0)
      })
    if !creating {
      rows.append(
        AdvancedRow("worker-agent", "Harness for matching sessions") {
          picker(
            "Harness for matching sessions", identifier: "automation-worker-agent",
            selection: workerAgent, options: context.agents, empty: nil, in: $0)
        })
    }
    if options.takesModel || !options.models.isEmpty || !shown.model.isEmpty {
      rows.append(
        AdvancedRow("worker-model", "Model") {
          picker(
            "Model", identifier: "automation-worker-model", selection: workerBinding(\.model),
            options: options.models, in: $0)
        })
    }
    if !options.efforts.isEmpty || !shown.effort.isEmpty {
      rows.append(
        AdvancedRow("worker-effort", "Effort") {
          picker(
            "Effort", identifier: "automation-worker-effort", selection: workerBinding(\.effort),
            options: options.efforts, in: $0)
        })
    }
    rows += permissions(shown, options: options)
    let footer = AutomationWorkerText.footer(
      creating: creating, taskSession: trigger.taskSession,
      followsPolling: creating && trigger.worker == nil,
      inheritsPolling: context.workerInheritsPolling,
      offersModes: !options.permissionModes.isEmpty)
    rows.append(AdvancedRow("worker-footer", nil) { $0.formDetail(footer) })
    return rows
  }

  private func groupHeading(_ title: String, _ note: String?, in environment: NativeViewContext)
    -> NativeView
  {
    let heading = NativeStack(
      spacing: Theme.Spacing.extraSmall, views: [environment.formHeading(title)])
    if let note { heading.append(environment.formDetail(note)) }
    return heading
  }

  private func permissions(_ worker: AutomationTriggerWorker, options: AutomationOverrideOptions)
    -> [AdvancedRow]
  {
    let mode = worker.permissionMode
    guard !options.permissionModes.isEmpty || !mode.isEmpty else { return [] }
    var rows = [
      AdvancedRow("worker-permission", "Permissions") {
        picker(
          "Permissions", identifier: "automation-worker-permission",
          selection: workerBinding(\.permissionMode),
          options: options.permissionModes,
          empty: context.workerInheritsPolling
            ? AutomationWorkerText.inheritedPermission : "Default", in: $0)
      }
    ]
    if !mode.isEmpty, !options.permissionModes.contains(where: { $0.id == mode }) {
      rows.append(
        AdvancedRow("worker-unapplied", nil) { environment in
          let message = AutomationWorkerText.unapplied(mode, modesApply: context.workerModesApply)
          let button = ContentAction("Clear", in: environment) {
            workerBinding(\.permissionMode).value = ""
          }
          return ContentPair(
            environment.formDetail(message, color: .systemRed),
            button.named("automation-worker-permission-clear"))
        })
    }
    return rows
  }

  private var workerAgent: NativeValue<String> {
    NativeValue(
      get: { draft.trigger?.worker?.agentID ?? draft.agentID },
      set: { id in
        guard var worker = draft.trigger?.worker else { return }
        worker.agentID = id
        worker.model = ""
        worker.effort = ""
        worker.permissionMode = ""
        draft.trigger?.worker = worker
      })
  }
}
