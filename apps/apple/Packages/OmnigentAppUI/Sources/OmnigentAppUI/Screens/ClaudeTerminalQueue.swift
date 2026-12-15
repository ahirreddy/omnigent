import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentTerminalUI
import OmnigentUIComponents

/// Older hosts expose pending receipts and Claude's live terminal separately.
struct ClaudeTerminalQueue: Equatable {
  let ids: [String]
  let canSubmit: Bool

  init(screen: String, pending: [HarnessQueueItem]) {
    var faint = false
    let rendered = screen.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
      .map { ScreenLine($0, faint: &faint) }
    let lines = rendered.map(\.text)
    guard let bottom = Self.lastRule(in: lines[...]),
      let top = Self.lastRule(in: lines[..<bottom.lowerBound]),
      lines[top].elementsEqual(lines[bottom]),
      let hint = Self.actionHintStart(in: lines[..<top.lowerBound])
    else {
      ids = []
      canSubmit = false
      return
    }
    let editor = top.upperBound..<bottom.lowerBound
    let prompt = lines[editor].filter { !$0.isEmpty }
    let empty = prompt == ["❯"] || Self.isPlaceholder(prompt, in: rendered[editor])
    var remaining = lines[..<hint]
    var matches: [String] = []
    // Walk backward from the actual action hint so earlier transcript echoes do not match.
    for row in pending.reversed() {
      while remaining.last?.isEmpty == true { remaining = remaining.dropLast() }
      guard let start = remaining.lastIndex(where: { $0.hasPrefix("❯") }) else { break }
      let display = [String(remaining[start].dropFirst())] + remaining[(start + 1)...]
      guard Self.displays(row.text, over: display) else { break }
      matches.append(row.id)
      remaining = remaining[..<start]
    }
    ids = Array(matches.reversed())
    canSubmit = empty && !ids.isEmpty && ids == pending.map(\.id)
  }

  /// Ghostty prefixes the first row with the palette, then emits links and styled text.
  private struct ScreenLine {
    var text = ""
    var regular = ""

    init(_ line: Substring, faint: inout Bool) {
      var start = line.startIndex
      for control in line.matches(
        of: #/\u{1B}\[([0-9;:]*)m|\u{1B}\](?:8|10|11);[^\u{07}\u{1B}]*(?:\u{07}|\u{1B}\\)/#)
      {
        let span = line[start..<control.range.lowerBound]
        text.append(contentsOf: span)
        if !faint { regular.append(contentsOf: span) }
        switch control.1 {
        case "2": faint = true
        case "", "0", "22": faint = false
        default: break
        }
        start = control.range.upperBound
      }
      text.append(contentsOf: line[start...])
      if !faint { regular.append(contentsOf: line[start...]) }
      text = text.trimmingCharacters(in: .whitespaces)
    }
  }

  private static func isPlaceholder(_ prompt: [String], in rows: ArraySlice<ScreenLine>) -> Bool {
    let placeholder = "❯ Press up to edit queued messages"
    let line = prompt.first?.split(whereSeparator: \.isWhitespace).joined(separator: " ") ?? ""
    let clipped =
      prompt.count == 1 && line.hasPrefix("❯ Press up") && line.hasSuffix("…")
      && placeholder.hasPrefix(line.dropLast())
    guard clipped || displays(placeholder, over: prompt) else { return false }
    // Claude can invert the first letter for its cursor. The rest of its placeholder is faint.
    let regular = rows.map(\.regular).joined().filter { !$0.isWhitespace }
    return ["", "❯", "P", "❯P"].contains(regular)
  }

  private static func actionHintStart(in lines: ArraySlice<String>) -> Int? {
    let hint = "ctrl+x ctrl+s to send now"
    guard let latestPrompt = lines.lastIndex(where: { $0.hasPrefix("❯") }) else { return nil }
    return lines[(latestPrompt + 1)...].indices.last { index in
      let first = lines[index]
      guard !first.isEmpty, hint.hasPrefix(first) else { return false }
      return displayEnd(of: hint, in: lines[index...].prefix { !$0.isEmpty }) != nil
    }
  }

  private static func displays<Lines: Collection>(_ text: String, over lines: Lines) -> Bool
  where Lines.Element == String {
    displayEnd(of: text, in: lines) == lines.endIndex
  }

