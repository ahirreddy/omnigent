import Foundation

/// A repeated job name can refer to different pages; providers can also repeat the same check.
nonisolated enum PullRequestCheckRow: Hashable, Sendable {
  case group(PullRequestCheckGroup.Bucket)
  case run(PullRequestCheckGroup.Bucket, PullRequestCheckGroup.Run, occurrence: Int)

  var bucket: PullRequestCheckGroup.Bucket {
    switch self {
    case .group(let bucket), .run(let bucket, _, _): bucket
    }
  }

  var job: PullRequestCheckGroup.Run? {
    guard case .run(_, let run, _) = self else { return nil }
    return run
  }

  static func visible(
    in groups: [PullRequestCheckGroup], expanded: Set<PullRequestCheckGroup.Bucket>
  ) -> [Self] {
    groups.flatMap { group in
      [.group(group.bucket)] + (expanded.contains(group.bucket) ? jobs(in: group) : [])
    }
  }

  static func jobs(in group: PullRequestCheckGroup) -> [Self] {
    var occurrences: [PullRequestCheckGroup.Run: Int] = [:]
    return group.runs.map { run in
      let occurrence = occurrences[run, default: 0]
      occurrences[run] = occurrence + 1
      return .run(group.bucket, run, occurrence: occurrence)
    }
  }

  func restored(
    in groups: [PullRequestCheckGroup], expanded: Set<PullRequestCheckGroup.Bucket>
  ) -> Self? {
    let original = groups.first { $0.bucket == bucket }
    let fallback = original.map { Self.group($0.bucket) }
    guard case .run(_, let run, let occurrence) = self else { return fallback }
    func containsRun(_ group: PullRequestCheckGroup) -> Bool {
      group.runs.lazy.filter { $0 == run }.dropFirst(occurrence).first != nil
    }
    let match = original.flatMap { containsRun($0) ? $0 : nil } ?? groups.first(where: containsRun)
    guard let match else { return fallback }
    return expanded.contains(match.bucket)
      ? .run(match.bucket, run, occurrence: occurrence) : .group(match.bucket)
  }
}
