#if os(macOS) || os(iOS)
  import OmnigentPlatform
  #if os(macOS)
    import AppKit
  #else
    import UIKit
  #endif

  /// A native thought disclosure follows its current stream until the reader chooses.
  struct TranscriptReasoningState {
    let disclosures: TranscriptDisclosures
    private(set) var row: Row?
    private(set) var duration: TimeInterval?

    init(disclosures: TranscriptDisclosures) { self.disclosures = disclosures }

    mutating func show(_ next: Row) {
      duration = disclosures.reasoningDuration(next)
      row = next
    }

    var isExpanded: Bool {
      guard let row else { return false }
      return disclosures.madeChoice("reasoning-\(row.id)") ?? row.isStreaming
    }

    func toggle() {
      guard let row else { return }
      disclosures.choice("reasoning-\(row.id)").isExpanded = !isExpanded
    }
  }

  struct TranscriptReasoningDetail: TranscriptTablePieceContent {
    let source: String
    let streaming: Bool
    let environment: TranscriptTableEnvironment
    let width: CGFloat

    func makeView(reusing previous: NativeView?) -> NativeView {
      let context = environment.values ?? NativeViewContext()
      var markdown = MarkdownView(source, isStreaming: streaming)
      markdown.sharesCodeWrapPreference = true
      return markdown.reusing(previous, in: context)
    }
  }
#endif
