/// The same menu drives the card’s action button and context menu on both platforms.
struct AutomationCardCommand: Identifiable {
  let id: String
  let title: String
  let symbol: String
  let reason: String?
  let perform: (@MainActor () -> Void)?

  var destructive: Bool { id == "delete" }
}

extension AutomationRowView.Actions {
  func commands(for row: AutomationRow) -> [AutomationCardCommand] {
    var commands: [AutomationCardCommand] = []

    func append(
      _ id: String, _ title: String, _ symbol: String, _ action: (@MainActor () -> Void)?,
      ownerOnly: String, disabledReason: String? = nil
    ) {
      let reason = row.isReadOnly ? ownerOnly : disabledReason
      guard reason != nil || action != nil else { return }
      commands.append(
        AutomationCardCommand(
          id: id, title: title, symbol: symbol, reason: reason,
          perform: reason == nil ? action : nil))
    }

    if !row.isTrigger {
      append("run", "Run now", "play", runNow, ownerOnly: OwnerOnlyReason.runNow)
    }
    append("edit", "Edit", "pencil", edit, ownerOnly: OwnerOnlyReason.edit)
    append(
      "share", "Share", "square.and.arrow.up", share,
      ownerOnly: OwnerOnlyReason.share, disabledReason: row.shareDisabledReason)
    if offersClone {
      append("clone", "Clone", "plus.square.on.square", clone, ownerOnly: OwnerOnlyReason.clone)
    }
    if row.isPaused {
      append("resume", "Resume", "play.circle", togglePaused, ownerOnly: OwnerOnlyReason.resume)
    } else {
      append("pause", "Pause", "pause", togglePaused, ownerOnly: OwnerOnlyReason.pause)
    }
    if let openLastRun, !row.isReadOnly {
      commands.append(
        AutomationCardCommand(
          id: "last", title: "Open last run",
          symbol: "arrow.up.forward.app", reason: nil, perform: openLastRun))
    }
    append("delete", "Delete", "trash", delete, ownerOnly: OwnerOnlyReason.delete)
    return commands
  }
}
