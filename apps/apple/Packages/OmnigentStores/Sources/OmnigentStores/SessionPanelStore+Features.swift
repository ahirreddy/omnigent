import OmnigentCoreFFI

/// A successful capability read belongs to this viewer and connection refresh.
struct PanelFeatureScope: Equatable {
  var server: ConnectedServer?
  var revision: UInt64 = 0
}

extension SessionPanelStore {
  /// The journal and the inspector use the same server capability response.
  func readFeatures(forJournal: Bool = false, refresh: Bool = false) async throws -> PanelFeatures {
    guard let scope = featureScope() else { throw CancellationError() }
    // A just-opened journal and inspector can share the same response. A later first visit
    // reads the operator's current flags; an already-open inspector retains its own result.
    if !refresh, loadedFeatureScope == scope, let features, let featuresReadAt,
      featuresReadAt.duration(to: .now) < .seconds(30) || (!forJournal && inspectorReadFeatures)
    {
      if !forJournal { inspectorReadFeatures = true }
      return features
    }
    let advertised: PanelFeatures
    do {
      advertised = try await core.panelFeatures()
    } catch {
      guard featureScope() == scope else { throw CancellationError() }
      featuresReadAt = nil
      if !forJournal || !inspectorReadFeatures || loadedFeatureScope != scope {
        loadedFeatureScope = nil
      }
      throw error
    }
    guard featureScope() == scope, !Task.isCancelled else { throw CancellationError() }
    if loadedFeatureScope != scope || !advertised.hostPullRequests {
      hostPullRequestMethods = .idle
    }
    inspectorReadFeatures = !forJournal || (loadedFeatureScope == scope && inspectorReadFeatures)
    loadedFeatureScope = scope
    featuresReadAt = .now
    advertisedFeatures = advertised
    return advertised
  }
}
