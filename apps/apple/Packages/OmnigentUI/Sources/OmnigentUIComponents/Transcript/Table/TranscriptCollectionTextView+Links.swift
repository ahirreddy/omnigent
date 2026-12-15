import OmnigentPlatform

#if os(iOS)
  import Observation
  import UIKit

  /// Resolve workspace paths from folder listings for a text row.
  extension TranscriptCollectionMessageActions {
    // MARK: Links

    /// Open workspace files in the session and forward other links to the transcript.
    func openLink(_ url: URL) {
      style.environment.openLink(url)
    }
  }

  extension TranscriptTableEnvironment {
    func openLink(_ url: URL) {
      guard let values else { return }
      let action =
        values.workspaceFileLinks?.openURLAction(fallback: values.openURL) ?? values.openURL
      action(url)
    }
  }

  extension TranscriptCollectionTextView {
    /// The URLs of the paths `message` cites, in order; empty while none is known to exist,
    /// so the text is the one built ahead. Reading the listings here shows the row again once
    /// one changes.
    func linkedPaths(of message: TranscriptTableTextMessage) -> [URL?] {
      let cited = message.split.cited
      guard let links = style.environment.values?.workspaceFileLinks, !cited.isEmpty else {
        return []
      }
      linkWatch += 1
      let watch = linkWatch
      let scope = links.scope
      let linked = withObservationTracking {
        cited.map { links.link(for: $0) }
      } onChange: { [weak self, weak links] in
        MainRunLoop.perform {
          MainActor.assumeIsolated { self?.linksChanged(watch, recheck: links?.scope != scope) }
        }
      }
      return linked.contains { $0 != nil } ? linked : []
    }

    func linksChanged(_ watch: Int, recheck: Bool) {
      guard watch == linkWatch else { return }
      if recheck { restartLinkCheck() }
      showAgain()
    }

    func restartLinkCheck() {
      stopLinkCheck()
      startLinkCheck()
    }

    func stopLinkCheck() {
      linkCheck?.cancel()
      linkCheck = nil
    }

    /// Resolve only the folders cited by the visible message.
    func startLinkCheck() {
      guard linkCheck == nil, window != nil, let message, !message.split.cited.isEmpty,
        let links = style.environment.values?.workspaceFileLinks
      else { return }
      let cited = message.split.cited
      linkCheck = Task { await links.check(cited) }
    }
  }
#endif
