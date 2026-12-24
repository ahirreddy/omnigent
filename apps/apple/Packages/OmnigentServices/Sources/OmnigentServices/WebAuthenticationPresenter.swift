public import AuthenticationServices
public import Foundation
import Synchronization

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Supplies the window that the sign-in sheet attaches to.
@MainActor
public protocol WebAuthenticationAnchorProviding: AnyObject {
  func presentationAnchor() -> ASPresentationAnchor?
}

/// The callback forms `ASWebAuthenticationSession` can receive.
public enum WebAuthenticationCallback: Sendable, Equatable {
  case customScheme(String)
  case https(host: String, path: String)
}

/// Why an interactive sign-in did not produce a callback.
public enum WebAuthenticationError: Error, Sendable, Equatable {
  case cancelled
  case failed(message: String)
}

private typealias OutcomeContinuation = CheckedContinuation<
  Result<URL, WebAuthenticationError>, Never
>

@MainActor
protocol WebAuthenticationSessionRunning: AnyObject {
  var presentationContextProvider: (any ASWebAuthenticationPresentationContextProviding)? {
    get set
  }
  var prefersEphemeralWebBrowserSession: Bool { get set }
  func start() -> Bool
  func cancel()
}

extension ASWebAuthenticationSession: WebAuthenticationSessionRunning {}

/// Runs an `ASWebAuthenticationSession` for OIDC sign-in and returns its callback URL.
@MainActor
public final class WebAuthenticationPresenter {
  typealias SessionFactory =
    @MainActor (
      URL, WebAuthenticationCallback, @escaping @Sendable (URL?, (any Error)?) -> Void
    ) -> any WebAuthenticationSessionRunning

  private let makeSession: SessionFactory
  private var activeSession: (any WebAuthenticationSessionRunning)?
  private var presentationContext: SignInPresentationContext?

  /// Creates a presenter.
  public convenience init() { self.init(makeSession: Self.makeSystemSession) }

  init(makeSession: @escaping SessionFactory) { self.makeSession = makeSession }

  static func makeSystemSession(
    url: URL, callback: WebAuthenticationCallback,
    completion: @escaping @Sendable (URL?, (any Error)?) -> Void
  ) -> any WebAuthenticationSessionRunning {
    let sessionCallback: ASWebAuthenticationSession.Callback =
      switch callback {
      case .customScheme(let scheme): .customScheme(scheme)
      case .https(let host, let path): .https(host: host, path: path)
      }
    return ASWebAuthenticationSession(
      url: url, callback: sessionCallback, completionHandler: completion)
  }

  /// Presents the sign-in page and waits for the callback.
  public func authenticate(
    url: URL, callback: WebAuthenticationCallback, prefersEphemeralSession: Bool = false,
    anchorProvider: any WebAuthenticationAnchorProviding
  ) async throws(WebAuthenticationError) -> URL {
    guard activeSession == nil else {
      throw .failed(message: "A sign-in is already in progress.")
    }
    guard let anchor = anchorProvider.presentationAnchor() else {
      throw .failed(message: "No window is available to present the sign-in sheet.")
    }
    let context = SignInPresentationContext(anchor: anchor)
    presentationContext = context
    defer {
      activeSession = nil
      presentationContext = nil
    }
    let waiter = OutcomeWaiter()
    let outcome = await withTaskCancellationHandler {
      await withCheckedContinuation { (continuation: OutcomeContinuation) in
        guard waiter.wait(continuation) else { return }
        let session = makeSession(url, callback) { @Sendable callbackURL, error in
          // The completion's queue is undocumented, so it must not assume the main actor.
          waiter.resume(returning: Self.outcome(callbackURL: callbackURL, error: error))
        }
        session.presentationContextProvider = context
        session.prefersEphemeralWebBrowserSession = prefersEphemeralSession
        activeSession = session
        if !session.start() {
          waiter.resume(
            returning: .failure(.failed(message: "The sign-in session could not start.")))
        }
      }
    } onCancel: {
      waiter.resume(returning: .failure(.cancelled))
    }
    if Task.isCancelled { activeSession?.cancel() }
    return try outcome.get()
  }

  nonisolated static func outcome(
    callbackURL: URL?, error: (any Error)?
  ) -> Result<URL, WebAuthenticationError> {
    if let error {
      if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin {
        return .failure(.cancelled)
      }
      return .failure(.failed(message: error.localizedDescription))
    }
    guard let callbackURL else {
      return .failure(.failed(message: "The sign-in session ended without a callback URL."))
    }
    return .success(callbackURL)
  }
}

@MainActor
private final class SignInPresentationContext: NSObject,
  ASWebAuthenticationPresentationContextProviding
{
  private let anchor: ASPresentationAnchor
  init(anchor: ASPresentationAnchor) { self.anchor = anchor }
  func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
    anchor
  }
}

private final class OutcomeWaiter: Sendable {
  private struct State {
    var continuation: OutcomeContinuation?
    var early: Result<URL, WebAuthenticationError>?
    var resumed = false
  }

  private let state = Mutex(State())

  func wait(_ continuation: OutcomeContinuation) -> Bool {
    let early = state.withLock { state -> Result<URL, WebAuthenticationError>? in
      if let early = state.early {
        state.resumed = true
        return early
      }
      state.continuation = continuation
      return nil
    }
    if let early {
      continuation.resume(returning: early)
      return false
    }
    return true
  }

  func resume(returning outcome: Result<URL, WebAuthenticationError>) {
    let waiting = state.withLock { state -> OutcomeContinuation? in
      guard !state.resumed else { return nil }
      guard let continuation = state.continuation else {
        if state.early == nil { state.early = outcome }
        return nil
      }
      state.resumed = true
      state.continuation = nil
      return continuation
    }
    waiting?.resume(returning: outcome)
  }
}

/// Presents from the app's key window.
@MainActor
public final class KeyWindowAnchorProvider: WebAuthenticationAnchorProviding {
  /// Creates a provider.
  public init() {}

  /// The key window, or the main window on macOS when no window is key.
  public func presentationAnchor() -> ASPresentationAnchor? {
    #if os(macOS)
      NSApplication.shared.keyWindow ?? NSApplication.shared.mainWindow
    #else
      UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first { $0.isKeyWindow }
    #endif
  }
}
