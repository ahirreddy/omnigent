public import AppKit
public import Foundation
public import OmnigentPlatform

/// An AppKit settings group, with either a standard card or a complete custom layout.
public struct DesktopSettingsSection {
  let title: LocalizedStringResource?
  let footer: LocalizedStringResource?
  let rows: [NativeSettingsContent]
  let drawsCard: Bool

  /// A heading, native controls separated by dividers, and an optional explanation.
  public init(
    _ title: LocalizedStringResource? = nil, footer: LocalizedStringResource? = nil,
    rows: [NativeSettingsContent]
  ) {
    self.title = title
    self.footer = footer
    self.rows = rows
    drawsCard = true
  }

  /// A full-width native section that provides its own headings and groups.
  public init(content: NativeSettingsContent) {
    rows = [content]
    title = nil
    footer = nil
    drawsCard = false
  }

  /// Presents the same observed groups in a settings category or a standalone window.
  @MainActor public static func form(
    in context: NativeViewContext = .init(),
    sections: @escaping @MainActor (NativeViewContext) -> [Self]
  ) -> NSView {
    MacGeneralSettingsForm(in: context, sections: sections)
  }
}
