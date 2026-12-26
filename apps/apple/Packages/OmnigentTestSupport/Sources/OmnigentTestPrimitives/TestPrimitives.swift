public import CoreGraphics
public import Foundation
import Synchronization
public import Testing

/// Asserts that every flag in `flags` is `true`, reporting failures at `loc`.
public func chk(_ flags: Bool..., loc: SourceLocation = #_sourceLocation) {
  for flag in flags { #expect(flag, sourceLocation: loc) }
}
/// Unwraps `value` or fails the test at `loc`.
public func req<Val>(
  _ value: Val?, _ comment: Comment? = nil, loc: SourceLocation = #_sourceLocation
) throws -> Val { try #require(value, comment, sourceLocation: loc) }
/// Parses `text` as a `URL` or fails the test at `loc`.
public func reqURL(_ text: String, loc: SourceLocation = #_sourceLocation) throws -> URL {
  try req(URL(string: text), loc: loc)
}
/// Returns whether evaluating `action` throws an error of type `kind`.
public func bad<Err: Error, Out>(
  _ kind: Err.Type, _ action: @autoclosure () throws -> Out
) -> Bool {
  if case .failure(let err) = Result(catching: action) { err is Err } else { false }
}
/// Returns whether evaluating `action` throws an error equal to `expected`.
public func bad<Err: Error & Equatable, Out>(
  _ expected: Err, _ action: @autoclosure () throws -> Out
) -> Bool {
  if case .failure(let got) = Result(catching: action) { (got as? Err) == expected } else { false }
}
/// Returns whether evaluating `action` throws any error.
public func bad<Out>(_ action: @autoclosure () throws -> Out) -> Bool {
  if case .failure = Result(catching: action) { true } else { false }
}
/// Asserts that async `action` throws an error of type `kind`, reporting failures at `loc`.
public func abad<Err: Error, Out>(
  _ kind: Err.Type, loc: SourceLocation = #_sourceLocation, _ action: () async throws -> Out
) async { await #expect(throws: kind, sourceLocation: loc) { _ = try await action() } }
/// Asserts that async `action` throws an error equal to `expected`, reporting failures at `loc`.
public func abad<Err: Error & Equatable, Out>(
  _ expected: Err, loc: SourceLocation = #_sourceLocation, _ action: () async throws -> Out
) async { await #expect(throws: expected, sourceLocation: loc) { _ = try await action() } }
/// Constructs a `CGSize`.
public func dim(_ width: CGFloat, _ height: CGFloat) -> CGSize {
  .init(width: width, height: height)
}
/// Constructs a `CGPoint`.
public func pos(_ xPos: CGFloat, _ yPos: CGFloat) -> CGPoint { .init(x: xPos, y: yPos) }
/// Constructs a `CGRect`.
public func box(_ xPos: CGFloat, _ yPos: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
  .init(x: xPos, y: yPos, width: width, height: height)
}
/// Constructs an `NSRange`.
public func rng(_ location: Int, _ length: Int = 0) -> NSRange {
  .init(location: location, length: length)
}
/// Runs `configure` on `value` and returns `value`.
@discardableResult public func applying<Val>(
  _ value: Val, _ configure: (Val) throws -> Void
) rethrows -> Val {
  try configure(value)
  return value
}
/// Returns a copy of `value` mutated by `edit`.
public func modifying<Val>(
  _ value: Val, _ edit: (inout Val) throws -> Void
) rethrows -> Val {
  var copy = value
  try edit(&copy)
  return copy
}
/// Polls `condition` until it returns `true` or `seconds` elapses.
@discardableResult public func waitUntil(
  _ condition: () throws -> Bool, seconds: Double = 10, stepMs: Int = 20
) async throws -> Bool {
  let deadline = ContinuousClock.now + .seconds(seconds)
  while try !condition(), ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(stepMs))
  }
  return try condition()
}
/// Polls `condition` until it returns `true` or `timeout` elapses, without throwing.
@discardableResult public func eventually(
  timeout: Duration = .seconds(5), step: Duration = .milliseconds(10), _ condition: () -> Bool
) async -> Bool {
  let deadline = ContinuousClock.now + timeout
  while !condition(), ContinuousClock.now < deadline {
    guard (try? await Task.sleep(for: step)) != nil else { break }
  }
  return condition()
}
/// Polls `condition` until it returns `true`, or records a timeout failure at `loc`.
public func waitFor(
  timeout: Duration = .seconds(10), step: Duration = .milliseconds(5),
  loc: SourceLocation = #_sourceLocation, _ condition: () -> Bool
) async throws {
  let deadline = ContinuousClock.now + timeout
  while !condition() {
    if ContinuousClock.now >= deadline {
      Issue.record("timed out", sourceLocation: loc)
      return
    }
    try await Task.sleep(for: step)
  }
}

private let cleanupState = Mutex<(suites: [String], dirs: [URL])>(([], []))
private let registerExitCleanup: Void = {
  atexit {
    let items = cleanupState.withLock { $0 }
    for name in items.suites { UserDefaults.standard.removePersistentDomain(forName: name) }
    for dir in items.dirs { try? FileManager.default.removeItem(at: dir) }
  }
}()

/// Returns an isolated `UserDefaults` suite cleaned up on process exit.
public func isolatedDefaults(
  _ prefix: String = "omnigent-tests", loc: SourceLocation = #_sourceLocation
) throws -> UserDefaults {
  _ = registerExitCleanup
  let name = "\(prefix)-\(UUID().uuidString)"
  let defs = try req(UserDefaults(suiteName: name), "could not create defaults suite", loc: loc)
  defs.removePersistentDomain(forName: name)
  cleanupState.withLock { $0.suites.append(name) }
  return defs
}
/// Alias for ``isolatedDefaults(_:loc:)``.
public func scratchDefaults(loc: SourceLocation = #_sourceLocation) throws -> UserDefaults {
  try isolatedDefaults(loc: loc)
}
/// Runs `body` with an isolated `UserDefaults` suite removed on exit.
public func withDefaults<Out>(
  _ prefix: String = "omnigent-tests", loc: SourceLocation = #_sourceLocation,
  _ body: (UserDefaults) throws -> Out
) throws -> Out {
  let suite = "\(prefix)-\(UUID().uuidString)"
  let defs = try req(UserDefaults(suiteName: suite), "could not create defaults suite", loc: loc)
  defs.removePersistentDomain(forName: suite)
  defer { defs.removePersistentDomain(forName: suite) }
  return try body(defs)
}
/// Async variant of ``withDefaults(_:loc:_:)``.
public func withDefaults<Out>(
  _ prefix: String = "omnigent-tests", loc: SourceLocation = #_sourceLocation,
  _ body: (UserDefaults) async throws -> Out
) async throws -> Out {
  let suite = "\(prefix)-\(UUID().uuidString)"
  let defs = try req(UserDefaults(suiteName: suite), "could not create defaults suite", loc: loc)
  defs.removePersistentDomain(forName: suite)
  defer { defs.removePersistentDomain(forName: suite) }
  return try await body(defs)
}
/// Runs `body` with a fresh temporary directory path removed on exit.
public func withTempDir<Out>(_ prefix: String = "omnigent", _ body: (URL) throws -> Out) rethrows
  -> Out
{
  let dir = FileManager.default.temporaryDirectory.appending(
    path: "\(prefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
  defer { try? FileManager.default.removeItem(at: dir) }
  return try body(dir)
}
/// Async variant of ``withTempDir(_:_:)``.
public func withTempDir<Out>(_ prefix: String = "omnigent", _ body: (URL) async throws -> Out)
  async rethrows -> Out
{
  let dir = FileManager.default.temporaryDirectory.appending(
    path: "\(prefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
  defer { try? FileManager.default.removeItem(at: dir) }
  return try await body(dir)
}
/// Creates a temporary directory on disk and removes it on process exit.
public func makeTempDir(_ prefix: String = "omnigent") throws -> URL {
  _ = registerExitCleanup
  let dir = FileManager.default.temporaryDirectory.appending(
    path: "\(prefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  cleanupState.withLock { $0.dirs.append(dir) }
  return dir
}
/// A created temporary directory removed automatically when deallocated.
public final class TempDir: Sendable {
  /// The directory URL on disk.
  public let url: URL
  /// Creates a fresh directory under the system temporary directory.
  public init(_ prefix: String = "omnigent") throws {
    let dir = FileManager.default.temporaryDirectory.appending(
      path: "\(prefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    url = dir
  }
  deinit { try? FileManager.default.removeItem(at: url) }
}
