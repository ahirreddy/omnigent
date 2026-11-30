import Foundation
import OmnigentCoreFFI
import OmnigentTestSupport

/// A loopback server that answers the fork routes; `launch` answers starting the fork.
nonisolated func forkServer(
  fork: HttpResponse, launch: HttpResponse, gate: RouteGate? = nil, directoryGate: RouteGate? = nil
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
    default: return await forkDirectory(request.url, gate: directoryGate)
    }
  }
}

nonisolated private func forkDirectory(_ url: String, gate: RouteGate?) async -> HttpResponse {
  switch URLComponents(string: url)?.path {
  case "/v1/hosts/host_a/filesystem":
    return .json(
      #"{"data":[{"name":"repo","path":"/home/user/repo","type":"directory"}],"has_more":false}"#)
  case "/v1/hosts/host_a/filesystem/home/user/repo":
    await gate?.pass()
    return .json(#"{"data":[],"has_more":false}"#)
  default: return .json(#"{"detail":"not found"}"#, status: 404)
  }
}
