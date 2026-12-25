import AppKit
import OmnigentAppUI
import OmnigentDesktop
import OmnigentWorkspaceUI

enum UnsavedEditsAlert {
  enum Choice { case save, discard, cancel }

  static func alert(for paths: [String]) -> NSAlert {
    let info =
      paths.count > 1
      ? "\(UnsavedFileEdits.message)\n\n\(paths.joined(separator: "\n"))" : UnsavedFileEdits.message
    let alert = NSAlert.make(
      UnsavedFileEdits.title(for: paths), message: info, style: .warning,
      buttons: ["Save", "Don't Save", "Cancel"])
    (alert.buttons[1].hasDestructiveAction, alert.buttons[2].keyEquivalent) = (true, "\u{1b}")
    return alert
  }
  static func choice(_ response: NSApplication.ModalResponse) -> Choice {
    switch response {
    case .alertFirstButtonReturn: .save
    case .alertSecondButtonReturn: .discard
    default: .cancel
    }
  }
  static func showFailure(_ paths: [String], in window: NSWindow?) {
    let alert = NSAlert.make(
      "Some files could not be saved.",
      message:
        "\(paths.joined(separator: "\n"))\n\nOpen them to see why, then save or discard the changes.",
      style: .critical)
    if let window {
      alert.beginSheetModal(for: window)
    } else {
      Task { _ = await ModalLoop.run { alert.runModal() } }
    }
  }
}

@MainActor
final class UnsavedEditsWindowGuard: NSObject, NSWindowDelegate {
  // Held strongly because NSWindow caches selector subscriptions for the forwarded delegate.
  nonisolated(unsafe) private var original: (any NSWindowDelegate)?
  private weak var window: NSWindow?
  private let unsaved: () -> [String]
  private let save: () async -> [String]
  private let discard: () -> Void

  convenience init(session: @escaping () -> ServerSession?) {
    self.init(
      unsaved: { session()?.unsavedFilePaths ?? [] },
      save: { await session()?.saveUnsavedFiles() ?? [] },
      discard: { session()?.discardUnsavedFiles() })
  }
  init(
    unsaved: @escaping () -> [String], save: @escaping () async -> [String],
    discard: @escaping () -> Void
  ) { (self.unsaved, self.save, self.discard) = (unsaved, save, discard) }
  func install(on window: NSWindow) {
    if let installed = self.window, installed !== window { uninstall() }
    guard window.delegate !== self else { return }
    let current = window.delegate
    if let earlier = current as? UnsavedEditsWindowGuard {
      unsafe original = unsafe earlier.original
      earlier.window = nil
    } else {
      unsafe original = current
    }
    (self.window, window.delegate) = (window, self)
  }
  func uninstall() {
    if let window, window.delegate === self { window.delegate = unsafe original }
    window = nil
  }
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if unsafe original?.windowShouldClose?(sender) == false { return false }
    let paths = unsaved()
    guard !paths.isEmpty else { return true }
    UnsavedEditsAlert.alert(for: paths).beginSheetModal(for: sender) { [weak self] response in
      guard let self else { return }
      switch UnsavedEditsAlert.choice(response) {
      case .cancel: return
      case .discard:
        discard()
        sender.close()
      case .save:
        Task {
          let left = await self.save()
          guard left.isEmpty else {
            UnsavedEditsAlert.showFailure(left, in: sender)
            return
          }
          sender.close()
        }
      }
    }
    return false
  }
  nonisolated override func responds(to selector: Selector?) -> Bool {
    super.responds(to: selector) || (unsafe original?.responds(to: selector) ?? false)
  }
  nonisolated override func forwardingTarget(for selector: Selector?) -> Any? {
    let original = unsafe original
    return original?.responds(to: selector) == true
      ? original : super.forwardingTarget(for: selector)
  }
}

struct UnsavedEditsQuit {
  var ask: ([String]) -> UnsavedEditsAlert.Choice = {
    UnsavedEditsAlert.choice(UnsavedEditsAlert.alert(for: $0).runModal())
  }
  var saveAll: () async -> [String] = { await UnsavedFileEdits.saveAll() }
  var discardAll: () -> Void = { UnsavedFileEdits.discardAll() }
  var showFailure: ([String]) -> Void = { UnsavedEditsAlert.showFailure($0, in: nil) }

  func run(
    paths: [String], reply: @escaping (Bool) -> Void,
    proceed: @escaping () -> NSApplication.TerminateReply
  ) -> NSApplication.TerminateReply {
    guard !paths.isEmpty else { return proceed() }
    switch ask(paths) {
    case .cancel: return .terminateCancel
    case .discard:
      discardAll()
      return proceed()
    case .save:
      Task {
        let left = await saveAll()
        guard left.isEmpty else {
          reply(false)
          showFailure(left)
          return
        }
        switch proceed() {
        case .terminateNow: reply(true)
        case .terminateCancel: reply(false)
        case .terminateLater: break
        @unknown default: reply(true)
        }
      }
      return .terminateLater
    }
  }
}

extension OmnigentMacAppDelegate {
  func askAboutUnsavedEdits(
    _ sender: NSApplication, quit: UnsavedEditsQuit?, paths: [String],
    then proceed: @escaping () -> NSApplication.TerminateReply
  ) -> NSApplication.TerminateReply {
    guard let quit else { return proceed() }
    return quit.run(
      paths: paths, reply: sender.reply(toApplicationShouldTerminate:), proceed: proceed)
  }
}
