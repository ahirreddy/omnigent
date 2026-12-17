import Foundation
import OmnigentCoreFFI
import OmnigentServices
import OmnigentStores
import OmnigentTestSupport
import Testing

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