  /// A terminal row can end at whitespace or partway through a long filename.
  private static func displayEnd<Lines: Collection>(
    of text: String, in lines: Lines
  ) -> Lines.Index? where Lines.Element == String {
    var remainder = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")[...]
    guard !remainder.isEmpty else { return nil }
    for index in lines.indices {
      let fragment = lines[index].split(whereSeparator: \.isWhitespace).joined(separator: " ")
      guard remainder.hasPrefix(fragment) else { return nil }
      remainder = remainder.dropFirst(fragment.count)
      if remainder.first == " " { remainder = remainder.dropFirst() }
      if remainder.isEmpty { return lines.index(after: index) }
    }
    return nil
  }

  /// A wider attached pane can wrap each border across several local screen rows.
  private static func lastRule(in lines: ArraySlice<String>) -> Range<Int>? {
    func isSegment(_ line: String) -> Bool {
      !line.isEmpty && line.allSatisfy { $0 == "─" }
    }
    guard let last = lines.lastIndex(where: isSegment) else { return nil }
    var first = last
    while first > lines.startIndex && isSegment(lines[first - 1]) { first -= 1 }
    guard lines[first].count >= 3 else { return nil }
    return first..<(last + 1)
  }
}

@Observable @MainActor
final class ClaudeQueuePresentation {
  var visible: ClaudeTerminalQueue?
  var pressedIDs: [String] = []
}

final class NativeQueueReader {
  private let watch = VisibleActivity()
  private let changes = NativeObservation()
  private var active: Read?

  private struct Read: Equatable {
    let owner: ObjectIdentifier
    let running: Bool
    let waiting: Bool
    let reconnections: Int
  }

  func update(_ chat: ConversationContainer, terminalAvailable: Bool, in context: NativeViewContext)
  {
    changes.bind { () -> Read? in
      guard !context.isTabContentHidden,
        !(terminalAvailable && context.offersTerminalView && chat.modeRoute.mode == .terminal),
        chat.conversation.composer.tracksNativeQueue,
        chat.connectionHealth?.reachability.isDisrupted != true
      else { return nil }
      return Read(
        owner: ObjectIdentifier(chat.conversation), running: chat.conversation.isRunning,
        waiting: chat.conversation.composer.nativeQueue?.items.isEmpty == false,
        reconnections: chat.connectionHealth?.reconnections ?? 0)
    } update: { [weak self] read in
      guard let self, active != read else { return }
      let previous = active
      active = read
      watch.update(nil, attached: false, in: context)
      guard let read else { return }
      // A send can publish the first receipt after the idle watcher has finished.
      let queueChanged =
        previous?.owner == read.owner && previous?.reconnections == read.reconnections
        && previous?.waiting != read.waiting
      watch.update(
        { resumed in
          if resumed || !queueChanged { await chat.conversation.composer.refreshNativeQueue() }
          await chat.watchNativeQueue(chat.local.legacyQueue)
        }, attached: true, in: context)
    }
  }

  func stop() {
    changes.cancel()
    active = nil
    watch.update(nil, attached: false, in: .init())
  }
}

extension ConversationContainer {
  func watchNativeQueue(_ presentation: ClaudeQueuePresentation) async {
    let composer = conversation.composer
    while !Task.isCancelled {
      let visible = legacyClaudeQueue()
      if visible != presentation.visible { presentation.visible = visible }
      if !presentation.pressedIDs.isEmpty, !composer.nativeQueueIsStale,
        presentation.pressedIDs != composer.nativeQueue?.items.map(\.id)
      {
        presentation.pressedIDs = []
      }
      let waiting = composer.nativeQueue?.items.isEmpty == false
      guard conversation.isRunning || waiting else { return }
      do {
        try await Task.sleep(for: .seconds(waiting ? 1 : 3))
      } catch { return }
      await composer.refreshNativeQueue()
    }
  }

  /// Both entry points advance the same harness input, never the contents of the draft.
  func pendingSubmission(for rowID: String) -> PendingSubmission? {
    let composer = conversation.composer
    guard isSessionOwner, !ComposerAdapter.isReadOnly(conversation),
      let queue = composer.nativeQueue,
      let input = conversation.pendingMessages.input(for: rowID, in: queue)
    else { return nil }
    let all = queue.scope == "all" || queue.scope == "pending"
    let action: String?
    if queue.scope == "pending" {
      action = terminalSubmission(local.legacyQueue)
    } else {
      action = all ? queue.items.first?.action : input.action
    }
    let reason = submissionBlocker(queue, input: input, action: action)
    return PendingSubmission(startsAll: all && queue.items.count > 1, unavailableReason: reason) {
      guard reason == nil, let action, isSessionOwner, composer.nativeQueue == queue,
        !composer.nativeQueueIsStale, composer.startingQueueAction == nil,
        ComposerAdapter.availability(conversation).reason == nil,
        conversation.pendingMessages.input(for: rowID, in: queue)?.id == input.id
      else { return }
      composerActions.extras.startHarnessQueue?(action)
    }
  }

