import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

// MARK: Workflows

extension ConnectedServerView {
  /// The Workflows page and a workflow's page.
  var workflowsPage: WorkflowsAdapter {
    WorkflowsAdapter(connection: connection, routes: workflowRoutes)
  }

  /// The Automations page; a run that follows a workflow opens it on the Workflows page.
  var automationsPage: AutomationsAdapter {
    let selection = selectionBinding
    let connection = connection
    return AutomationsAdapter(
      connection: connection, open: { selection.wrappedValue = .session($0) },
      openWorkflow: { id in
        connection.workflows?.requestedWorkflowID = id
        selection.wrappedValue = .workflows
      })
  }

  /// Where the Workflows pages lead: sessions, a session's task, automations, and the
  /// new-session page set to run or plan a workflow.
  var workflowRoutes: WorkflowRoutes {
    let selection = selectionBinding
    let connection = connection
    let tabs = session.tabs
    return WorkflowRoutes(
      openSession: { selection.wrappedValue = .session($0) },
      openTask: { sessionID, stepID in
        connection.tasks(sessionID)?.taskToShow = stepID
        selection.wrappedValue = .session(sessionID)
      },
      openAutomation: { openAutomation($0) },
      run: { workflow in
        connection.creation()?.workflowLaunch = .run(
          WorkflowLaunchTarget(
            id: workflow.id, name: workflow.name, description: workflow.description))
        selection.wrappedValue = .newSession
      },
      createAutomation: { workflow in
        connection.workflows?.pendingAutomation = workflow
        selection.wrappedValue = .automations
      },
      plan: { detail in
        connection.creation()?.workflowLaunch = .plan(
          WorkflowLaunchTarget(
            id: detail.workflow.id, name: detail.workflow.name,
            description: detail.workflow.description),
          prompt: editWorkflowPlanPrompt(workflow: detail))
        selection.wrappedValue = .newSession
      },
      chat: { id in
        let host = NativeSlot(frame: .zero)
        host.content =
          chat(id)?.makeView(in: context) ?? LoadingCaptionView(title: "Opening the session…")
        host.attachmentDidChange = { attached in
          if attached {
            tabs.quickViewSessionID = id
          } else if tabs.quickViewSessionID == id {
            tabs.quickViewSessionID = nil
          }
        }
        return host
      })
  }

  var workflowsReach: TasksAdapter.Workflows? {
    let offered = connection.pages?.offered
    guard offered?.workflows == true, let store = connection.workflows else { return nil }
    let destination = selectionBinding
    return TasksAdapter.Workflows(
      store: store, sharing: offered?.workflowSharing == true,
      openSession: { destination.wrappedValue = .session($0) })
  }
}
