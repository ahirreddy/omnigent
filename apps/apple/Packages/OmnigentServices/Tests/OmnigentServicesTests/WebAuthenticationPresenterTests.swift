import AuthenticationServices
import Foundation
import Testing

@testable import OmnigentServices

@MainActor
private final class FakeSignInSession: WebAuthenticationSessionRunning {
  var presentationContextProvider: (any ASWebAuthenticationPresentationContextProviding)?
  var prefersEphemeralWebBrowserSession = false
  let complete: @Sendable (URL?, (any Error)?) -> Void
  var startsSuccessfully = true
  var onStart: (@MainActor (FakeSignInSession) -> Void)?
  private(set) var cancelCount = 0

  init(complete: @escaping @Sendable (URL?, (any Error)?) -> Void) { self.complete = complete }

  func start() -> Bool {
    onStart?(self)
    return startsSuccessfully
  }

  func cancel() { cancelCount += 1 }
}

@MainActor
private final class FakeSessionFactory {
  private(set) var sessions: [FakeSignInSession] = []
  var configure: (@MainActor (FakeSignInSession) -> Void)?

  func make(
    url: URL, callback: WebAuthenticationCallback,
    completion: @escaping @Sendable (URL?, (any Error)?) -> Void
  ) -> any WebAuthenticationSessionRunning {
    let session = FakeSignInSession(complete: completion)
    configure?(session)
    sessions.append(session)
    return session
  }
}

@MainActor
private final class FixedAnchorProvider: WebAuthenticationAnchorProviding {
  let anchor = ASPresentationAnchor()
  func presentationAnchor() -> ASPresentationAnchor? { anchor }
}

@MainActor
@Suite("Web sign-in") struct WebAuthenticationPresenterTests {
  private let page = URL(filePath: "/authorize")
  private let scheme = WebAuthenticationCallback.customScheme("ai.omnigent")

  private func callbackURL() throws -> URL { try #require(URL(string: "ai.omnigent:/cb?code=1")) }

  @Test("Returns callback URL and forwards ephemeral flag")
  func succeedsAndForwardsEphemeral() async throws {
    let expected = try callbackURL()
    let factory = FakeSessionFactory()
    factory.configure = { session in session.onStart = { $0.complete(expected, nil) } }
    let result = try await WebAuthenticationPresenter(makeSession: factory.make).authenticate(
      url: page, callback: scheme, prefersEphemeralSession: true,
      anchorProvider: FixedAnchorProvider())
    #expect(result == expected)
    #expect(factory.sessions.first?.prefersEphemeralWebBrowserSession == true)
  }

  @Test("Reports start failures and dismissals and allows subsequent sign-ins")
  func startFailureAndDismissal() async throws {
    let factory = FakeSessionFactory()
    factory.configure = { $0.startsSuccessfully = false }
    let presenter = WebAuthenticationPresenter(makeSession: factory.make)

    await #expect(
      throws: WebAuthenticationError.failed(message: "The sign-in session could not start.")
    ) {
      _ = try await presenter.authenticate(
        url: page, callback: scheme, anchorProvider: FixedAnchorProvider())
    }

    factory.configure = { session in
      session.onStart = { $0.complete(nil, ASWebAuthenticationSessionError(.canceledLogin)) }
    }
    await #expect(throws: WebAuthenticationError.cancelled) {
      _ = try await presenter.authenticate(
        url: page, callback: scheme, anchorProvider: FixedAnchorProvider())
    }
  }

  @Test("Refuses concurrent sign-ins and cleans up on task cancellation")
  func concurrencyAndCancellation() async throws {
    let factory = FakeSessionFactory()
    let presenter = WebAuthenticationPresenter(makeSession: factory.make)
    let provider = FixedAnchorProvider()
    let page = page
    let scheme = scheme
    let first = Task {
      try await presenter.authenticate(url: page, callback: scheme, anchorProvider: provider)
    }
    while factory.sessions.isEmpty { await Task.yield() }

    await #expect(
      throws: WebAuthenticationError.failed(message: "A sign-in is already in progress.")
    ) {
      _ = try await presenter.authenticate(url: page, callback: scheme, anchorProvider: provider)
    }

    first.cancel()
    await #expect(throws: WebAuthenticationError.cancelled) { _ = try await first.value }
    #expect(factory.sessions.first?.cancelCount == 1)

    let expected = try callbackURL()
    factory.configure = { session in session.onStart = { $0.complete(expected, nil) } }
    #expect(
      try await presenter.authenticate(url: page, callback: scheme, anchorProvider: provider)
        == expected)
  }
}