  private func submissionBlocker(
    _ queue: HarnessQueue, input: HarnessQueueItem, action: String?
  ) -> String? {
    if let reason = ComposerAdapter.availability(conversation).reason { return reason }
    if conversation.composer.nativeQueueIsStale { return "Waiting for the queue to reconnect" }
    if conversation.composer.startingQueueAction != nil { return "Starting queued input…" }
    guard action == nil else { return nil }
    if queue.scope == "first", input.id != queue.items.first?.id {
      return "Only the first queued message can start now"
    }
    guard queue.scope == "pending" else { return "Waiting for the agent to allow Submit now" }
    return terminalBlocker(queue)
  }

  private func terminalBlocker(_ queue: HarnessQueue) -> String? {
    guard usesClaudeTerminal else { return "This host doesn’t offer Submit now" }
    let presentation = local.legacyQueue
    if !presentation.pressedIDs.isEmpty { return "Submit now requested" }
    guard let connection = harnessSurface?.connection,
      case .attached(let readOnly) = connection.state
    else { return "Waiting for Claude’s terminal to connect" }
    if readOnly { return "The terminal is read-only" }
    if presentation.visible?.ids == queue.items.map(\.id) {
      return "Waiting for an empty terminal prompt"
    }
    return "Waiting for Claude to confirm the queue"
  }

  private func terminalSubmission(_ presentation: ClaudeQueuePresentation) -> String? {
    let composer = conversation.composer
    guard isSessionOwner, ComposerAdapter.availability(conversation).reason == nil,
      !composer.nativeQueueIsStale, let queue = composer.nativeQueue, queue.scope == "pending",
      let visible = presentation.visible, visible.canSubmit, visible.ids == queue.items.map(\.id),
      presentation.pressedIDs.isEmpty,
      harnessSurface?.connection?.state == .attached(readOnly: false)
    else { return nil }
    return visible.ids.first
  }

  func nativeQueueActions(_ extras: ComposerExtraActions, _ presentation: ClaudeQueuePresentation)
    -> ComposerExtraActions
  {
    guard conversation.composer.nativeQueue?.scope == "pending" else { return extras }
    var actions = extras
    actions.startHarnessQueue = { id in
      guard terminalSubmission(presentation) == id else { return }
      let current = legacyClaudeQueue()
      guard let visible = current, visible == presentation.visible,
        let connection = harnessSurface?.connection
      else {
        presentation.visible = current
        return
      }
      presentation.pressedIDs = visible.ids
      connection.send([0x18, 0x13])
    }
    return actions
  }

  private var usesClaudeTerminal: Bool {
    let settings = conversation.header?.settings
    let configuration = conversation.composer.configuration
    return settings?.harness == "claude-native" || settings?.wrapper == "claude-native"
      || configuration?.harness == "claude-native" || configuration?.wrapper == "claude-native"
  }

  func legacyClaudeQueue() -> ClaudeTerminalQueue? {
    guard let queue = conversation.composer.nativeQueue, queue.scope == "pending",
      !queue.items.isEmpty, usesClaudeTerminal,
      let surface = harnessSurface, case .attached = surface.connection?.state
    else { return nil }
    guard let screen = surface.styledScreenTailForQueue() else { return nil }
    return ClaudeTerminalQueue(screen: screen, pending: queue.items)
  }

  func applyTerminalQueue(
    _ presentation: ClaudeQueuePresentation, to state: inout ComposerViewState
  ) {
    guard let queue = presentation.visible, !queue.ids.isEmpty, state.harnessQueueScope == "pending"
    else { return }
    state.harnessQueueScope = "all"
    let action = state.isReadOnly ? nil : terminalSubmission(presentation)
    state.harnessQueue = state.harnessQueue.map { row in
      HarnessQueuedPrompt(
        id: row.id, text: row.text,
        action: action == row.id ? row.id : nil,
        isQueued: row.isQueued || queue.ids.contains(row.id))
    }
  }
}
