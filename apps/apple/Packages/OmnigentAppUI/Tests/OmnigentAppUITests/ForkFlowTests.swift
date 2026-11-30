import Foundation
import OmnigentCoreFFI
import OmnigentServices
import OmnigentStores
import OmnigentTestSupport
import OmnigentUIComponents
import Testing

@testable import OmnigentAppUI

/// A loopback server that answers the fork routes; `launch` answers starting the fork.
nonisolated private func forkServer(
  fork: HttpResponse, launch: HttpResponse, gate: RouteGate? = nil
) -> FakeHttpTransport {
  FakeHttpTransport { request throws(TransportError) in
    switch URLComponents(string: request.url)?.path ?? "" {
    case "/.well-known/omnigent.json": return .json(ManifestFixtures.localNoAuth)
    case "/v1/info": return .json(#"{"single_user":true,"accounts_enabled":false}"#)
    case "/v1/me": return .json(#"{"user_id":"local"}"#)
    case "/v1/sessions": return .json(#"{"data":[],"has_more":false}"#)
    case "/v1/hosts":
      return .json(#"{"hosts":[{"host_id":"host_a","name":"Mac","status":"online"}]}"#)
    case "/v1/agents": return .json(#"{"data":[],"has_more":false}"#)
    case "/v1/sessions/conv_src/fork":
      await gate?.pass()
      return fork
    case "/v1/hosts/host_a/runners": return launch
    default: return .json(#"{"detail":"not found"}"#, status: 404)
    }
  }
}

private let forked = HttpResponse.json(
  #"{"id":"conv_fork","status":"idle","created_at":5,"permission_level":4}"#, status: 201)

@MainActor
private func connectedForkStore(_ http: FakeHttpTransport) async throws -> ForkStore {
  let core = try ClientCore(
    http: http, streams: FakeEventStreamTransport(), sockets: FakeWebSocketTransport(),
    clock: SystemClock(), scheduler: TaskScheduler(), secureStore: InMemorySecureStore(),
    entropy: FixedEntropySource(), config: HostConfig(urlPolicy: .development, oidcRedirect: .none))
  let connection = ConnectionStore(core: core)
  await connection.connect(serverURL: "http://127.0.0.1:6767")
  #expect(connection.isSignedIn, "phase: \(connection.phase)")
  return try #require(connection.makeForkStore())
}

private func source() -> OmnigentCoreFFI.SessionSummary {
  OmnigentCoreFFI.SessionSummary(
    id: "conv_src", title: "Plan", preview: "", status: .idle, isReadOnly: false,
    updatedAt: 1, workspace: "/work/project", agentName: "codex-native-ui",
    isPinned: false, isArchived: false, permissionLevel: 4, failureMessage: nil,
    canRename: true, canPin: true, canArchive: true,
    configuration: SessionConfiguration(
      agentId: "ag_clone", harness: "codex-native", wrapper: nil, modelOverride: nil,
      baseModel: nil, effort: nil, modelReported: nil, effortReported: nil, models: [],
      hostId: "host_a", hostOnline: true, runnerOnline: true, runnerBound: true,
      hostResumable: nil, parentId: nil, routingMode: nil))
}

/// What the flow asked the app to show.
@MainActor
private final class Shown {
  var viewer = "local"
  var opened: [String] = []
  var reports: [String] = []
}

/// The fork sheet's flow over a real core and a loopback server: what the hover action's sheet
/// does after the user picks Fork.
@MainActor
@Suite("Fork flow")
struct ForkFlowTests {
  @Test("A detached clone reports its outcome without changing sessions", arguments: [true, false])
  func detachedOutcome(succeeds: Bool) async throws {
    let gate = RouteGate()
    defer { gate.release() }
    let result = succeeds ? forked : .json(#"{"detail":"Missing response"}"#, status: 400)
    let store = try await connectedForkStore(
      forkServer(fork: result, launch: .json("{}"), gate: gate))
    let flow = ForkFlow()
    let requests = flow.requests
    let context = ForkContext(source: source(), upToResponseID: nil, kind: .session)
    await flow.begin(context) { store }
    let shown = Shown()
    let task = Task {
      await flow.fork(
        agentID: "ag_clone", directory: "", start: false,
        open: { shown.opened.append($0) }, report: { shown.reports.append($0) })
    }
    try await eventually("the fork reaches the host") { gate.arrivals == 1 }
    flow.sheet = nil
    #expect(requests.notice?.kind == .creating)
    gate.release()
    await task.value
    #expect(shown.opened.isEmpty)
    #expect(shown.reports.isEmpty)
    let notice = try #require(requests.notice)
    if succeeds {
      #expect(notice.banner.message == "Session created")
      #expect(notice.banner.actionTitle == "Open")
      requests.open(notice.banner) { shown.opened.append($0) }
      requests.open(notice.banner) { shown.opened.append($0) }
      #expect(shown.opened == ["conv_fork"])
    } else {
      #expect(notice.kind == .failed)
      #expect(notice.banner.message.contains("Missing response"))
      #expect(notice.banner.actionTitle == nil)
      requests.dismiss(notice.banner)
    }
    #expect(requests.notice == nil)
  }

  @Test(
    "A reopened sheet reattaches across entry points without restarting the clone",
    arguments: [true, false])
  func reattachesToSameCutoff(succeeds: Bool) async throws {
    let gate = RouteGate()
    defer { gate.release() }
    let response = succeeds ? forked : .json(#"{"detail":"No such response"}"#, status: 400)
    let store = try await connectedForkStore(
      forkServer(fork: response, launch: .json("{}"), gate: gate))
    let original = ForkFlow()
    let context = ForkContext(
      source: source(), upToResponseID: "resp_a", kind: .fromMessage(rowID: "row_a"))
    await original.begin(context) { store }
    let old = Shown()
    let operation = Task {
      await original.fork(
        agentID: "ag_clone", directory: "", start: false,
        open: { old.opened.append($0) }, report: { old.reports.append($0) })
    }
    try await eventually("the first submission") { gate.arrivals == 1 }
    let disappeared = original.actions(open: { _ in }, report: { _ in }).disappeared
    disappeared?()
    #expect(original.context == nil)
    let requests = original.requests
    let new = Shown()
    let other = ForkFlow()
    await other.begin(
      context, requests: requests,
      route: ForkResultRoute(open: { new.opened.append($0) }, report: { new.reports.append($0) }),
      makeStore: {
        Issue.record("A reattached form created a second store")
        return nil
      })
    #expect(other.viewState?.isForking == true)
    #expect(requests.notice == nil)
    await other.fork(
      agentID: "ag_clone", directory: "", start: false, open: { _ in }, report: { _ in })
    disappeared?()
    gate.release()
    await operation.value
    #expect(gate.arrivals == 1)
    #expect(old.opened.isEmpty)
    if succeeds {
      #expect(new.opened == ["conv_fork"])
      #expect(other.viewState == nil)
    } else {
      #expect(new.opened.isEmpty)
      #expect(other.viewState?.errorMessage == "No such response")
    }
    #expect(requests.notice == nil)
  }

  @Test("Two open forms share one submitted fork and report a failed start to the visible one")
  func concurrentForms() async throws {
    let gate = RouteGate()
    defer { gate.release() }
    let host = forkServer(
      fork: forked, launch: .json(#"{"detail":"Host busy"}"#, status: 409), gate: gate)
    let store = try await connectedForkStore(host)
    let otherStore = try await connectedForkStore(host)
    let first = ForkFlow()
    let second = ForkFlow()
    let context = ForkContext(source: source(), upToResponseID: nil, kind: .session)
    await first.begin(context) { store }
    await second.begin(context, requests: first.requests) { otherStore }
    let old = Shown()
    let visible = Shown()
    let sent = Task {
      await first.fork(
        agentID: "ag_clone", directory: "/work/project", start: true,
        open: { old.opened.append($0) }, report: { old.reports.append($0) })
    }
    try await eventually("the submitted clone") { gate.arrivals == 1 }
    let joining = Task {
      await second.fork(
        agentID: "ag_clone", directory: "/work/project", start: true,
        open: { visible.opened.append($0) }, report: { visible.reports.append($0) })
    }
    try await eventually("the second form joins or submits") {
      second.store === store || gate.arrivals > 1
    }
    #expect(first.context == nil)
    #expect(second.viewState?.isForking == true)
    gate.release()
    await joining.value
    await sent.value
    #expect(gate.arrivals == 1)
    #expect(old.opened.isEmpty)
    #expect(old.reports.isEmpty)
    #expect(visible.opened == ["conv_fork"])
    #expect(visible.reports == ["The fork was created but did not start: Host busy"])
  }

  @Test("Reopening a detached clone after a lost receipt preserves its retry warning")
  func detachedUncertainReceipt() async throws {
    let gate = RouteGate()
    defer { gate.release() }
    let store = try await connectedForkStore(
      forkServer(fork: .json("{}", status: 502), launch: .json("{}"), gate: gate))
    let flow = ForkFlow()
    let context = ForkContext(source: source(), upToResponseID: nil, kind: .session)
    await flow.begin(context) { store }
    let sent = Task {
      await flow.fork(
        agentID: "ag_clone", directory: "", start: false,
        open: { _ in Issue.record("An unconfirmed clone opened") }, report: { _ in })
    }
    try await eventually("the clone is underway") { gate.arrivals == 1 }
    flow.cancel()
    gate.release()
    await sent.value
    let warning = try #require(store.errorMessage)
    #expect(flow.requests.notice?.banner.message == warning)
    await flow.begin(context) {
      Issue.record("The same clone lost its receipt warning")
      return nil
    }
    #expect(flow.viewState?.errorMessage == warning)
    #expect(!store.canFork)
    flow.cancel()
    #expect(store.canFork)
    #expect(gate.arrivals == 1)
  }

  @Test("Another form stays open and a clone can only be opened in its originating account")
  func replacementAndViewer() async throws {
    let gate = RouteGate()
    defer { gate.release() }
    let store = try await connectedForkStore(
      forkServer(fork: forked, launch: .json("{}"), gate: gate))
    let otherStore = try await connectedForkStore(forkServer(fork: forked, launch: .json("{}")))
    let flow = ForkFlow()
    let viewer = Shown()
    let requests = ForkRequests { viewer.viewer }
    let originalSource = source()
    let whole = ForkContext(source: originalSource, upToResponseID: nil, kind: .session)
    await flow.begin(whole, requests: requests) { store }
    let operation = Task {
      await flow.fork(
        agentID: "ag_clone", directory: "", start: false,
        open: { viewer.opened.append($0) }, report: { viewer.reports.append($0) })
    }
    try await eventually("the whole-session clone") { gate.arrivals == 1 }
    let recover = ForkContext(source: originalSource, upToResponseID: nil, kind: .anotherDirectory)
    await flow.begin(recover, requests: requests) { otherStore }
    #expect(flow.store === otherStore)
    #expect(requests.notice?.kind == .creating)
    gate.release()
    await operation.value
    #expect(flow.context == recover)
    #expect(viewer.opened.isEmpty)
    let completion = try #require(requests.notice?.banner)
    viewer.viewer = "other"
    #expect(requests.notice == nil)
    #expect(flow.viewState == nil)
    requests.open(completion) { viewer.opened.append($0) }
    #expect(viewer.opened.isEmpty)
    viewer.viewer = "local"
    requests.open(completion) { viewer.opened.append($0) }
    #expect(viewer.opened == ["conv_fork"])
  }

  @Test("A fork from a message opens the new session and closes the sheet")
  func opensTheFork() async throws {
    let store = try await connectedForkStore(
      forkServer(fork: forked, launch: .json("{}", status: 404)))
    let flow = ForkFlow()
    await flow.begin(
      ForkContext(source: source(), upToResponseID: "resp_2", kind: .fromMessage(rowID: "item_a")),
      makeStore: { store })
    #expect(flow.viewState?.title == "Fork from this response")

    let shown = Shown()
    await flow.fork(
      agentID: "ag_clone", directory: "/work/project", start: false,
      open: { shown.opened.append($0) }, report: { shown.reports.append($0) })

    #expect(shown.opened == ["conv_fork"])
    #expect(shown.reports.isEmpty)
    #expect(flow.viewState == nil, "the sheet stays open after the fork exists")
  }

  @Test("A fork that cannot start still opens, and the failure is reported outside the sheet")
  func reportsAFailedStart() async throws {
    let store = try await connectedForkStore(
      forkServer(fork: forked, launch: .json(#"{"detail":"Host is busy"}"#, status: 409)))
    let flow = ForkFlow()
    await flow.begin(
      ForkContext(source: source(), upToResponseID: "resp_2", kind: .fromMessage(rowID: "item_a")),
      makeStore: { store })

    let shown = Shown()
    await flow.fork(
      agentID: "ag_clone", directory: "/work/project", start: true,
      open: { shown.opened.append($0) }, report: { shown.reports.append($0) })

    #expect(shown.opened == ["conv_fork"])
    #expect(shown.reports == ["The fork was created but did not start: Host is busy"])
  }

  @Test("A refused fork opens nothing and keeps the sheet with the server's reason")
  func keepsTheSheetOnRefusal() async throws {
    let store = try await connectedForkStore(
      forkServer(
        fork: .json(#"{"error":{"message":"No such response"}}"#, status: 400),
        launch: .json("{}", status: 404)))
    let flow = ForkFlow()
    await flow.begin(
      ForkContext(source: source(), upToResponseID: "resp_2", kind: .fromMessage(rowID: "item_a")),
      makeStore: { store })

    let shown = Shown()
    await flow.fork(
      agentID: "ag_clone", directory: "/work/project", start: false,
      open: { shown.opened.append($0) }, report: { shown.reports.append($0) })

    #expect(shown.opened.isEmpty)
    #expect(flow.viewState?.errorMessage == "No such response")
  }
}
