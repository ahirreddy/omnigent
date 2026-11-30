import OmnigentCoreFFI

extension WorkspaceStore {
  /// Reads the environment, including its absolute root (for Reveal and Copy Path).
  public func loadEnvironment() async {
    if let environmentRead {
      await environmentRead.value
      return
    }
    let read = Task { await readEnvironment() }
    environmentRead = read
    await read.value
  }

  /// Checks the workspace when a panel opens or its connection recovers.
  /// - Parameter reconnections: The connection’s recovery count.
  public func checkPanelEnvironment(reconnections: Int) async {
    guard checkedConnection != reconnections else { return }
    await loadEnvironment()
    if lastError == nil, !environmentIsAbsent { checkedConnection = reconnections }
  }

  private func readEnvironment() async {
    defer { environmentRead = nil }
    checkedConnection = nil
    do {
      environment = try await core.workspaceEnvironment(
        sessionId: sessionID, environmentId: environmentID)
      environmentIsAbsent = environment?.root == nil
      lastError = nil
    } catch {
      let failure = coreError(error)
      if case .Workspace(.unavailable, _, _) = failure {
        environment = nil
        environmentIsAbsent = true
      }
      lastError = failure
    }
  }
}
