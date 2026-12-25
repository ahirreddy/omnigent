#if DEBUG
  import AppKit
  import OSLog
  import ObjectiveC
  import OmnigentUIComponents

  enum ChaosLog {
    nonisolated(unsafe) private static var thrownCount = 0
    @MainActor private static var oversizedWindows = 0
    @MainActor private static var lastEditedField: String?

    static func focus(in window: NSWindow) -> String {
      guard let responder = window.firstResponder else { return "none" }
      let text = responder as? NSTextView
      let holder = text?.isFieldEditor == true ? (text?.delegate as AnyObject?) : responder
      let name = (holder as? NSView)?.accessibilityIdentifier() ?? ""
      let undo = responder.undoManager?.canUndo == true ? " can undo" : ""
      let length = text.map { " \($0.string.utf16.count) long" } ?? ""
      return "\(holder.map { String(describing: type(of: $0)) } ?? "none") \(name)\(length)\(undo)"
    }
    @MainActor static func describe(_ window: NSWindow) -> String {
      let kind =
        "\(Swift.type(of: window)) level=\(window.level.rawValue) screen=\(window.screen != nil)"
      return window.title.isEmpty ? "<\(kind)>" : "\"\(window.title)\""
    }
    static func startDiagnostics(write: @escaping @MainActor (String) -> Void) {
      recordExceptions()
      ChaosWindows.probeFrames()
      if let path = UserDefaults.standard.string(forKey: "OmnigentChaosLog") {
        ChaosHangWatch(path: path).start()
      }
      LoopProbe.sink = { write("\($0)\n  \(ChaosWindows.frames())") }
    }
    static func recordExceptions() {
      NSSetUncaughtExceptionHandler { Self.recordUncaught($0) }
      objc_setExceptionPreprocessor { exception in
        if let exception = exception as? NSException { Self.recordThrown(exception) }
        return exception
      }
    }
    nonisolated private static func appendStack(_ header: String, limit: Int) {
      let stack = Thread.callStackSymbols.dropFirst(2).prefix(limit).joined(separator: "\n")
      append("\(header)\n\(stack)\n")
    }
    nonisolated private static func recordUncaught(_ exception: NSException) {
      let stack = exception.callStackSymbols.prefix(40).joined(separator: "\n")
      append("EXCEPTION \(exception.name.rawValue): \(exception.reason ?? "no reason")\n\(stack)\n")
    }
    nonisolated private static func recordThrown(_ exception: NSException) {
      unsafe thrownCount += 1
      guard unsafe thrownCount <= 200 else { return }
      appendStack(
        "THROWN \(exception.name.rawValue): \(exception.reason ?? "no reason")", limit: 150)
      if exception.reason?.contains("Update Constraints in Window") == true, Thread.isMainThread {
        append(MainActor.assumeIsolated { viewsNeedingConstraints() })
      }
    }
    @MainActor static func recordIfOversized(_ window: NSWindow) {
      guard let screen = window.screen, window.frame.width > screen.frame.width * 2,
        oversizedWindows < 5
      else { return }
      oversizedWindows += 1
      appendStack("OVERSIZED \(describe(window)) \(window.frame)", limit: 150)
    }
    nonisolated static func recordNilMenuTitle() {
      appendStack("NIL MENU TITLE", limit: 20)
      if Thread.isMainThread { append(MainActor.assumeIsolated { toolbarItems() }) }
    }
    @MainActor private static func toolbarItems() -> String {
      var lines: [String] = []
      for window in NSApp.windows where window.isVisible {
        guard let toolbar = window.toolbar else { continue }
        lines.append("TOOLBAR ITEMS in \(describe(window))")
        for item in toolbar.items {
          let label = item.value(forKey: "label").map { "\"\($0)\"" } ?? "nil"
          let menu = item.menuFormRepresentation.map { "\"\($0.title)\"" } ?? "nil"
          lines.append(
            "  \(item.itemIdentifier.rawValue) label=\(label) menu=\(menu) visible=\(item.isVisible)"
          )
        }
      }
      return lines.joined(separator: "\n") + "\n"
    }
    @MainActor private static func viewsNeedingConstraints() -> String {
      var (lines, deepest): ([String], NSView?) = ([], nil)
      func visit(_ view: NSView, depth: Int) {
        guard lines.count < 40 else { return }
        if view.needsUpdateConstraints {
          let type = String(describing: Swift.type(of: view)).prefix(400)
          lines.append(
            "  depth=\(depth) \(Int(view.frame.width))x\(Int(view.frame.height)) \(type)")
          deepest = view
        }
        for subview in view.subviews { visit(subview, depth: depth + 1) }
      }
      for window in NSApp.windows where window.isVisible {
        lines.append("NEEDS CONSTRAINTS in \(describe(window))")
        deepest = nil
        if let frame = unsafe window.contentView?.superview { visit(frame, depth: 0) }
        if let deepest {
          lines.append(placement(of: deepest))
          lines += owningToolbarItems(of: deepest)
        }
      }
      return lines.joined(separator: "\n") + "\n"
    }
    @MainActor private static func owningToolbarItems(of view: NSView) -> [String] {
      NSApp.windows.compactMap(\.toolbar).flatMap(\.items).compactMap { item in
        guard let itemView = item.view, view === itemView || view.isDescendant(of: itemView)
        else { return nil }
        let label = item.value(forKey: "label").map { "\($0)" } ?? "nil"
        return "  toolbar item \(item.itemIdentifier.rawValue) label=\"\(label)\" "
          + "tip=\"\(item.toolTip ?? "")\" view=\(Swift.type(of: itemView))"
      }
    }
    @MainActor private static func placement(of view: NSView) -> String {
      let name = { (target: NSView) in
        "\(String(describing: Swift.type(of: target)).prefix(120)) \(target.frame)"
      }
      var (ancestors, current): ([String], NSView?) = ([], unsafe view.superview)
      while let ancestor = current {
        ancestors.append("    in " + name(ancestor))
        current = unsafe ancestor.superview
      }
      let insets = view.safeAreaInsets
      return
        ([
          "  deepest \(name(view)) safeArea=\(insets.top),\(insets.left),\(insets.bottom),\(insets.right)"
        ] + view.subviews.map { "    child " + name($0) } + ancestors).joined(separator: "\n")
    }
    @MainActor static func describeTextFocus(in window: NSWindow) -> String {
      let focused = window.firstResponder.map { "\(Swift.type(of: $0))" } ?? "nothing"
      let command = ChaosMenu.items().contains { $0.path.hasSuffix("> Focus Composer") }
      return "\(focused) takes no text in \(describe(window)), "
        + "Focus Composer \(command ? "enabled" : "disabled")"
    }
    @MainActor static func changedEditedField() -> String? {
      let field = editedField()
      defer { lastEditedField = field }
      return field == lastEditedField ? nil : field
    }
    @MainActor private static func editedField() -> String? {
      guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isFieldEditor,
        let field = editor.delegate as? NSTextField, field.isEditable,
        let cell = field.cell, cell.usesSingleLineMode || cell.isScrollable
      else { return nil }
      let text = editor.string
      let lines = text.reduce(1) { $1.isNewline ? $0 + 1 : $0 }
      guard lines > 1 || text.utf16.count > SingleLinePasteGuard.maximumLength * 2 else {
        return nil
      }
      return "FIELD \(Swift.type(of: field)) editor=\(Swift.type(of: editor)) "
        + "lines=\(lines) length=\(text.utf16.count) singleLine=\(cell.usesSingleLineMode) "
        + "scrollable=\(cell.isScrollable) id=\(field.identifier?.rawValue ?? "")"
    }
    nonisolated static func appendFile(_ text: String, at path: String) throws {
      let handle = try FileHandle(forWritingTo: URL(filePath: path))
      defer { try? handle.close() }
      try handle.seekToEnd()
      try handle.write(contentsOf: Data(text.utf8))
    }
    nonisolated private static func append(_ text: String) {
      guard let path = UserDefaults.standard.string(forKey: "OmnigentChaosLog") else { return }
      do { try appendFile(text, at: path) } catch {
        FileHandle.standardError.write(Data("chaos log write failed: \(error)\n\(text)".utf8))
      }
    }
  }

  final class ChaosLogFile {
    private static let logger = Logger(subsystem: "ai.omnigent.chaos", category: "driver")
    private let file: FileHandle
    init?(path: String) {
      guard FileManager.default.createFile(atPath: path, contents: nil),
        let file = FileHandle(forWritingAtPath: path)
      else {
        Self.logger.error("Cannot write the chaos log at \(path, privacy: .public)")
        return nil
      }
      self.file = file
    }
    func write(_ line: String) {
      Self.logger.notice("\(line, privacy: .public)")
      do {
        try file.seekToEnd()
        try file.write(contentsOf: Data((line + "\n").utf8))
      } catch {
        Self.logger.error("Chaos log write failed: \(error.localizedDescription, privacy: .public)")
      }
    }
  }
#endif
