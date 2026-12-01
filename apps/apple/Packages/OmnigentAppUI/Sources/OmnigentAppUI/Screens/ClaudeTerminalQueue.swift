import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentStores
import OmnigentTerminalUI
import OmnigentUIComponents
import SwiftUI

/// Older hosts expose pending receipts and Claude's live terminal separately.
struct ClaudeTerminalQueue: Equatable {
  let ids: [String]
  let canSubmit: Bool

  init(screen: String, pending: [HarnessQueueItem]) {
    var faint = false
    let rendered = screen.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
      .map { ScreenLine($0, faint: &faint) }
    let lines = rendered.map(\.text)
    guard let frame = lines.lastIndex(where: Self.isRule),
      let top = lines[..<frame].lastIndex(where: Self.isRule),
      let hint = Self.actionHintStart(in: lines[..<top])
    else {
      ids = []
      canSubmit = false
      return
    }
    let prompt = lines[(top + 1)..<frame].filter { !$0.isEmpty }
    let empty = prompt == ["❯"] || Self.isPlaceholder(prompt, in: rendered[(top + 1)..<frame])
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

  /// Ghostty emits a reset and separate SGR attributes for each rendered style.
  private struct ScreenLine {
    var text = ""
    var regular = ""

    init(_ line: Substring, faint: inout Bool) {
      var start = line.startIndex
      for control in line.matches(
        of: #/\u{1B}\[([0-9;:]*)m|\u{1B}\]8;[^\u{07}\u{1B}]*(?:\u{07}|\u{1B}\\)/#)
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

  private static func isRule(_ line: String) -> Bool {
    line.count >= 3 && line.allSatisfy { $0 == "─" }
  }
}

@Observable @MainActor
final class ClaudeQueuePresentation {
  var visible: ClaudeTerminalQueue?
  var pressedIDs: [String] = []
}

struct NativeQueueReader: ViewModifier {
  let chat: ConversationContainer
  let presentation: ClaudeQueuePresentation
  let terminalAvailable: Bool

  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.isTabContentHidden) private var isHidden
  @Environment(\.offersTerminalView) private var offersTerminalView

  private struct Read: Equatable {
    let owner: ObjectIdentifier
    let running: Bool
    let reconnections: Int
  }

  private var read: Read? {
    guard !isHidden, scenePhase != .background,
      !(terminalAvailable && offersTerminalView && chat.modeRoute.mode == .terminal),
      chat.conversation.composer.tracksNativeQueue,
      chat.connectionHealth?.reachability.isDisrupted != true
    else { return nil }
    return Read(
      owner: ObjectIdentifier(chat.conversation), running: chat.conversation.isRunning,
      reconnections: chat.connectionHealth?.reconnections ?? 0)
  }

  func body(content: Content) -> some View {
    let read = read
    content.task(id: read) {
      if read != nil { await chat.watchNativeQueue(presentation) }
    }
  }
}

extension ConversationContainer {
  func watchNativeQueue(_ presentation: ClaudeQueuePresentation) async {
    let composer = conversation.composer
    repeat {
      await composer.refreshNativeQueue()
      guard !Task.isCancelled else { return }
      let visible = legacyClaudeQueue()
      if visible != presentation.visible { presentation.visible = visible }
      if !presentation.pressedIDs.isEmpty, presentation.pressedIDs != visible?.ids {
        presentation.pressedIDs = []
      }
      let waiting = composer.nativeQueue?.items.isEmpty == false
      guard conversation.isRunning || waiting else { return }
      do {
        try await Task.sleep(for: .seconds(waiting ? 1 : 3))
      } catch { return }
    } while !Task.isCancelled
  }

  func nativeQueueActions(_ extras: ComposerExtraActions, _ presentation: ClaudeQueuePresentation)
    -> ComposerExtraActions
  {
    guard conversation.composer.nativeQueue?.scope == "pending" else { return extras }
    var actions = extras
    actions.startHarnessQueue = { id in
      guard isSessionOwner, !ComposerAdapter.isReadOnly(conversation),
        let visible = legacyClaudeQueue(), visible == presentation.visible,
        visible.canSubmit, visible.ids.first == id, presentation.pressedIDs != visible.ids,
        let connection = harnessSurface?.connection, connection.state == .attached(readOnly: false)
      else { return }
      presentation.pressedIDs = visible.ids
      connection.send([0x18, 0x13])
    }
    return actions
  }

  func legacyClaudeQueue() -> ClaudeTerminalQueue? {
    guard let queue = conversation.composer.nativeQueue, queue.scope == "pending",
      !queue.items.isEmpty,
      conversation.header?.settings?.harness == "claude-native"
        || conversation.composer.configuration?.harness == "claude-native",
      let surface = harnessSurface, case .attached = surface.connection?.state
    else { return nil }
    guard let screen = surface.styledScreenTail() else { return nil }
    return ClaudeTerminalQueue(screen: screen, pending: queue.items)
  }

  func applyTerminalQueue(
    _ presentation: ClaudeQueuePresentation, to state: inout ComposerViewState
  ) {
    guard let queue = presentation.visible, !queue.ids.isEmpty, state.harnessQueueScope == "pending"
    else { return }
    state.harnessQueueScope = "all"
    let canStart =
      queue.canSubmit && !state.isReadOnly && isSessionOwner && presentation.pressedIDs != queue.ids
    state.harnessQueue = state.harnessQueue.map { row in
      HarnessQueuedPrompt(
        id: row.id, text: row.text,
        action: canStart && queue.ids.first == row.id ? row.id : nil,
        isQueued: row.isQueued || queue.ids.contains(row.id))
    }
  }
}
