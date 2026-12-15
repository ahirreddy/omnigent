import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct CLIToolLines: Equatable {
  let entries: [ToolEntry]

  func makeView(in context: NativeViewContext) -> NativeView {
    let agents = entries.filter(CLIAgentTool.isAgent)
    let stack = NativeStack(.vertical, spacing: CLIMetrics.blockGap)
    for cell in CLIToolCell.cells(for: entries.filter { !CLIAgentTool.isAgent($0) }) {
      switch cell {
      case .explored(let steps): stack.append(CLIExploredCell(steps: steps).makeView(in: context))
      case .call(let step): stack.append(CLIToolLine(step: step).makeView(in: context))
      }
    }
    for entry in agents {
      stack.append(CLIAgentLine(entry: entry, phase: .started).makeView(in: context))
    }
    for entry in agents where !entry.isRunning {
      stack.append(CLIAgentLine(entry: entry, phase: .finished).makeView(in: context))
    }
    return stack.named(entries.first.map { "tool-group-\($0.id)" } ?? "tool-group")
  }
}

nonisolated enum CLIAgentTool {
  static let names: Set<String> = [
    "spawn_agent", "agent", "task", "subagent", "sub_agent", "delegate", "start_agent",
  ]

  static func isAgent(_ entry: ToolEntry) -> Bool {
    names.contains((entry.primary?.activity?.title ?? "").lowercased())
  }
}

/// "Started `/root/sample_list`" or "Completed `/root/sample_list`" for a sub-agent tool.
struct CLIAgentLine {
  enum Phase {
    case started
    case finished
  }

  let entry: ToolEntry
  let phase: Phase

  private var subject: String {
    let summary = entry.call?.activity?.summary ?? entry.primary?.activity?.summary ?? ""
    let first = summary.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
    return first.isEmpty ? (entry.primary?.activity?.title ?? "agent") : first
  }

  func makeView(in context: NativeViewContext) -> NativeView {
    let palette = context.cliPalette
    var line = CLILineText()
    switch phase {
    case .started: line.append("Started", bold: true)
    case .finished where entry.isFailure: line.append("Failed", palette.failure, bold: true)
    case .finished: line.append("Completed", bold: true)
    }
    line.append(" ")
    line.append("`\(subject)`", palette.path)
    let output = entry.result?.activity?.detail("output") ?? ""
    // Still while running: the turn's working line is its one live marker.
    return CLIBulletLine(
      line: line, marker: entry.isFailure && phase == .finished ? palette.failure : nil
    )
    .makeView(in: context)
    .cliActions(
      output.isEmpty || phase == .started
        ? []
        : [
          CLIAction(
            title: "Copy result", systemImage: "doc.on.clipboard",
            identifier: "tool-copy-output-\(entry.id)", perform: { Pasteboard.copy(output) })
        ], in: context
    )
    .named("tool-\(entry.id)-\(phase == .started ? "started" : "finished")")
  }
}

extension CLIToolStep {
  /// Show output, Copy input and Copy output for the steps a cell or one of its lines holds.
  @MainActor
  static func actions(
    for steps: [Self], isExpanded: Bool, toggle: @escaping @MainActor () -> Void
  ) -> [CLIAction] {
    let id = steps.first?.id ?? ""
    var actions = [
      CLIAction(
        title: isExpanded ? "Hide output" : "Show output",
        systemImage: isExpanded ? "chevron.up" : "chevron.down",
        identifier: "tool-toggle-\(id)", perform: toggle)
    ]
    let input = steps.map(\.input).filter { !$0.isEmpty }.joined(separator: "\n")
    if !input.isEmpty {
      actions.append(
        CLIAction(
          title: "Copy input", systemImage: "doc.on.doc", identifier: "tool-copy-input-\(id)",
          perform: { Pasteboard.copy(input) }))
    }
    let output = steps.compactMap(\.output).joined(separator: "\n")
    if !output.isEmpty {
      actions.append(
        CLIAction(
          title: "Copy output", systemImage: "doc.on.clipboard",
          identifier: "tool-copy-output-\(id)", perform: { Pasteboard.copy(output) }))
    }
    return actions
  }
}

extension CLIToolStep {
  /// An edit, by its call or the diff it made.
  nonisolated var isEdit: Bool {
    if case .edit = call { return true }
    return diff != nil
  }

  /// The files its diff changes.
  nonisolated var files: [CLIDiffFile] { diff.map(CLIDiffFile.files(in:)) ?? [] }

  /// The line's marker: a failed edit's cross, else the bullet.
  nonisolated var glyph: String { isEdit && entry.isFailure ? CLIBullet.failed : CLIBullet.glyph }

  /// Red for a failure, pulsing while it runs, green for a command or call that worked.
  nonisolated func marker(_ palette: CLIPalette) -> SRGB? {
    if entry.isFailure { return palette.failure }
    if entry.isRunning { return palette.marker }
    if case .plan = call { return nil }
    return isEdit ? nil : palette.added
  }

