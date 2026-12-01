import OmnigentWorkspaceUI
import SwiftUI

#if os(macOS)
  import AppKit
#endif

/// The Changes file list: the path filter over the changed files as a folder tree, which
/// jumps the diff to a file; its right edge drags to resize it.
struct PullRequestChangesSidebar: View {
  let state: PullRequestChangesState
  let actions: PullRequestChangesActions
  @Binding var width: CGFloat

  @State private var collapsedFolders: Set<String> = []
  @State private var dragStart: CGFloat?

  /// The web's `useResizableColumn(192, 140, 560)`.
  static let widths: ClosedRange<CGFloat> = 140...560

  var body: some View {
    VStack(spacing: 0) {
      if state.offersFilter {
        PullRequestPathFilterField(value: state.pathFilter, set: actions.setPathFilter)
          .padding(Theme.Spacing.small)
      }
      if !state.treeLoading, state.treeMessage == nil {
        PullRequestFileOutline(
          files: state.treeFiles, activePath: state.activePath, viewedPaths: state.viewedPaths,
          collapsed: $collapsedFolders, jump: actions.jumpToFile)
      } else {
        ScrollView { treeStatus }
      }
    }
    .frame(width: width)
    .overlay(alignment: .trailing) { resizeHandle }
    .accessibilityIdentifier("pr-file-tree")
  }

  @ViewBuilder private var treeStatus: some View {
    if state.treeLoading {
      ProgressView().frame(maxWidth: .infinity).padding(Theme.Spacing.medium)
    } else if let message = state.treeMessage {
      Text(message)
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(Theme.Spacing.small)
    }
  }

  private var resizeHandle: some View {
    Color.clear
      .frame(width: 6)
      .contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 1)
          .onChanged { drag in
            let start = dragStart ?? width
            dragStart = start
            width = min(
              max(start + drag.translation.width, Self.widths.lowerBound), Self.widths.upperBound)
          }
          .onEnded { _ in dragStart = nil }
      )
      #if os(macOS)
        .onHover { inside in
          if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
        }
      #endif
      .accessibilityLabel("Resize file list")
  }
}

/// The file glyph carrying how a file changed, as the web's `STATUS_META`.
enum PullRequestFileGlyph {
  static func symbol(_ kind: ChangedFileKind) -> String {
    switch kind {
    case .added: "doc.badge.plus"
    case .modified: "doc.badge.ellipsis"
    case .deleted: "doc.badge.minus"
    case .renamed: "arrow.right.doc.on.clipboard"
    }
  }

  static func color(_ kind: ChangedFileKind) -> Color {
    switch kind {
    case .added: .green
    case .modified: .orange
    case .deleted: .red
    case .renamed: .blue
    }
  }
}

/// "+12 −3", each side shown only when counted.
struct PullRequestDiffStat: View {
  let added: UInt64?
  let removed: UInt64?

  var body: some View {
    HStack(spacing: Theme.Spacing.extraSmall) {
      if let added { Text("+\(added)").foregroundStyle(ThemeColor.diffAdded) }
      if let removed { Text("\u{2212}\(removed)").foregroundStyle(ThemeColor.diffRemoved) }
    }
    .font(.caption.monospacedDigit())
    .accessibilityElement(children: .combine)
  }
}
