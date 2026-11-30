#if os(iOS)
  import UIKit

  /// One native text selection spanning neighboring messages, independent of collection cell reuse.
  @MainActor
  final class TranscriptQuotePicker: UIViewController, UITextViewDelegate {
    static let actionTitle = "Select Across Messages\u{2026}"

    struct Message {
      let id: String
      let text: String
    }

    let textView = UITextView(usingTextLayoutManager: true)
    var neighbor: ((String, Bool) -> Message?)?
    var reply: ((String) -> Void)?
    var ask: ((String) -> Void)?
    private let start: Message
    private let initialRange: NSRange
    private var earlier: Message?
    private var later: Message?
    private lazy var earlierButton = neighborButton(earlier: true)
    private lazy var laterButton = neighborButton(earlier: false)

    init(start: Message, selection: NSRange?) {
      self.start = start
      let whole = NSRange(location: 0, length: start.text.utf16.count)
      initialRange = selection.map { NSIntersectionRange($0, whole) } ?? whole
      super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidLoad() {
      super.viewDidLoad()
      title = "Select Across Messages"
      navigationItem.rightBarButtonItem = UIBarButtonItem(
        systemItem: .done,
        primaryAction: UIAction { [weak self] _ in
          self?.dismiss(animated: true)
        })
      view.backgroundColor = .systemBackground
      textView.translatesAutoresizingMaskIntoConstraints = false
      textView.isEditable = false
      textView.isSelectable = true
      textView.font = .preferredFont(forTextStyle: .body)
      textView.adjustsFontForContentSizeCategory = true
      textView.textContainerInset = UIEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
      textView.accessibilityIdentifier = "transcript-quote-text"
      textView.delegate = self
      view.addSubview(textView)
      let area = view.safeAreaLayoutGuide
      NSLayoutConstraint.activate([
        textView.leadingAnchor.constraint(equalTo: area.leadingAnchor),
        textView.trailingAnchor.constraint(equalTo: area.trailingAnchor),
        textView.topAnchor.constraint(equalTo: area.topAnchor),
        textView.bottomAnchor.constraint(equalTo: area.bottomAnchor),
      ])
      toolbarItems = [earlierButton, .flexibleSpace(), laterButton]
      let previous = neighbor?(start.id, true)
      let next = neighbor?(start.id, false)
      let prefix = previous.map { $0.text + "\n\n" } ?? ""
      textView.text = prefix + start.text + (next.map { "\n\n" + $0.text } ?? "")
      textView.selectedRange = NSRange(
        location: prefix.utf16.count + initialRange.location, length: initialRange.length)
      earlier = neighbor?(previous?.id ?? start.id, true)
      later = neighbor?(next?.id ?? start.id, false)
      updateButtons()
    }

    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      let range = textView.selectedRange
      textView.becomeFirstResponder()
      textView.selectedRange = range
      textView.scrollRangeToVisible(range)
    }

    private func neighborButton(earlier: Bool) -> UIBarButtonItem {
      let title = earlier ? "Earlier Message" : "Later Message"
      return UIBarButtonItem(
        title: title, primaryAction: UIAction { [weak self] _ in self?.extend(earlier: earlier) })
    }

    func extend(earlier before: Bool) {
      guard let message = before ? earlier : later else { return }
      let selection = textView.selectedRange
      let added = before ? message.text + "\n\n" : "\n\n" + message.text
      let location = before ? 0 : textView.textStorage.length
      let text = NSAttributedString(
        string: added,
        attributes: [
          .font: UIFont.preferredFont(forTextStyle: .body), .foregroundColor: UIColor.label,
        ])
      textView.textStorage.insert(text, at: location)
      textView.selectedRange = NSRange(
        location: selection.location + (before ? text.length : 0), length: selection.length)
      if before {
        earlier = neighbor?(message.id, true)
      } else {
        later = neighbor?(message.id, false)
      }
      updateButtons()
      textView.scrollRangeToVisible(textView.selectedRange)
    }

    private func updateButtons() {
      earlierButton.isEnabled = earlier != nil
      laterButton.isEnabled = later != nil
    }

    func textView(
      _ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
      guard let source = textView.text, let selected = Range(range, in: source) else { return nil }
      let text = source[selected].trimmingCharacters(in: .whitespacesAndNewlines)
      guard !text.isEmpty else { return nil }
      func action(_ title: String, target: @escaping (String) -> Void) -> UIAction {
        UIAction(title: title) { [weak self] _ in self?.dismiss(animated: true) { target(text) } }
      }
      let own = [
        reply.map { action("Reply", target: $0) },
        ask.map { action("Ask in Side Chat", target: $0) },
      ].compactMap { $0 }
      return UIMenu(
        children: Array(suggestedActions.prefix(1)) + own + suggestedActions.dropFirst())
    }
  }
#endif