  /// "Ran git status", "Called server.tool(arguments)", "Updated Plan" or an edit's line.
  func line(_ files: [CLIDiffFile], palette: CLIPalette) -> CLILineText {
    var line = CLILineText()
    if isEdit {
      editLine(&line, files, palette: palette)
    } else if case .command(let script) = call {
      line.append(entry.isRunning ? "Running" : "Ran", bold: true)
      line.append(" ")
      line.append(shell: CLIShell.lines(script).first ?? "", palette)
    } else if case .other(let name, let arguments) = call {
      // A result whose call is not on screen has only its own title to show.
      let verb = entry.isRunning ? "Calling " : "Called "
      line.append(entry.call == nil ? "" : verb, bold: true)
      line.append(name, entry.call == nil ? nil : palette.marker)
      line.append(arguments.isEmpty ? "" : "(")
      line.append(arguments, palette.dim)
      line.append(arguments.isEmpty ? "" : ")")
    } else {
      line.append("Updated Plan", bold: true)
    }
    return line
  }

  /// "Edited App.swift (+3 -1)", "Added notes.md (+2 -0)" or "Edited 2 files (+6 -1)".
  private nonisolated func editLine(
    _ line: inout CLILineText, _ files: [CLIDiffFile], palette: CLIPalette
  ) {
    var subject = files.count > 1 ? "\(files.count) files" : files.first?.path ?? ""
    if case .edit(let path) = call, subject.isEmpty { subject = path ?? "files" }
    if entry.isFailure {
      line.append("Failed to edit \(subject)", palette.failure, bold: true)
      return
    }
    let verb = files.count == 1 ? files[0].verb : "Edited"
    line.append(entry.isRunning ? "Editing" : verb, bold: true)
    line.append(" \(subject)")
    if let diff, diff.added + diff.removed > 0 {
      CLIDiffCounts.append(to: &line, added: diff.added, removed: diff.removed, palette)
    }
  }
}

/// One tool call's cell: its header line, then what it left on the `└` branch: a command's
/// first lines of output, an edit's changed lines, a plan's steps.
struct CLIToolLine {
  /// The output lines a cell shows before "… +N lines".
  static let previewLines = 3
  /// The lines of a command after its first that a cell shows.
  static let commandLines = 2

  let step: CLIToolStep

  private var entry: ToolEntry { step.entry }

  func makeView(in context: NativeViewContext) -> NativeView {
    let expanded = RowDisclosure(context).binding("cli-tool-\(step.id)")
    let files = step.files
    return ObservedContent(
      reading: { expanded.value },
      render: { shown in
        let palette = context.cliPalette
        let stack = NativeStack(.vertical, spacing: CLIFontSize(context).lineSpacing)
        stack.append(
          CLIBulletLine(
            line: step.line(files, palette: palette), marker: step.marker(palette),
            isLive: entry.isRunning, glyph: step.glyph,
            spokenPrefix: entry.isFailure && !step.isEdit ? "Failed: " : ""
          )
          .makeView(in: context))
        if shown, context.transcriptAppearance.outputRendering == .rich {
          appendRich(to: stack, in: context)
        } else {
          appendDetails(files, expanded: expanded, to: stack, in: context)
        }
        if shown {
          let attachments = (entry.call?.attachments ?? []) + (entry.result?.attachments ?? [])
          if !attachments.isEmpty {
            stack.append(AttachmentStrip(attachments: attachments).makeView(in: context))
          }
        }
        let controls = CLIToolStep.actions(for: [step], isExpanded: shown) {
          expanded.value.toggle()
        }
        return stack.cliActions(controls, in: context)
      }
    ).named("tool-\(entry.id)")
  }

  private func appendDetails(
    _ files: [CLIDiffFile], expanded: NativeValue<Bool>, to stack: NativeStack,
    in context: NativeViewContext
  ) {
    func add(_ detail: CLIWorkDetail) {
      let content = NativeCLIText(.detail(detail), in: context)
      content.onMore = { _ in expanded.value = true }
      stack.append(content)
    }
    if case .command(let script) = step.call, !step.isEdit {
      let lines = Array(CLIShell.lines(script).dropFirst())
      if !lines.isEmpty {
        add(
          .commandLines(lines, limit: Self.commandLines, showsAll: expanded.value, action: step.id))
      }
    }
    if case .plan(let note, let steps) = step.call {
      add(.plan(note: note, steps: steps))
    } else if !files.isEmpty, !entry.isFailure {
      add(
        .diff(
          files, limit: expanded.value ? CLIDiffFiles.maxRows : CLIDiffFiles.previewRows,
          action: step.id))
    } else if let output = step.output {
      add(
        .tree(
          CLIWorkTree(
            text: output, color: context.cliPalette.dim, limit: Self.previewLines,
            showsAll: expanded.value, action: step.id)))
    } else if !entry.isRunning {
      add(
        .tree(
          CLIWorkTree(
            text: "(no output)", color: context.cliPalette.dim, limit: 1, showsAll: true,
            action: step.id)))
    }
  }

  private func appendRich(to stack: NativeStack, in context: NativeViewContext) {
    if let diff = step.diff { stack.append(DiffView(diff: diff).makeView(in: context)) }
    for row in [entry.call, entry.result].compactMap(\.self) {
      if let activity = row.activity, !activity.details.isEmpty {
        stack.append(
          DetailSectionsView(sections: activity.details, rowID: row.id).makeView(in: context))
      }
    }
  }
}
