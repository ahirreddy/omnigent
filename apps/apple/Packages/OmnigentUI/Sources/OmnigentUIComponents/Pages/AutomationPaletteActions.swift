/// QuickPick actions from a listed or open automation. The action ID includes its pause state
/// so an old “Pause” command cannot resume a task that changed while the palette was open.
struct AutomationPaletteActions {
  let id: String
  let name: String
  let paused: Bool
  let trigger: Bool
  let editable: Bool
  let shareable: Bool
  let shareReason: String?
  let edit: (@MainActor () -> Void)?
  let runNow: (@MainActor () -> Void)?
  let togglePaused: (@MainActor () -> Void)?
  let share: (@MainActor () -> Void)?
  var clone: (@MainActor () -> Void)?
  var delete: (@MainActor () -> Void)?

  var commands: [PagePaletteAction] {
    let quoted = "“\(name)”"
    return [
      command("run", "Run \(quoted) now", "play.fill", trigger ? nil : runNow),
      command("edit", "Edit \(quoted)…", "pencil", edit),
      command(
        "share", "Share \(quoted)…", "square.and.arrow.up", share, reason: shareReason,
        enabled: shareable && shareReason == nil),
      command("clone", "Clone \(quoted)", "plus.square.on.square", clone),
      command(
        paused ? "resume" : "pause", paused ? "Resume \(quoted)" : "Pause \(quoted)",
        paused ? "play.circle" : "pause.circle", togglePaused),
      command("delete", "Delete \(quoted)…", "trash", delete),
    ].compactMap { $0 }
  }

  private func command(
    _ verb: String, _ title: String, _ symbol: String, _ action: (@MainActor () -> Void)?,
    reason: String? = nil, enabled: Bool = true
  ) -> PagePaletteAction? {
    guard let action else { return nil }
    return PagePaletteAction(
      "\(verb)-\(id)", title, symbol: symbol, detail: reason ?? "Automation",
      enabled: editable && enabled, run: action)
  }
}
