public import os

/// Signposts around the apps' hot paths, shared by macOS and iOS.
public enum PerformanceSignposts {
  /// The signposts' subsystem.
  public static let subsystem = "ai.omnigent.performance"
  /// The transcript: folding rows into turns, paced row updates, markdown parsing.
  public static let transcript = OSSignposter(subsystem: subsystem, category: "transcript")

  /// Runs `body` inside a signposted interval.
  public static func measure<Result>(
    _ signposter: OSSignposter, _ name: StaticString, _ body: () throws -> Result
  ) rethrows -> Result {
    let state = signposter.beginInterval(name)
    defer { signposter.endInterval(name, state) }
    return try body()
  }
}
