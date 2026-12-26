public import CoreGraphics
public import Foundation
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
public func rng(_ location: Int, _ length: Int) -> NSRange {
  .init(location: location, length: length)
}
/// Polls `condition` on the main actor until it returns `true` or `seconds` elapses.
@MainActor public func waitUntil(
  _ condition: () throws -> Bool, seconds: Double = 10, stepMs: Int = 20
) async throws -> Bool {
  let deadline = Date(timeIntervalSinceNow: seconds)
  while try !condition(), Date() < deadline { try await Task.sleep(for: .milliseconds(stepMs)) }
  return try condition()
}
