import Foundation
import OmnigentCoreFFI
import OmnigentServices
import OmnigentStores
import OmnigentTestSupport
import OmnigentUIComponents
import Testing

@testable import OmnigentAppUI

/// Forking through the real core against a loopback server.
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
}

extension ForkFlowTests {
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

  @Test("The copy opens before launch finishes and a failed launch only opens that copy")
  func opensDuringLaunch() async throws {
    let gate = RouteGate()
    defer { gate.release() }
    let http = forkServer(
      fork: forked, launch: .json(#"{"detail":"Host busy"}"#, status: 409), launchGate: gate)
    let store = try await connectedForkStore(http)
    let flow = ForkFlow()
    let requests = ForkRequests(presentsBanners: true)
    await flow.begin(
      ForkContext(source: source(), upToResponseID: nil, kind: .session),
      requests: requests, makeStore: { store })
    let shown = Shown()
    let operation = Task {
      await flow.fork(
        agentID: "ag_clone", directory: "/work/project", start: true,
        open: { shown.opened.append($0) }, report: { shown.reports.append($0) })
    }
    try await eventually("the runner request") { gate.arrivals == 1 }
    #expect(shown.opened == ["conv_fork"])
    #expect(flow.viewState == nil)
    #expect(requests.notice == nil)
    gate.release()
    await operation.value
    #expect(shown.opened == ["conv_fork"])
    let notice = try #require(requests.notice)
    #expect(notice.kind == .failed)
    #expect(notice.banner.message.contains("Host busy"))
    #expect(notice.destination == "conv_fork")
    #expect(http.requests.filter { $0.url.hasSuffix("/fork") }.count == 1)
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

extension ForkFlowTests {
  @Test("A normal coding fork checks the path before writing and can be corrected in place")
  func ordinaryDirectory() async throws {
    let http = forkServer(fork: forked, launch: .json(#"{"runner_id":"runner_a"}"#))
    let store = try await connectedForkStore(http)
    let flow = ForkFlow()
    await flow.begin(ForkContext(source: source(), upToResponseID: nil, kind: .session)) { store }
    let shown = Shown()
    func submit(_ path: String) async {
      await flow.fork(
        agentID: "ag_clone", directory: path, start: true,
        open: { shown.opened.append($0) }, report: { shown.reports.append($0) })
    }
    await submit("relative")
    #expect(!http.requests.contains { $0.url.contains("/filesystem") })
    await submit("/missing")
    #expect(flow.viewState?.rejectedDirectory == "/missing")
    #expect(http.requests.allSatisfy { $0.method != "POST" })
    await submit("~/repo/")
    #expect(shown.opened == ["conv_fork"])
    let probes = http.requests.filter { $0.url.contains("/filesystem") }
    #expect(probes.count == 3)
    #expect(probes.allSatisfy { $0.url.contains("limit=1") })
    let launch = try #require(http.requests.last { $0.url.hasSuffix("/runners") })
    #expect(
      String(data: launch.body ?? Data(), encoding: .utf8)?.contains("/home/user/repo") == true)
  }

  @Test("Directory recovery checks the host path before cloning and always starts a valid copy")
  func recoveryChecksDirectory() async throws {
    let http = forkServer(fork: forked, launch: .json(#"{"runner_id":"runner_a"}"#))
    let store = try await connectedForkStore(http)
    let flow = ForkFlow()
    var original = source()
    original.configuration?.hostId = nil
    await flow.begin(ForkContext(source: original, upToResponseID: nil, kind: .anotherDirectory)) {
      store
    }
    let shown = Shown()
    func recover(_ path: String, host: String?, sandbox: Bool = false) async {
      var choice = ForkChoices(agentID: "ag_clone", directory: path, start: false, hostID: host)
      choice.isSandbox = sandbox
      await flow.fork(
        choice, open: { shown.opened.append($0) }, report: { shown.reports.append($0) })
    }
    await recover("/path", host: nil)
    #expect(flow.viewState?.errorMessage?.contains("no host") == true)
    await recover("/path", host: "host_a", sandbox: true)
    await recover("", host: "host_a")
    await recover("/path", host: "removed")
    #expect(http.requests.allSatisfy { !$0.url.contains("/filesystem") })
    await recover("/missing", host: "host_a")
    #expect(flow.viewState?.errorMessage?.contains("/missing") == true)
    #expect(http.requests.allSatisfy { $0.method != "POST" })
    await recover("~/repo", host: "host_a")
    #expect(shown.opened == ["conv_fork"])
    let launch = try #require(http.requests.last { $0.url.hasSuffix("/runners") })
    #expect(
      String(data: launch.body ?? Data(), encoding: .utf8)?.contains("/home/user/repo") == true)
  }

  @Test(
    "A cancelled directory check cannot submit after reopening the same form",
    arguments: [ForkViewState.Kind.anotherDirectory, .session])
  func cancelRecoveryCheck(kind: ForkViewState.Kind) async throws {
    let gate = RouteGate()
    defer { gate.release() }
    let http = forkServer(fork: forked, launch: .json("{}"), directoryGate: gate)
    let store = try await connectedForkStore(http)
    let flow = ForkFlow()
    let context = ForkContext(source: source(), upToResponseID: nil, kind: kind)
    await flow.begin(context) { store }
    let shown = Shown()
    func recover() async {
      await flow.fork(
        agentID: "ag_clone", directory: "/home/user/repo", start: true,
        open: { shown.opened.append($0) }, report: { shown.reports.append($0) })
    }
    let first = Task { await recover() }
    try await eventually("the directory probe") { gate.arrivals == 1 }
    await recover()
    #expect(gate.arrivals == 1)
    flow.cancel()
    await flow.begin(context) { store }
    gate.release()
    await first.value
    #expect(flow.context == context)
    #expect(shown.opened.isEmpty)
    #expect(http.requests.allSatisfy { $0.method != "POST" })
  }
}

// MARK: - Server Fixture

/// A loopback server that answers the fork routes; `launch` answers starting the fork.
nonisolated func forkServer(
  fork: HttpResponse, launch: HttpResponse, gate: RouteGate? = nil,
  directoryGate: RouteGate? = nil, launchGate: RouteGate? = nil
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
    case "/v1/hosts/host_a/runners":
      await launchGate?.pass()
      return launch
    default: return await forkDirectory(request.url, gate: directoryGate)
    }
  }
}

nonisolated private func forkDirectory(_ url: String, gate: RouteGate?) async -> HttpResponse {
  switch URLComponents(string: url)?.path {
  case "/v1/hosts/host_a/filesystem":
    return .json(
      #"{"data":[{"name":"repo","path":"/home/user/repo","type":"directory"}],"has_more":false}"#)
  case "/v1/hosts/host_a/filesystem/home/user/repo", "/v1/hosts/host_a/filesystem/work/project":
    await gate?.pass()
    return .json(#"{"data":[],"has_more":false}"#)
  default: return .json(#"{"detail":"not found"}"#, status: 404)
  }
}

extension ForkFlowTests {
  var forked: HttpResponse {
    .json(
      #"{"id":"conv_fork","status":"idle","created_at":5,"permission_level":4}"#, status: 201)
  }

  @MainActor
  func connectedForkStore(_ http: FakeHttpTransport) async throws -> ForkStore {
    let core = try ClientCore(
      http: http, streams: FakeEventStreamTransport(), sockets: FakeWebSocketTransport(),
      clock: SystemClock(), scheduler: TaskScheduler(), secureStore: InMemorySecureStore(),
      entropy: FixedEntropySource(),
      config: HostConfig(urlPolicy: .development, oidcRedirect: .none))
    let connection = ConnectionStore(core: core)
    await connection.connect(serverURL: "http://127.0.0.1:6767")
    #expect(connection.isSignedIn, "phase: \(connection.phase)")
    return try #require(connection.makeForkStore())
  }

  func source() -> OmnigentCoreFFI.SessionSummary {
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
  final class Shown {
    var viewer = "local"
    var opened: [String] = []
    var reports: [String] = []
  }
}
