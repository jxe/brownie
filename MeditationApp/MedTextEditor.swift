import SwiftUI
import UIKit

struct MedTextEditor: UIViewRepresentable {
    @Binding var text: String
    /// The meditation before the script (its title and pools), when `text` is only the script.
    /// The whole meditation is `outside + text`, so its pools count and diagnostics line up.
    var outside: String = ""
    /// A tap on a reference to a pool defined outside the script.
    var onOpenPool: ((String) -> Void)? = nil
    /// The ~ menu's New Pool…, or Make Pool… on selected text, named a pool; its `~name` is
    /// already in the script, and the definition goes outside it. The second value is the
    /// selected text, to become one of the pool's items (its first, for a new pool).
    var onNewPool: ((String, String?) -> Void)? = nil
    /// False when the editor sits in a page that scrolls: the text view takes the height of
    /// its text, and the page scrolls to keep the caret in view.
    var scrolls = true

    private static let symbolGroups: [[(label: String, char: String, accessibilityLabel: String)]] = [
        [
            ("~", "~", "Pool reference"),
            ("#", "#", "Title, tag, or comment marker"),
        ],
        [
            ("[", "[", "Start a group to repeat"),
            ("]", "]", "End the group, then its repeat count"),
            ("×", "\u{00D7}", "Repeat count, after what it repeats"),
            ("‖", "\u{2016}", "Break between repeats"),
        ],
        [
            ("·", "·", "One second pause"),
            ("″", "\u{2033}", "Seconds marker"),
            ("′", "\u{2032}", "Minutes marker"),
            ("↓", "\u{2193}", "Countdown timer"),
        ],
        [
            ("🔔", "\u{1F514}", "Bell"),
            ("🛎", "\u{1F6CE}", "Chime"),
            ("🛢", "\u{1F6E2}", "Gong"),
        ],
        [
            ("♀", "\u{2640}", "Female gender marker"),
            ("♂", "\u{2642}", "Male gender marker"),
            ("🪨", "\u{1FAA8}", "Pool item weight marker"),
        ],
    ]

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeUIView(context: Context) -> UITextView {
        let textView = MedTextView.make()
        textView.font = medFont
        textView.autocorrectionType = .no
        textView.autocapitalizationType = .none
        textView.smartQuotesType = .no
        textView.smartDashesType = .no
        // Inline predictions are provisional text the keyboard keeps changing; restyling
        // around them moves the caret.
        if #available(iOS 17.0, *) { textView.inlinePredictionType = .no }
        textView.delegate = context.coordinator
        textView.textContainerInset = UIEdgeInsets(top: 16, left: 20, bottom: 20, right: 20)
        textView.textContainer.lineFragmentPadding = 0
        textView.isScrollEnabled = scrolls
        if !scrolls {
            textView.backgroundColor = .clear
            textView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        textView.text = text
        textView.outsideText = outside
        context.coordinator.onOpenPool = onOpenPool
        context.coordinator.onNewPoolOutside = onNewPool
        textView.typingAttributes = medBaseAttributes
        textView.inputAccessoryView = makeToolbar(textView: textView)
        applyMedHighlights(to: textView)

        // Tapping a time, repeat count or pool edits it directly instead of placing the cursor.
        context.coordinator.textView = textView
        textView.onNewPool = { [weak coordinator = context.coordinator, weak textView] in
            if let coordinator, let textView { coordinator.startNewPool(in: textView) }
        }
        let tap = UITapGestureRecognizer(target: context.coordinator,
                                         action: #selector(Coordinator.handleQuickEditTap(_:)))
        tap.delegate = context.coordinator
        textView.addGestureRecognizer(tap)
        context.coordinator.quickEditTap = tap
        return textView
    }

    func updateUIView(_ textView: UITextView, context: Context) {
        context.coordinator.onOpenPool = onOpenPool
        context.coordinator.onNewPoolOutside = onNewPool
        let medView = textView as? MedTextView
        let outsideChanged = medView.map { $0.outsideText != outside } ?? false
        if outsideChanged { medView?.outsideText = outside }
        if textView.text != text, textView.markedTextRange == nil {
            // Keep the caret where it was rather than letting the new text throw it to the end.
            let selection = textView.selectedRange
            textView.text = text
            let length = (text as NSString).length
            let location = min(selection.location, length)
            textView.selectedRange = NSRange(location: location,
                                             length: min(selection.length, length - location))
            applyMedHighlights(to: textView)
        } else if outsideChanged {
            // A pool added or removed outside changes which references are chips.
            applyMedHighlights(to: textView)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard !scrolls else { return nil }
        let width = proposal.width ?? 320
        let fitted = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        // Blank lines at the end are taken off when the editor opens and when typing stops
        // (`medTrimmingTrailingBlankLines`), so the text's own height is right as it is.
        let height = fitted.height
        // Room to tap into below a short script.
        return CGSize(width: width, height: max(height, 72))
    }

    /// A button listing the pools (and remembered picks) defined in the script; tapping one inserts `~name`.
    private func makePoolMenuButton(textView: UITextView) -> UIButton {
        let btn = SymbolButton(label: "~…", accessibilityLabel: "Insert a pool reference") {}
        btn.showsMenuAsPrimaryAction = true
        btn.menu = UIMenu(children: [
            UIDeferredMenuElement.uncached { [weak textView] completion in
                let names = MeditationParser.referenceableNames(in: (textView as? MedTextView)?.wholeText ?? textView?.text ?? "")
                func insertAction(_ name: String) -> UIAction {
                    UIAction(title: "~\(name)") { _ in textView?.insertText("~\(name)") }
                }
                var sections: [UIMenuElement] = [
                    // Names it and puts the ~name here; the editor makes its well.
                    UIMenu(options: .displayInline, children: [
                        UIAction(title: "New Pool…", image: UIImage(systemName: "plus")) { _ in
                            (textView as? MedTextView)?.onNewPool?()
                        }
                    ])
                ]
                if !names.pools.isEmpty {
                    sections.append(UIMenu(title: "Pools", options: .displayInline,
                                           children: names.pools.map(insertAction)))
                }
                if !names.picks.isEmpty {
                    sections.append(UIMenu(title: "Remembered picks", options: .displayInline,
                                           children: names.picks.map(insertAction)))
                }
                completion(sections)
            }
        ])
        return btn
    }

    /// Inserts a toolbar symbol, nudging toward postfix repeats: `×` and `‖` get a space
    /// before them, `]` comes with its `×`, and `[` wraps any selection as `[…] ×`.
    private static func insertSymbol(_ char: String, into textView: UITextView) {
        let content = textView.text as NSString
        let selection = textView.selectedRange
        let previous: Character? = selection.location > 0
            ? Character(content.substring(with: content.rangeOfComposedCharacterSequence(at: selection.location - 1)))
            : nil
        let needsSpace = previous.map { !$0.isWhitespace && $0 != "[" } ?? false

        switch char {
        case "[" where selection.length > 0:
            let selected = content.substring(with: selection)
            textView.insertText("[\(selected)] \u{00D7}")
        case "]":
            textView.insertText("] \u{00D7}")
        case "\u{00D7}" where needsSpace && previous != "]":
            textView.insertText(" \u{00D7}")
        case "\u{2016}" where needsSpace:
            textView.insertText(" \u{2016}")
        default:
            textView.insertText(char)
        }
    }

    private func makeToolbar(textView: UITextView) -> UIView {
        let bar = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
        bar.backgroundColor = .systemBackground.withAlphaComponent(0.55)
        bar.clipsToBounds = true

        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.alwaysBounceHorizontal = true
        scroll.contentInsetAdjustmentBehavior = .never
        bar.contentView.addSubview(scroll)

        let stack = UIStackView()
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)

        for (groupIndex, group) in Self.symbolGroups.enumerated() {
            if groupIndex > 0 {
                stack.addArrangedSubview(AccessoryGap(width: 12))
            }
            if groupIndex == 0 {
                stack.addArrangedSubview(makeTimingMenuButton { [weak textView] kind in
                    guard let textView else { return }
                    (textView.delegate as? Coordinator)?.addTiming(kind, in: textView)
                })
                stack.addArrangedSubview(makePoolMenuButton(textView: textView))
            }
            for symbol in group {
                let btn = SymbolButton(label: symbol.label, accessibilityLabel: symbol.accessibilityLabel) { [weak textView] in
                    guard let tv = textView else { return }
                    Self.insertSymbol(symbol.char, into: tv)
                }
                stack.addArrangedSubview(btn)
            }
        }

        let trailingSeparator = UIView()
        trailingSeparator.translatesAutoresizingMaskIntoConstraints = false
        trailingSeparator.backgroundColor = .clear
        bar.contentView.addSubview(trailingSeparator)

        let done = AccessoryIconButton(systemName: "keyboard.chevron.compact.down")
        done.accessibilityLabel = "Dismiss keyboard"
        done.translatesAutoresizingMaskIntoConstraints = false
        done.addAction(UIAction { [weak textView] _ in
            textView?.resignFirstResponder()
        }, for: .touchUpInside)
        bar.contentView.addSubview(done)

        let topRule = UIView()
        topRule.translatesAutoresizingMaskIntoConstraints = false
        topRule.backgroundColor = .separator.withAlphaComponent(0.35)
        bar.contentView.addSubview(topRule)

        NSLayoutConstraint.activate([
            topRule.leadingAnchor.constraint(equalTo: bar.contentView.leadingAnchor),
            topRule.trailingAnchor.constraint(equalTo: bar.contentView.trailingAnchor),
            topRule.topAnchor.constraint(equalTo: bar.contentView.topAnchor),
            topRule.heightAnchor.constraint(equalToConstant: 0.5),

            scroll.leadingAnchor.constraint(equalTo: bar.contentView.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingSeparator.leadingAnchor),
            scroll.topAnchor.constraint(equalTo: bar.contentView.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bar.contentView.bottomAnchor),

            trailingSeparator.trailingAnchor.constraint(equalTo: done.leadingAnchor),
            trailingSeparator.centerYAnchor.constraint(equalTo: bar.contentView.centerYAnchor),
            trailingSeparator.widthAnchor.constraint(equalToConstant: 8),
            trailingSeparator.heightAnchor.constraint(equalToConstant: 1),

            done.trailingAnchor.constraint(equalTo: bar.contentView.trailingAnchor, constant: -4),
            done.centerYAnchor.constraint(equalTo: bar.contentView.centerYAnchor),
            done.widthAnchor.constraint(equalToConstant: 48),
            done.heightAnchor.constraint(equalToConstant: 42),

            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -8),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
        ])

        bar.frame = CGRect(x: 0, y: 0, width: 0, height: 48)
        return bar
    }

    class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate,
                       UIPopoverPresentationControllerDelegate {
        var text: Binding<String>
        weak var textView: UITextView?
        weak var quickEditTap: UITapGestureRecognizer?
        var onOpenPool: ((String) -> Void)?
        var onNewPoolOutside: ((String, String?) -> Void)?
        /// What the tap in progress landed on, found when the tap is about to be recognized.
        private var pendingTarget: MedQuickEditTarget?

        init(text: Binding<String>) {
            self.text = text
        }

        func textViewDidChange(_ textView: UITextView) {
            text.wrappedValue = textView.text
            // Mid-composition (dictation, a multi-key character), restyling the text would
            // move the caret; it's done once the text is committed.
            guard textView.markedTextRange == nil else { return }
            applyMedHighlights(to: textView)
            if !textView.isScrollEnabled { textView.invalidateIntrinsicContentSize() }
            revealCaret(in: textView)
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            // Blank lines typed at the end go once typing stops; they'd only take room.
            let current = textView.text ?? ""
            let trimmed = medTrimmingTrailingBlankLines(current)
            if trimmed != current {
                let selection = textView.selectedRange
                textView.text = trimmed
                let length = (trimmed as NSString).length
                textView.selectedRange = NSRange(location: min(selection.location, length), length: 0)
                textViewDidChange(textView)
            }
            setShowsSource(false, in: textView)
            // Not written out here: a quick edit's popover ends editing too, and would find its
            // line moved. The editor writes such lines out when it next opens.
            caretLine = nil
            // Trailing blank lines fold away again.
            textView.invalidateIntrinsicContentSize()
        }

        /// Switches between the script as written (while typing) and its finished look.
        private func setShowsSource(_ on: Bool, in textView: UITextView) {
            guard let view = textView as? MedTextView, view.showsSource != on else { return }
            view.showsSource = on
            let selection = textView.selectedRange
            applyMedHighlights(to: textView)
            textView.selectedRange = selection
            view.setChipsNeedUpdate()
            if !textView.isScrollEnabled { textView.invalidateIntrinsicContentSize() }
        }

        // MARK: Writing out repeats

        /// The line the caret is on, as it was last seen: when the caret leaves it, a line with
        /// several repeats is written out in brackets (see `MedRepeatLayout`).
        private var caretLine: (location: Int, text: String)?

        private func noteCaretLine(in textView: MedTextView) {
            guard !textView.isAdjustingSelection, textView.markedTextRange == nil else { return }
            let ns = (textView.text ?? "") as NSString
            let caret = textView.selectedRange.location
            guard caret <= ns.length else { return }
            var start = 0, end = 0, contentsEnd = 0
            ns.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: caret, length: 0))
            let left = caretLine
            caretLine = (start, ns.substring(with: NSRange(location: start, length: contentsEnd - start)))
            guard let left, left.location != start, MedRepeatLayout.expandedLine(left.text) != nil else { return }
            // After the edit under way (a Return, say) is done.
            DispatchQueue.main.async { [weak self, weak textView] in
                guard let self, let textView else { return }
                self.expand(left, in: textView)
            }
        }

        /// Writes `line` out in brackets if it's still there as it was, keeping the caret's place.
        private func expand(_ line: (location: Int, text: String), in textView: MedTextView) {
            let ns = (textView.text ?? "") as NSString
            let range = NSRange(location: line.location, length: (line.text as NSString).length)
            guard NSMaxRange(range) <= ns.length, ns.substring(with: range) == line.text,
                  range.location == 0 || ns.character(at: range.location - 1) == 10,
                  NSMaxRange(range) == ns.length || ns.character(at: NSMaxRange(range)) == 10,
                  let expanded = MedRepeatLayout.expandedLine(line.text),
                  let lineRange = self.textRange(range, in: textView) else { return }
            let selection = textView.selectedRange
            let wasEditing = textView.isFirstResponder
            textView.isAdjustingSelection = true
            textView.replace(lineRange, withText: expanded)
            if wasEditing {
                let delta = (expanded as NSString).length - range.length
                let location = selection.location > range.location ? selection.location + delta : selection.location
                textView.selectedRange = NSRange(location: location, length: 0)
            }
            textView.isAdjustingSelection = false
            textViewDidChange(textView)
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            setShowsSource(true, in: textView)
            // Trailing blank lines take their room again while typing.
            textView.invalidateIntrinsicContentSize()
            // Again once the keyboard has come up and the page has made room for it.
            revealCaret(in: textView)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self, weak textView] in
                if let self, let textView { self.revealCaret(in: textView) }
            }
        }

        /// When the text view doesn't scroll itself, scrolls the page it's in to show the caret.
        /// After the current layout pass, so a line just added has its height.
        private func revealCaret(in textView: UITextView) {
            guard !textView.isScrollEnabled else { return }
            DispatchQueue.main.async { [weak textView] in
                guard let textView, textView.isFirstResponder,
                      let end = textView.selectedTextRange?.end else { return }
                var ancestor = textView.superview
                while let view = ancestor, !(view is UIScrollView) { ancestor = view.superview }
                guard let page = ancestor as? UIScrollView else { return }
                let caret = textView.caretRect(for: end).insetBy(dx: 0, dy: -28)
                page.scrollRectToVisible(textView.convert(caret, to: page), animated: false)
            }
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            if textView.selectedRange.length == 0 { revealCaret(in: textView) }
            if let medView = textView as? MedTextView { noteCaretLine(in: medView) }
        }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            guard text == "\n" else { return true }

            let content = textView.text as NSString
            let lineRange = content.lineRange(for: NSRange(location: range.location, length: 0))
            let currentLine = content.substring(with: lineRange)

            // Measure leading whitespace
            let stripped = currentLine.drop(while: { $0 == " " || $0 == "\t" })
            let indent = String(currentLine.prefix(currentLine.count - stripped.count))

            // Pool definitions (~name or ~ name in column 1) and lines opening a [ group increase
            // indent. When the pools live outside the script, a ~name line there draws from one.
            let trimmed = currentLine.trimmingCharacters(in: .whitespacesAndNewlines)
            let newIndent: String
            let isPoolDef: Bool = {
                guard onNewPoolOutside == nil, indent.isEmpty, trimmed.hasPrefix("~") else { return false }
                let after = trimmed.dropFirst().trimmingCharacters(in: .whitespaces)
                return !after.isEmpty && after.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
            }()
            let opensGroup = trimmed.hasSuffix("[")
            if isPoolDef || opensGroup {
                newIndent = indent + "  "
            } else {
                newIndent = indent
            }

            // Insert newline + indent
            textView.replace(textView.selectedTextRange!, withText: "\n" + newIndent)
            return false
        }

        // MARK: Quick edits

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard gestureRecognizer === quickEditTap, let textView else { return true }
            pendingTarget = quickEditTarget(at: gestureRecognizer.location(in: textView), in: textView)
            return pendingTarget != nil
        }

        /// The text view's own taps wait for ours, which fails at once unless it landed on a target.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            guard gestureRecognizer === quickEditTap, let textView,
                  let other = otherGestureRecognizer as? UITapGestureRecognizer,
                  other.numberOfTapsRequired == 1,
                  let view = other.view, view.isDescendant(of: textView) else { return false }
            return true
        }

        @objc func handleQuickEditTap(_ recognizer: UITapGestureRecognizer) {
            guard let textView, let target = pendingTarget else { return }
            pendingTarget = nil
            present(target, from: textView)
        }

        /// Which target, if any, sits under `point`. The tap must be on the token's glyphs, not
        /// just nearest to them, so taps in a line's empty space still place the cursor.
        private func quickEditTarget(at point: CGPoint, in textView: UITextView) -> MedQuickEditTarget? {
            guard let position = textView.closestPosition(to: point) else { return nil }
            let offset = textView.offset(from: textView.beginningOfDocument, to: position)
            let outside = (textView as? MedTextView)?.outsideText ?? ""
            return MedQuickEdit.targets(onLineAt: offset, in: textView.text, outside: outside).first { target in
                MedTextView.chipRects(for: target, in: textView)
                    .contains { chip in
                        // A little beyond the chip, and at least 36pt wide so a lone dot is easy to hit.
                        let dx = max(4, (36 - chip.width) / 2)
                        return chip.insetBy(dx: -dx, dy: -4).contains(point)
                    }
            }
        }

        private func textRange(_ range: NSRange, in textView: UITextView) -> UITextRange? {
            guard let start = textView.position(from: textView.beginningOfDocument, offset: range.location),
                  let end = textView.position(from: start, offset: range.length) else { return nil }
            return textView.textRange(from: start, to: end)
        }

        private func rects(for range: NSRange, in textView: UITextView) -> [CGRect] {
            guard let textRange = textRange(range, in: textView) else { return [] }
            return textView.selectionRects(for: textRange).map(\.rect).filter { !$0.isEmpty && !$0.isNull }
        }

        /// Replaces `range` with `replacement` (undoably) if the script still has `expected` there.
        @discardableResult
        private func replace(_ range: NSRange, expecting expected: String, with replacement: String,
                             in textView: UITextView) -> Bool {
            let ns = textView.text as NSString
            guard NSMaxRange(range) <= ns.length, ns.substring(with: range) == expected,
                  let textRange = textRange(range, in: textView) else { return false }
            textView.replace(textRange, withText: replacement)
            textViewDidChange(textView)
            return true
        }

        private func present(_ target: MedQuickEditTarget, from textView: UITextView) {
            guard let presenter = textView.medTopViewController() else { return }
            // Typing while the popover is up would shift the text it's editing.
            textView.resignFirstResponder()

            switch target {
            case .value(let edit):
                var range = edit.valueRange
                var current = (textView.text as NSString).substring(with: range)
                // The whole token, which grows or shrinks with its value.
                var hit = edit.hitRange
                weak var shown: UIViewController?
                let popover = MedValuePopover(edit: edit, onChange: { [weak self, weak textView] value in
                    guard let self, let textView else { return }
                    let replacement = edit.text(for: value)
                    if self.replace(range, expecting: current, with: replacement, in: textView) {
                        let newLength = (replacement as NSString).length
                        hit.length += newLength - range.length
                        range.length = newLength
                        current = replacement
                    }
                }, onRemove: { [weak self, weak textView] in
                    if let self, let textView {
                        let ns = textView.text as NSString
                        if NSMaxRange(hit) <= ns.length {
                            let removal = MedValueEdit.removalRange(for: hit, in: ns)
                            self.replace(removal, expecting: ns.substring(with: removal), with: "", in: textView)
                        }
                    }
                    shown?.dismiss(animated: true)
                })
                let host = UIHostingController(rootView: popover)
                shown = host
                host.sizingOptions = .preferredContentSize
                host.modalPresentationStyle = .popover
                if let pop = host.popoverPresentationController {
                    pop.sourceView = textView
                    pop.sourceRect = rects(for: edit.hitRange, in: textView).first ?? .zero
                    pop.permittedArrowDirections = [.up, .down]
                    pop.delegate = self
                }
                presenter.present(host, animated: true)

            case .pool(let name, _), .poolBlock(let name, _):
                // Pools are edited in the editor's wells; one typed into the script moves there.
                onOpenPool?(name)
            }
        }

        // MARK: Adding a timing

        /// The keyboard bar's timing menu: puts the timing in, then opens its popover so its
        /// value can be set (or the timing taken out again).
        func addTiming(_ kind: MedTimingKind, in textView: UITextView) {
            guard let start = kind.insert(into: textView) else { return }
            textViewDidChange(textView)
            textView.layoutIfNeeded()
            let outside = (textView as? MedTextView)?.outsideText ?? ""
            let target = MedQuickEdit.targets(onLineAt: start, in: textView.text, outside: outside).first {
                if case .value(let edit) = $0 { return edit.hitRange.location == start }
                return false
            }
            if let target { present(target, from: textView) }
        }

        // MARK: New pool

        /// Selected text can be made into a pool: Make Pool… in the edit menu.
        func textView(_ textView: UITextView, editMenuForTextIn range: NSRange,
                      suggestedActions: [UIMenuElement]) -> UIMenu? {
            guard let selection = medExtractableRange(range, in: textView.text ?? "") else { return nil }
            let make = UIAction(title: "Make Pool…", image: UIImage(systemName: "tray")) { [weak self, weak textView] _ in
                guard let self, let textView else { return }
                self.startNewPool(in: textView, extracting: selection)
            }
            return UIMenu(children: [make] + suggestedActions)
        }

        /// Asks for a name, then puts `~name` where the caret was; the editor makes the pool's well.
        /// With `extracting`, that text is what `~name` replaces, and it becomes one of the pool's items.
        func startNewPool(in textView: UITextView, extracting: NSRange? = nil) {
            guard let presenter = textView.medTopViewController() else { return }
            let caret = extracting ?? textView.selectedRange
            let item = extracting.map { (textView.text as NSString).substring(with: $0) }
            let alert = UIAlertController(
                title: item == nil ? "New Pool" : "Make Pool",
                message: item == nil
                    ? "A ~name goes here, and its items go in the pool."
                    : "The selected text becomes an item of the pool, and ~name takes its place. A pool that already exists gets it as one more item.",
                preferredStyle: .alert)
            alert.addTextField { field in
                field.placeholder = "name"
                field.autocapitalizationType = .none
                field.autocorrectionType = .no
            }
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
            alert.addAction(UIAlertAction(title: "Create", style: .default) { [weak self, weak textView, weak alert] _ in
                guard let self, let textView, let name = Self.poolName(from: alert?.textFields?.first?.text ?? "") else { return }
                self.createPool(named: name, at: caret, item: item, in: textView)
            })
            presenter.present(alert, animated: true)
        }

        /// What was typed, made into a pool name: spaces become `_`, anything else odd is dropped.
        static func poolName(from typed: String) -> String? {
            let cleaned = typed.trimmingCharacters(in: .whitespaces)
                .replacingOccurrences(of: " ", with: "_")
                .filter { ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "_" }
            guard let first = cleaned.first else { return nil }
            return first.isNumber ? "_" + cleaned : cleaned
        }

        private func createPool(named name: String, at caret: NSRange, item: String? = nil, in textView: UITextView) {
            let medView = textView as? MedTextView
            let ns = textView.text as NSString
            guard NSMaxRange(caret) <= ns.length else { return }
            medView?.isAdjustingSelection = true
            defer { medView?.isAdjustingSelection = false }

            // The reference, where the caret was (or in place of the selected text). A ~ typed
            // just before the caret is taken in.
            var refRange = caret
            if item == nil, refRange.location > 0, ns.character(at: refRange.location - 1) == 0x7E {
                refRange = NSRange(location: refRange.location - 1, length: refRange.length + 1)
            }
            let reference = "~\(name)"
            guard let refText = textRange(refRange, in: textView) else { return }
            textView.replace(refText, withText: reference)
            let caretAfter = refRange.location + (reference as NSString).length

            // The script gets just the reference; the editor around it defines the pool (or
            // adds the item to the one already there).
            textView.selectedRange = NSRange(location: caretAfter, length: 0)
            textViewDidChange(textView)
            onNewPoolOutside?(name, item)
        }

        /// Keep the popover a popover on iPhone instead of turning it into a sheet.
        func adaptivePresentationStyle(for controller: UIPresentationController,
                                       traitCollection: UITraitCollection) -> UIModalPresentationStyle {
            .none
        }
    }
}

private extension UIView {
    /// The view controller to present from: the one owning this view, or whatever it presents on top.
    func medTopViewController() -> UIViewController? {
        var responder: UIResponder? = self
        while let current = responder {
            if var top = current as? UIViewController {
                while let presented = top.presentedViewController { top = presented }
                return top
            }
            responder = current.next
        }
        return nil
    }
}

private extension MedQuickEditTarget {
    var tapTint: UIColor {
        let base: UIColor
        switch self {
        case .value(let edit):
            // Time is sand, so blue stays for repeats.
            base = edit.kind == .dots || edit.valueRange.length == 0 ? .systemOrange : medTimeColor
        case .pool, .poolBlock:
            base = .systemPurple
        }
        return base
    }
}

/// The script editor's text view: draws a rounded chip behind each quick-edit target.
final class MedTextView: UITextView {
    /// The ~ menu's New Pool…, handled by the editor's coordinator.
    var onNewPool: (() -> Void)?
    /// The meditation before the script, when this view edits only the script.
    var outsideText = ""
    /// The whole meditation: what's outside the script, then the script.
    var wholeText: String { outsideText + (text ?? "") }
    /// Set while the caret is being moved on purpose, so the move isn't corrected again.
    var isAdjustingSelection = false
    /// The repeat boxes to draw, worked out with the highlighting.
    var repeatBoxes: [MedRepeatLayout.Box] = []
    /// While typing in the script, it shows as written: brackets and indentation visible, each
    /// box's `] ×N` on its own line. The finished look (brackets hidden, the count on the box's
    /// edge) hid what a backspace would delete, and joined `] ×6` onto the line above unseen.
    var showsSource = false
    /// The text container width the highlighting last laid right-aligned pauses out for.
    var highlightedWidth: CGFloat = 0
    private let chipView = UIView()
    private var chipLayers: [CALayer] = []
    private var chipsNeedUpdate = true
    private var chipWidth: CGFloat = 0

    /// On TextKit 1. Chips, boxes and counts are placed from caret rects, and TextKit 2 lays
    /// text out lazily and only within the view's height: caretRect came back as {0, -1} for
    /// lines it hadn't laid out, and a minimum/maximum line height or a view trimmed for
    /// trailing blank lines left lines unlaid altogether, so boxes collapsed and lines vanished.
    static func make() -> MedTextView {
        let storage = NSTextStorage()
        let manager = NSLayoutManager()
        manager.allowsNonContiguousLayout = false
        storage.addLayoutManager(manager)
        let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        manager.addTextContainer(container)
        return MedTextView(frame: .zero, textContainer: container)
    }

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        chipView.isUserInteractionEnabled = false
        chipView.backgroundColor = .clear
        // Behind the text, and scrolling with it since it's in content coordinates.
        insertSubview(chipView, at: 0)
    }

    required init?(coder: NSCoder) { fatalError() }

    func setChipsNeedUpdate() {
        chipsNeedUpdate = true
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if chipView.superview === self { sendSubviewToBack(chipView) }
        // layoutSubviews runs on every scroll, so only redo the chips when text or width changed.
        guard chipsNeedUpdate || bounds.width != chipWidth else { return }
        chipsNeedUpdate = false
        chipWidth = bounds.width
        // Right-aligned pauses are kerned for a width; lay them out again for a new one.
        if textContainer.size.width != highlightedWidth {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.markedTextRange == nil else { return }
                applyMedHighlights(to: self)
            }
        }
        updateChips()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        setChipsNeedUpdate()
    }

    /// The chip behind each line of `range`: the glyphs plus `medChipPadding` on every side.
    /// The highlighter kerns `medChipGap` of room on each side of a target so neighbors stay clear.
    static func chipRects(for target: MedQuickEditTarget, in textView: UITextView) -> [CGRect] {
        guard target.isBlock else { return chipRects(for: target.hitRange, in: textView) }
        // A pool typed into the script is one chip around its `~name` line. Selection rects
        // for whole lines run to the right edge, so measure the trimmed text.
        let ns = (textView.text ?? "") as NSString
        guard NSMaxRange(target.hitRange) <= ns.length else { return [] }
        var union = CGRect.null
        ns.enumerateSubstrings(in: target.hitRange, options: [.byLines]) { line, lineRange, _, stop in
            stop.pointee = true
            let line = line ?? ""
            let lead = line.prefix { $0 == " " || $0 == "\t" }.utf16.count
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return }
            let range = NSRange(location: lineRange.location + lead, length: trimmed.utf16.count)
            for rect in chipRects(for: range, in: textView) { union = union.union(rect) }
        }
        guard !union.isNull else { return [] }
        // Full width: as far in from the right edge as the chip starts from the left.
        union.size.width = max(union.width, textView.bounds.width - 2 * union.minX)
        return [union]
    }

    static func chipRects(for range: NSRange, in textView: UITextView) -> [CGRect] {
        guard range.length > 0 else { return [] }
        guard let start = textView.position(from: textView.beginningOfDocument, offset: range.location),
              let end = textView.position(from: start, offset: range.length),
              let textRange = textView.textRange(from: start, to: end) else { return [] }
        let font = textView.font ?? medFont
        let rects = textView.selectionRects(for: textRange).map(\.rect).filter { !$0.isNull && !$0.isEmpty && $0.width > 0 }
        // The trailing gap is kerned onto the target's last character, and selection rects
        // include it only sometimes, so end the last rect where that character's glyph ends.
        let ns = (textView.text ?? "") as NSString
        let lastChar = ns.rangeOfComposedCharacterSequence(at: NSMaxRange(range) - 1)
        var glyphEnd: CGFloat?
        if let lastStart = textView.position(from: textView.beginningOfDocument, offset: lastChar.location) {
            let width = ns.substring(with: lastChar).size(withAttributes: [.font: font]).width
            glyphEnd = textView.caretRect(for: lastStart).minX + width
        }
        // A wrapped range's later rects start right under the line before, taking in the line
        // spacing, so place them by the caret on their own line, offset like the first rect.
        func caretTop(_ rect: CGRect) -> CGFloat? {
            textView.closestPosition(to: CGPoint(x: rect.minX + 1, y: rect.maxY - 1))
                .map { textView.caretRect(for: $0).minY }
        }
        let firstOffset = rects.first.flatMap { first in caretTop(first).map { first.minY - $0 } } ?? 0
        let oneLine = !ns.substring(with: range).contains(where: \.isWhitespace)
        let shown = oneLine ? Array(rects.prefix(1)) : rects
        return shown.enumerated().map { index, rect in
            let top = index == 0 ? rect.minY : (caretTop(rect).map { $0 + firstOffset } ?? rect.minY)
            var glyphs = CGRect(x: rect.minX, y: top, width: rect.width, height: font.lineHeight)
            if index == shown.count - 1, let glyphEnd, glyphEnd > glyphs.minX {
                glyphs.size.width = glyphEnd - glyphs.minX
                // A target pushed right by a kerned space: its selection rect can start back
                // where that space's glyph ends (and come with an extra empty one), so a target
                // with no spaces in it, which can't wrap, is one chip as wide as its glyphs.
                if oneLine {
                    let width = ns.substring(with: range).size(withAttributes: [.font: font]).width
                    if glyphs.width > width + 4 {
                        glyphs.origin.x = glyphEnd - width
                        glyphs.size.width = width
                    }
                }
            }
            return glyphs.insetBy(dx: -medChipPadding.width, dy: -medChipPadding.height)
        }
    }

    private func updateChips() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        chipLayers.forEach { $0.removeFromSuperlayer() }
        chipLayers = []
        chipView.frame = CGRect(origin: .zero, size: CGSize(width: bounds.width, height: max(contentSize.height, bounds.height)))

        // Chips and boxes are measured from caret rects: lay it all out first (scripts are short).
        layoutManager.ensureLayout(for: textContainer)

        drawRepeatBoxes()

        // Pool blocks get their own layers, added first, so the chips inside them draw on top.
        var blockPaths: [UIColor: UIBezierPath] = [:]
        var paths: [UIColor: UIBezierPath] = [:]
        for target in MedQuickEdit.allTargets(in: text ?? "", outside: outsideText) {
            // A pool reference reads as a link (pink text, no chip), still tappable to its well.
            if case .pool = target { continue }
            // A repeat count is a note on its box, not a chip; a pause on a line of its own
            // is the row itself. Both still tappable.
            if case .value(let edit) = target,
               edit.kind == .repeatCount || medIsBlockPause(edit, in: (text ?? "") as NSString) { continue }
            let tint = target.tapTint
            let path = (target.isBlock ? blockPaths : paths)[tint] ?? UIBezierPath()
            let chips = Self.chipRects(for: target, in: self)
            for chip in chips {
                path.append(UIBezierPath(roundedRect: chip, cornerRadius: min(8, chip.height / 2)))
            }
            if target.isBlock { blockPaths[tint] = path } else { paths[tint] = path }
        }
        for (color, path) in Array(blockPaths) + Array(paths) {
            let resolved = color.resolvedColor(with: traitCollection)
            let layer = CAShapeLayer()
            layer.path = path.cgPath
            layer.fillColor = resolved.withAlphaComponent(0.10).cgColor
            layer.strokeColor = resolved.withAlphaComponent(0.35).cgColor
            layer.lineWidth = 0.75
            chipView.layer.addSublayer(layer)
            chipLayers.append(layer)
        }
    }
}

extension MedTextView {
    /// A rounded box behind each repeat, from its first line to its last, nested ones drawn
    /// in a little from the right.
    fileprivate func drawRepeatBoxes() {
        let ns = (text ?? "") as NSString
        let tint = UIColor.systemBlue.resolvedColor(with: traitCollection)
        // Lined up with the pool cards under the script: 8pt in from each side, the same
        // corner radius, and text 12pt inside (the script's own 20pt inset).
        let right = bounds.width - medBoxEdge
        let targets = MedQuickEdit.allTargets(in: ns as String, outside: outsideText)
        // One-line repeats get no box: the count at the line's end says it.
        for box in repeatBoxes where box.isMultiLine && NSMaxRange(box.lastLine) <= ns.length {
            let firstText = ns.substring(with: box.firstLine)
            let lead = firstText.prefix { $0 == " " || $0 == "\t" }.utf16.count
            guard let start = position(from: beginningOfDocument, offset: box.firstLine.location + lead),
                  let end = position(from: beginningOfDocument, offset: NSMaxRange(box.lastLine)) else { continue }
            let top = caretRect(for: start)
            // A box closed by a bare `] ×N` has its bottom edge through the middle of that line,
            // so the count, on the page's colour, sits on the edge like a label on a frame.
            let edgeCount = !showsSource && medIsEdgeCountLine(ns.substring(with: box.lastLine))
                ? targets.first(where: { target in
                    guard case .value(let edit) = target, edit.kind == .repeatCount else { return false }
                    return NSLocationInRange(edit.hitRange.location, box.lastLine)
                }) : nil
            var bottomY = caretRect(for: end).maxY + 6
            if let edgeCount, let at = position(from: beginningOfDocument, offset: edgeCount.hitRange.location) {
                bottomY = caretRect(for: at).midY
            }
            let left = medBoxEdge + CGFloat(box.depth) * medBoxNest
            let frame = CGRect(x: left, y: top.minY - 6,
                               width: right - CGFloat(box.depth) * medBoxNest - left,
                               height: bottomY - (top.minY - 6))
            guard frame.width > 20, frame.height > 0 else { continue }
            let layer = CAShapeLayer()
            layer.path = UIBezierPath(roundedRect: frame, cornerRadius: 14).cgPath
            layer.fillColor = tint.withAlphaComponent(0.04).cgColor
            layer.strokeColor = tint.withAlphaComponent(0.22).cgColor
            layer.lineWidth = 1
            chipView.layer.addSublayer(layer)
            chipLayers.append(layer)
            // The edge stops short of the count, like a label set into a frame: a sliver of the
            // page's colour over the edge, just around the count's glyphs.
            if let edgeCount, let glyphs = Self.chipRects(for: edgeCount, in: self).first {
                // chipRects knows where the kerned count ends; it starts its own width before that.
                let count = ns.substring(with: edgeCount.hitRange) as NSString
                let width = count.size(withAttributes: [.font: medCountFont]).width
                let maxX = glyphs.maxX - medChipPadding.width + 4
                let minX = maxX - width - 8
                if maxX > minX {
                    let gap = CALayer()
                    gap.frame = CGRect(x: minX, y: bottomY - 2, width: maxX - minX, height: 4)
                    gap.backgroundColor = (UIColor(named: "BackgroundColor") ?? .systemBackground)
                        .resolvedColor(with: traitCollection).cgColor
                    chipView.layer.addSublayer(gap)
                    chipLayers.append(gap)
                }
            }
        }
    }
}

/// The keyboard bar's timing button: a menu of what to add (pause, countdown, break, repeat).
private func makeTimingMenuButton(onAdd: @escaping (MedTimingKind) -> Void) -> UIButton {
    let button = AccessoryIconButton(systemName: "timer")
    button.accessibilityLabel = "Add a pause, countdown or repeat"
    button.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
        button.widthAnchor.constraint(equalToConstant: 40),
        button.heightAnchor.constraint(equalToConstant: 36),
    ])
    button.showsMenuAsPrimaryAction = true
    button.menu = UIMenu(children: MedTimingKind.allCases.map { kind in
        UIAction(title: kind.title, image: UIImage(systemName: kind.systemImage)) { _ in onAdd(kind) }
    })
    return button
}

private class SymbolButton: UIButton {
    init(label: String, accessibilityLabel: String, action: @escaping () -> Void) {
        super.init(frame: .zero)
        setTitle(label, for: .normal)
        setTitleColor(.label, for: .normal)
        titleLabel?.font = .systemFont(ofSize: 19, weight: .semibold)
        backgroundColor = .clear
        layer.cornerRadius = 8
        self.accessibilityLabel = accessibilityLabel
        translatesAutoresizingMaskIntoConstraints = false
        addAction(UIAction { _ in action() }, for: .touchUpInside)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(greaterThanOrEqualToConstant: 38),
            heightAnchor.constraint(equalToConstant: 36),
        ])
    }

    override var isHighlighted: Bool {
        didSet {
            backgroundColor = isHighlighted ? .tertiarySystemFill : .clear
            transform = isHighlighted ? CGAffineTransform(scaleX: 0.94, y: 0.94) : .identity
        }
    }

    required init?(coder: NSCoder) { fatalError() }
}

private class AccessoryIconButton: UIButton {
    init(systemName: String) {
        super.init(frame: .zero)
        let image = UIImage(systemName: systemName)
        setImage(image, for: .normal)
        tintColor = .label
        backgroundColor = .clear
        layer.cornerRadius = 8
    }

    override var isHighlighted: Bool {
        didSet {
            backgroundColor = isHighlighted ? .tertiarySystemFill : .clear
            transform = isHighlighted ? CGAffineTransform(scaleX: 0.94, y: 0.94) : .identity
        }
    }

    required init?(coder: NSCoder) { fatalError() }
}

private class AccessoryGap: UIView {
    init(width: CGFloat) {
        super.init(frame: .zero)
        backgroundColor = .clear
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: width),
            heightAnchor.constraint(equalToConstant: 1),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}

// MARK: - Syntax highlighting
//
// Patterns ported from the VSCode TextMate grammar at
// tools/vscode-med/syntaxes/med.tmLanguage.json — keep the two in sync if the
// .med language evolves.

// Scripts are mostly prose, so they read in the body font (17pt at the default size, scaled
// with Dynamic Type). Computed so a size change in Settings takes effect the next time the
// text is highlighted.
var medFont: UIFont {
    UIFont.preferredFont(forTextStyle: .body)
}

// A space in a proportional font is narrow, so two-space indents nearly vanish. Leading
// spaces get extra kerning to be as wide as a monospaced space.
private func medIndentKern(for font: UIFont) -> CGFloat {
    let spaceWidth = (" " as NSString).size(withAttributes: [.font: font]).width
    return max(0, font.pointSize * 0.6 - spaceWidth)
}

private let medLeadingSpaces = try! NSRegularExpression(pattern: "^ +", options: [.anchorsMatchLines])

// Quick-edit chips: padding around the glyphs, and the extra room kerned on each side of a target.
private let medChipPadding = CGSize(width: 6, height: 5)
private let medChipGap: CGFloat = 9

private let medParagraphStyle: NSParagraphStyle = {
    let p = NSMutableParagraphStyle()
    p.headIndent = 24        // wrapped continuations indent by 24pt
    p.firstLineHeadIndent = 0
    p.lineSpacing = 11      // just enough that chips on neighboring lines keep ~1.5pt apart
    p.paragraphSpacing = 0
    return p
}()

private var medBaseAttributes: [NSAttributedString.Key: Any] { [
    .font: medFont,
    .foregroundColor: UIColor.label,
    .paragraphStyle: medParagraphStyle,
] }

private struct MedSyntaxRule {
    let regex: NSRegularExpression
    /// group index → color. 0 = whole match.
    let groupColors: [Int: UIColor]
}

/// Durations' colour: a warm sand, so "how long" doesn't look like the repeats' blue.
let medTimeColor = UIColor { traits in
    traits.userInterfaceStyle == .dark
        ? UIColor(red: 0.85, green: 0.70, blue: 0.48, alpha: 1)
        : UIColor(red: 0.62, green: 0.45, blue: 0.22, alpha: 1)
}

private let medSyntaxRules: [MedSyntaxRule] = {
    func rx(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
    }
    let secondary = UIColor.secondaryLabel
    let pool = UIColor.systemPurple
    let count = UIColor.systemBlue
    let time = medTimeColor
    let pause = UIColor.systemOrange
    let gender = UIColor.systemPink
    let weight = UIColor.systemBrown
    return [
        MedSyntaxRule(regex: rx(#"\A\s*(#)[ \t]*(.*?)(?:[ \t]+((?:#\S+[ \t]*)+))?[ \t]*$"#),
                      groupColors: [0: secondary]),
        MedSyntaxRule(regex: rx(#"^[ \t]*#[ \t]*(#\S+(?:[ \t]+#\S+)*)[ \t]*$|^[ \t]*(#\S+(?:[ \t]+#\S+)*)[ \t]*$"#),
                      groupColors: [0: secondary]),
        MedSyntaxRule(regex: rx(#"^\s*#.*$"#),
                      groupColors: [0: secondary]),
        MedSyntaxRule(regex: rx(#"^[ \t]*(~)[ \t]*([A-Za-z0-9_]+)[ \t]*$"#),
                      groupColors: [1: pool, 2: pool]),
        MedSyntaxRule(regex: rx(#"(?:^|(?<=[\s\]]))(?:×|x)\d+(?=$|[\s\[\]‖|])"#),
                      groupColors: [0: count]),
        MedSyntaxRule(regex: rx(#"[\[\]]"#),
                      groupColors: [0: count]),
        MedSyntaxRule(regex: rx(#"‖|\|\|"#),
                      groupColors: [0: pause]),
        MedSyntaxRule(regex: rx(#"(↓(?=\d)|⏳)[ \t]*(\d+(?:\.\d+)?)?([″"′'])?"#),
                      groupColors: [1: pause, 2: time, 3: time]),
        MedSyntaxRule(regex: rx(#"\b(\d+(?:\.\d+)?)([″"])"#),
                      groupColors: [1: time, 2: time]),
        MedSyntaxRule(regex: rx(#"\b(\d+(?:\.\d+)?)([′'])"#),
                      groupColors: [1: time, 2: time]),
        MedSyntaxRule(regex: rx(#"·+"#),
                      groupColors: [0: pause]),
        MedSyntaxRule(regex: rx(#"(~)([A-Za-z_][A-Za-z0-9_]*)(?:(=)([A-Za-z_][A-Za-z0-9_]*))?"#),
                      groupColors: [1: pool, 2: pool, 3: pool, 4: pool]),
        MedSyntaxRule(regex: rx(#"[♀♂]"#),
                      groupColors: [0: gender]),
        MedSyntaxRule(regex: rx(#"🪨"#),
                      groupColors: [0: weight]),
    ]
}()

private func applyMedHighlights(to textView: UITextView) {
    let storage = textView.textStorage
    let full = NSRange(location: 0, length: storage.length)
    guard full.length > 0 else {
        textView.typingAttributes = medBaseAttributes
        return
    }
    let savedSelection = textView.selectedRange
    let text = textView.text ?? ""
    storage.beginEditing()
    storage.setAttributes(medBaseAttributes, range: full)
    let kern = medIndentKern(for: medFont)
    medLeadingSpaces.enumerateMatches(in: text, options: [], range: full) { match, _, _ in
        guard let r = match?.range else { return }
        storage.addAttribute(.kern, value: kern, range: r)
    }
    for rule in medSyntaxRules {
        rule.regex.enumerateMatches(in: text, options: [], range: full) { match, _, _ in
            guard let match = match else { return }
            for (group, color) in rule.groupColors {
                guard group < match.numberOfRanges else { continue }
                let r = match.range(at: group)
                guard r.location != NSNotFound, r.length > 0 else { continue }
                storage.addAttribute(.foregroundColor, value: color, range: r)
            }
        }
    }
    // What a tap edits directly sits on a rounded chip, so it reads as tappable. Kern room on
    // both sides of each target so its chip's padding doesn't crowd the neighboring text.
    let ns = text as NSString
    func addGap(at index: Int) {
        guard index >= 0, index < storage.length else { return }
        let existing = (storage.attribute(.kern, at: index, effectiveRange: nil) as? CGFloat) ?? 0
        storage.addAttribute(.kern, value: existing + medChipGap, range: NSRange(location: index, length: 1))
    }
    let outside = (textView as? MedTextView)?.outsideText ?? ""
    let targets = MedQuickEdit.allTargets(in: text, outside: outside)
    let chipStarts = Set(targets.compactMap { target -> Int? in
        if case .pool = target { return nil }
        return target.isBlock ? nil : target.hitRange.location
    })
    // Repeat counts draw no chip: they're a note on their box, a little smaller and bolder,
    // in the box's colour.
    let countFont = medCountFont
    for target in targets {
        guard case .value(let edit) = target, edit.kind == .repeatCount,
              NSMaxRange(edit.hitRange) <= storage.length else { continue }
        storage.addAttributes([.font: countFont,
                               .foregroundColor: UIColor.systemBlue.withAlphaComponent(0.75)],
                              range: edit.hitRange)
    }
    // A pause alone on its line is a step of its own, a rest: quiet grey text, no chip.
    for target in targets {
        guard case .value(let edit) = target, NSMaxRange(edit.hitRange) <= storage.length,
              medIsBlockPause(edit, in: ns) else { continue }
        storage.addAttribute(.foregroundColor, value: UIColor.secondaryLabel, range: edit.hitRange)
    }
    for target in targets
    where !target.isBlock && target.hitRange.length > 0 && NSMaxRange(target.hitRange) <= storage.length {
        // Pool references draw no chip, so they need no room of their own, except before a
        // chip that follows them, which would otherwise crowd the link.
        if case .pool = target {
            var next = NSMaxRange(target.hitRange)
            while next < ns.length, ns.character(at: next) == 32 || ns.character(at: next) == 9 { next += 1 }
            if chipStarts.contains(next) { addGap(at: NSMaxRange(target.hitRange) - 1) }
            continue
        }
        // A pause alone on its line has no chip, so no room either: it starts where the
        // lines around it do.
        // Repeat counts draw no chip either, so no gap after them: a count at a line's end
        // reaches the text's right edge, 12pt inside its box like the left side.
        if case .value(let edit) = target, medIsBlockPause(edit, in: ns) || edit.kind == .repeatCount { continue }
        let before = target.hitRange.location - 1
        if before >= 0, ns.character(at: before) != 10 { addGap(at: before) }
        addGap(at: NSMaxRange(target.hitRange) - 1)
    }
    if let boxView = textView as? MedTextView {
        layOutRepeats(in: boxView, storage: storage, text: ns, targets: targets)
    }
    (textView as? MedTextView)?.setChipsNeedUpdate()
    // Diagnosed as a whole meditation, then shifted back to the script's own positions.
    let outsideLength = (outside as NSString).length
    for whole in MeditationParser.diagnose(outside + text) where whole.range.location >= outsideLength {
        let range = NSRange(location: whole.range.location - outsideLength, length: whole.range.length)
        guard NSMaxRange(range) <= storage.length else { continue }
        storage.addAttributes([
            .underlineStyle: NSUnderlineStyle.thick.rawValue | NSUnderlineStyle.patternDot.rawValue,
            .underlineColor: UIColor.systemRed,
        ], range: range)
    }
    let medView = textView as? MedTextView
    storage.endEditing()
    medView?.isAdjustingSelection = true
    textView.selectedRange = savedSelection
    medView?.isAdjustingSelection = false
    textView.typingAttributes = medBaseAttributes
}

/// Repeat counts: a note on their box, a little smaller and bolder than the text.
var medCountFont: UIFont { UIFont.systemFont(ofSize: medFont.pointSize * 0.85, weight: .semibold) }

/// A box's closing line that's just its bracket and count, `] ×6`: shrunk away, with the count
/// drawn on the box's bottom edge instead.
func medIsEdgeCountLine(_ line: String) -> Bool {
    line.trimmingCharacters(in: .whitespacesAndNewlines)
        .range(of: #"^\][ \t]*[×x]\d+$"#, options: .regularExpression) != nil
}

/// A pause, break, countdown or dots alone on its line (indentation aside): a step of its own,
/// rather than a pause inside or after a line that's spoken.
func medIsBlockPause(_ edit: MedValueEdit, in ns: NSString) -> Bool {
    guard edit.kind != .repeatCount, NSMaxRange(edit.hitRange) <= ns.length else { return false }
    let line = ns.substring(with: ns.lineRange(for: edit.hitRange))
    return line.trimmingCharacters(in: .whitespacesAndNewlines) == ns.substring(with: edit.hitRange)
}

/// Extra room before a line's own `×N`, so it reads as applying to the whole line.
let medCountGap: CGFloat = 14

/// `~name`, as written: a reference to a pool, or to a remembered pick.
let medPoolReference = try! NSRegularExpression(pattern: #"~[A-Za-z0-9_]+"#)

/// The script without the blank lines (and spaces) at its end.
func medTrimmingTrailingBlankLines(_ script: String) -> String {
    var end = script.endIndex
    while end > script.startIndex, script[script.index(before: end)].isWhitespace {
        end = script.index(before: end)
    }
    return String(script[..<end])
}

// MARK: - Repeat boxes and right-aligned pauses

/// Room above a box's first line and below its last, so neighboring boxes and chips stay apart.
private let medBoxSpacing: CGFloat = 6
/// How far each box inside another draws in from the right edge.
private let medBoxNest: CGFloat = 10
/// How far a box sits in from each side of the editor: where the pool cards' edges are.
private let medBoxEdge: CGFloat = 8

/// Spaces out the lines where boxes start and end, greys their brackets, and moves a pause
/// that ends a line to the right edge (inside any boxes around it).
private func layOutRepeats(in textView: MedTextView, storage: NSTextStorage, text ns: NSString,
                           targets: [MedQuickEditTarget]) {
    let boxes = MedRepeatLayout.boxes(in: ns as String)
    textView.repeatBoxes = boxes

    var spaceBefore: [Int: Int] = [:]
    var spaceAfter: [Int: Int] = [:]
    for box in boxes where box.isMultiLine {
        spaceBefore[box.firstLine.location, default: 0] += 1
        spaceAfter[box.lastLine.location, default: 0] += 1
    }
    for location in Set(spaceBefore.keys).union(spaceAfter.keys) {
        let paragraph = ns.paragraphRange(for: NSRange(location: location, length: 0))
        guard paragraph.length > 0 else { continue }
        let style = medParagraphStyle.mutableCopy() as! NSMutableParagraphStyle
        style.paragraphSpacingBefore = CGFloat(spaceBefore[location] ?? 0) * medBoxSpacing
        style.paragraphSpacing = CGFloat(spaceAfter[location] ?? 0) * medBoxSpacing
        storage.addAttribute(.paragraphStyle, value: style, range: paragraph)
    }
    // The brackets are the box's edges now: they stay in the text, unseen. A `[` alone on its
    // line shrinks to a thin strip at the top of its box.
    for box in boxes where box.isMultiLine {
        for line in [box.firstLine, box.lastLine] {
            let text = ns.substring(with: line)
            let lead = text.prefix { $0 == " " || $0 == "\t" }.utf16.count
            let at = line.location + lead
            guard at < ns.length, [0x5B, 0x5D].contains(ns.character(at: at)) else { continue }
            // While typing, the brackets show (quietly), so you can see what you'd delete.
            guard !textView.showsSource else {
                storage.addAttribute(.foregroundColor, value: UIColor.tertiaryLabel,
                                     range: NSRange(location: at, length: 1))
                continue
            }
            storage.addAttribute(.foregroundColor, value: UIColor.clear,
                                 range: NSRange(location: at, length: 1))
            let edge = line == box.lastLine && medIsEdgeCountLine(text)
            if edge {
                // The box's bottom edge runs through the middle of this line (drawRepeatBoxes),
                // so nothing more goes under it. Its height is left alone: a minimum/maximum line
                // height here made TextKit 2 skip laying out the line at all, so the count wasn't
                // drawn and the box, measured from its caret rects, collapsed to a strip.
                let paragraph = ns.paragraphRange(for: NSRange(location: line.location, length: 0))
                let current = storage.attribute(.paragraphStyle, at: line.location, effectiveRange: nil)
                    as? NSParagraphStyle ?? medParagraphStyle
                let style = current.mutableCopy() as! NSMutableParagraphStyle
                style.paragraphSpacing = 0
                storage.addAttribute(.paragraphStyle, value: style, range: paragraph)
            }
            if line == box.firstLine && text.trimmingCharacters(in: .whitespaces) == "[" {
                let paragraph = ns.paragraphRange(for: NSRange(location: line.location, length: 0))
                let current = storage.attribute(.paragraphStyle, at: line.location, effectiveRange: nil)
                    as? NSParagraphStyle ?? medParagraphStyle
                let style = current.mutableCopy() as! NSMutableParagraphStyle
                style.minimumLineHeight = 2
                style.maximumLineHeight = 2
                style.lineSpacing = 0
                storage.addAttribute(.paragraphStyle, value: style, range: paragraph)
            }
        }
    }

    // Where a chip is drawn: values that aren't repeat counts or pauses alone on their line.
    let chipStarts = Set(targets.compactMap { target -> Int? in
        guard case .value(let edit) = target, !target.isBlock, edit.kind != .repeatCount,
              !medIsBlockPause(edit, in: ns) else { return nil }
        return edit.hitRange.location
    })
    // Inside a box, a line's own indentation takes no room: the box shows the nesting, and its
    // text starts 12pt inside the box, as in the pool cards (a box inside another, one step in).
    var lineStart = textView.showsSource ? ns.length : 0
    while lineStart < ns.length {
        let line = ns.lineRange(for: NSRange(location: lineStart, length: 0))
        defer { lineStart = NSMaxRange(line) }
        let inside = boxes.filter { $0.isMultiLine && $0.firstLine.location < line.location && $0.lastLine.location > line.location }.count
        guard inside > 0 else { continue }
        let text = ns.substring(with: line)
        let lead = text.prefix { $0 == " " || $0 == "\t" }.utf16.count
        if lead > 0 {
            storage.addAttributes([.font: UIFont.systemFont(ofSize: 0.01), .kern: 0],
                                  range: NSRange(location: line.location, length: lead))
            // A chip that starts the line keeps its padding's worth of room, so the chip, not
            // its text, lines up with the lines around it.
            if chipStarts.contains(line.location + lead) {
                storage.addAttribute(.kern, value: medChipPadding.width,
                                     range: NSRange(location: line.location + lead - 1, length: 1))
            }
        }
        let indent = CGFloat(inside - 1) * medBoxNest
        if indent > 0 {
            let current = storage.attribute(.paragraphStyle, at: line.location, effectiveRange: nil)
                as? NSParagraphStyle ?? medParagraphStyle
            let style = current.mutableCopy() as! NSMutableParagraphStyle
            style.firstLineHeadIndent = indent
            style.headIndent = indent
            storage.addAttribute(.paragraphStyle, value: style, range: line)
        }
    }

    // A pause, dots, countdown or repeat count that ends its line sits at the right edge, so a
    // count reads as applying to its whole box.
    let available = textView.textContainer.size.width - 2 * textView.textContainer.lineFragmentPadding
    textView.highlightedWidth = textView.textContainer.size.width
    guard available > 80, available < 4000 else { return }
    for target in targets {
        guard case .value(let edit) = target, [.pause, .dots, .countdown, .repeatCount].contains(edit.kind) else { continue }
        // A count on its box's bottom edge stays clear of the box's rounded corner.
        let onEdge = !textView.showsSource && edit.kind == .repeatCount
            && medIsEdgeCountLine(ns.substring(with: ns.lineRange(for: edit.hitRange)))
        let hit = edit.hitRange
        var lineStart = 0, lineEnd = 0, contentsEnd = 0
        ns.getLineStart(&lineStart, end: &lineEnd, contentsEnd: &contentsEnd, for: NSRange(location: hit.location, length: 0))
        let after = ns.substring(with: NSRange(location: NSMaxRange(hit), length: contentsEnd - NSMaxRange(hit)))
        guard after.trimmingCharacters(in: .whitespaces).isEmpty, hit.location > lineStart else { continue }
        let before = ns.substring(with: NSRange(location: lineStart, length: hit.location - lineStart))
        guard before.contains(where: { !$0.isWhitespace }), before.last == " " || before.last == "\t" else { continue }
        let depth = boxes.filter { $0.isMultiLine && $0.firstLine.location < lineStart && $0.lastLine.location > lineStart }.count
        let line = NSRange(location: lineStart, length: NSMaxRange(hit) - lineStart)
        let width = storage.attributedSubstring(from: line)
            .boundingRect(with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude),
                          options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).width
        // Repeat counts line up in one column, clear of the boxes' rounded corners; only a count
        // on a nested box's edge moves in with its box.
        let inset = edit.kind == .repeatCount
            ? CGFloat(onEdge ? depth : max(0, depth - 1)) * medBoxNest
            : CGFloat(depth) * medBoxNest
        let room = available - 2 - inset - width
        guard room > 1 else { continue }
        let space = hit.location - 1
        let existing = (storage.attribute(.kern, at: space, effectiveRange: nil) as? CGFloat) ?? 0
        storage.addAttribute(.kern, value: existing + room, range: NSRange(location: space, length: 1))
    }
}

// MARK: - Pool item field

/// The part of `range` that Make Pool takes, when it's text that could become a pool item
/// (something on one line): surrounding spaces trimmed, and trailing pauses, times, bells and
/// repeat counts (words with no letters) left in place, so the timing stays where it was.
func medExtractableRange(_ range: NSRange, in text: String) -> NSRange? {
    let ns = text as NSString
    guard range.length > 0, NSMaxRange(range) <= ns.length else { return nil }
    var start = range.location
    var end = NSMaxRange(range)
    func isSpace(_ i: Int) -> Bool { ns.character(at: i) == 0x20 || ns.character(at: i) == 0x09 }
    while start < end, isSpace(start) { start += 1 }
    while end > start, isSpace(end - 1) { end -= 1 }
    guard end > start else { return nil }
    guard !ns.substring(with: NSRange(location: start, length: end - start)).contains(where: \.isNewline) else { return nil }
    // Drop trailing words with no letters, unless that leaves nothing.
    var kept = end
    while kept > start {
        var wordStart = kept
        while wordStart > start, !isSpace(wordStart - 1) { wordStart -= 1 }
        let word = ns.substring(with: NSRange(location: wordStart, length: kept - wordStart))
        guard wordStart > start, !word.contains(where: { $0.isLetter || $0 == "~" }) else { break }
        kept = wordStart
        while kept > start, isSpace(kept - 1) { kept -= 1 }
    }
    return NSRange(location: start, length: kept - start)
}

/// A one-item text field for a pool's well: script syntax colors, Return for the next item, and
/// a keyboard bar with the pool menu and the pause symbols an item most often needs.
struct MedItemField: UIViewRepresentable {
    @Binding var text: String
    /// Pools and remembered picks the script defines, for the `~…` menu.
    let references: (pools: [String], picks: [String])
    /// Commented-out items read as off: dimmed and struck through.
    var dimmed = false
    /// Becomes first responder when this turns true.
    var focused = false
    var onFocus: () -> Void = {}
    var onBlur: () -> Void = {}
    var onSubmit: () -> Void = {}
    /// Make Pool… on selected text in the item: the range to take out.
    var onExtract: ((NSRange) -> Void)? = nil
    /// Tapping a `~name` reference jumps to that well instead of placing the cursor.
    var onOpenPool: ((String) -> Void)? = nil
    /// Script rows: Return splits the line at the caret, handing over the text after it (the
    /// field keeps the text before). Without it, Return calls `onSubmit`.
    var onSplit: ((String) -> Void)? = nil
    /// Script rows: backspace with the caret at the very start.
    var onBackspaceAtStart: (() -> Void)? = nil
    /// Script rows: pasted text with line breaks. The field keeps the text before the paste
    /// plus its first line; this gets the other lines and the text that was after the paste.
    var onPasteLines: ((_ lines: [String], _ rest: String) -> Void)? = nil
    /// Where the caret goes when the field takes focus (nil: wherever the tap put it).
    var caret: Int? = nil
    /// Script rows: indent, outdent and the line menu in the keyboard bar.
    var lineActions: MedLineActions? = nil
    /// Bumped when the text was changed from outside: the field takes it even while typing.
    var textRevision = 0
    /// Pool items: a long press on the field while it isn't being edited picks the item up to
    /// drag it, with the finger's height in the window. While editing, a long press is the
    /// text view's own (the loupe, selection).
    var onReorder: ((_ state: UIGestureRecognizer.State, _ y: CGFloat) -> Void)? = nil
    /// The keyboard starts the line with a capital letter, as in a sentence.
    var capitalizes = false

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextView {
        let field = MedItemTextView()
        field.isScrollEnabled = false
        field.backgroundColor = .clear
        // Chips stand a little proud of the line; room for them, and let them draw outside.
        field.textContainerInset = UIEdgeInsets(top: 2, left: 0, bottom: 2, right: 0)
        field.clipsToBounds = false
        field.textContainer.lineFragmentPadding = 0
        field.autocorrectionType = .no
        field.autocapitalizationType = capitalizes ? .sentences : .none
        field.smartQuotesType = .no
        field.smartDashesType = .no
        if #available(iOS 17.0, *) { field.inlinePredictionType = .no }
        field.returnKeyType = .next
        field.delegate = context.coordinator
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.inputAccessoryView = makeItemToolbar(
            for: field, references: references,
            onAddTiming: { [weak coordinator = context.coordinator] kind in coordinator?.addTiming(kind) },
            lineActions: lineActions == nil ? nil : { [weak coordinator = context.coordinator] in coordinator?.parent.lineActions })
        field.onBackspaceAtStart = { [weak coordinator = context.coordinator] in
            guard let handler = coordinator?.parent.onBackspaceAtStart else { return false }
            handler()
            return true
        }
        field.text = text
        context.coordinator.recolor(field)
        // A tap on a `~name` reference jumps to that well rather than placing the cursor.
        context.coordinator.field = field
        let tap = UITapGestureRecognizer(target: context.coordinator,
                                         action: #selector(Coordinator.handleRefTap))
        tap.delegate = context.coordinator
        field.addGestureRecognizer(tap)
        context.coordinator.refTap = tap
        let press = UILongPressGestureRecognizer(target: context.coordinator,
                                                 action: #selector(Coordinator.handleReorderPress))
        press.minimumPressDuration = 0.35
        press.allowableMovement = 12
        press.delegate = context.coordinator
        field.addGestureRecognizer(press)
        context.coordinator.reorderPress = press
        return field
    }

    func updateUIView(_ field: UITextView, context: Context) {
        context.coordinator.parent = self
        let capitalization: UITextAutocapitalizationType = capitalizes ? .sentences : .none
        if field.autocapitalizationType != capitalization {
            field.autocapitalizationType = capitalization
            if field.isFirstResponder { field.reloadInputViews() }
        }
        // While typing, the field is the source of truth; a stale binding must not reset it,
        // unless the text was changed from outside on purpose.
        let revised = textRevision != context.coordinator.appliedRevision
        context.coordinator.appliedRevision = textRevision
        if field.text != text, !field.isFirstResponder || revised {
            let selection = field.selectedRange
            field.text = text
            if field.isFirstResponder {
                let length = (text as NSString).length
                field.selectedRange = NSRange(location: min(selection.location, length), length: 0)
            }
        }
        if field.markedTextRange == nil { context.coordinator.recolor(field) }
        if focused, !field.isFirstResponder {
            let caret = self.caret
            DispatchQueue.main.async {
                field.becomeFirstResponder()
                if let caret {
                    let length = (field.text as NSString? ?? "").length
                    field.selectedRange = NSRange(location: min(max(0, caret), length), length: 0)
                }
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let width = proposal.width ?? 300
        let fitted = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: max(fitted.height, medFont.lineHeight))
    }

    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate,
                             UIPopoverPresentationControllerDelegate {
        var parent: MedItemField
        var appliedRevision = 0
        weak var field: UITextView?
        var refTap: UITapGestureRecognizer?
        var reorderPress: UILongPressGestureRecognizer?
        /// The well a tap would jump to, found as the tap begins.
        private var pendingPool: String?
        /// The time, pause or count a tap would edit, found as the tap begins.
        private var pendingValue: MedValueEdit?
        init(_ parent: MedItemField) { self.parent = parent }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            guard text.contains("\n") || text.contains("\r") else { return true }
            let current = (textView.text ?? "") as NSString
            let before = current.substring(to: range.location)
            let after = current.substring(from: NSMaxRange(range))
            if text == "\n", let onSplit = parent.onSplit {
                textView.text = before
                textViewDidChange(textView)
                onSplit(after)
                return false
            }
            if text != "\n", let onPasteLines = parent.onPasteLines {
                let lines = text.replacingOccurrences(of: "\r\n", with: "\n")
                    .replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
                textView.text = before + lines[0]
                textViewDidChange(textView)
                onPasteLines(Array(lines.dropFirst()), after)
                return false
            }
            parent.onSubmit()
            return false
        }

        // MARK: Tap a reference to jump to its well

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if gestureRecognizer === reorderPress {
                return parent.onReorder != nil && field?.isFirstResponder == false
            }
            guard gestureRecognizer === refTap else { return true }
            guard let field else { return false }
            let point = gestureRecognizer.location(in: field)
            pendingValue = parent.dimmed ? nil : valueEdit(at: point, in: field)
            // Without a handler, a reference tap places the cursor as usual.
            pendingPool = pendingValue == nil && parent.onOpenPool != nil ? poolRef(at: point, in: field) : nil
            return pendingValue != nil || pendingPool != nil
        }

        /// The time, pause or count whose chip is under `point`, as in the script editor.
        private func valueEdit(at point: CGPoint, in field: UITextView) -> MedValueEdit? {
            for target in MedItemTextView.valueTargets(in: field.text ?? "") {
                guard case .value(let edit) = target else { continue }
                let hit = MedTextView.chipRects(for: target, in: field).contains { chip in
                    let dx = max(4, (36 - chip.width) / 2)
                    return chip.insetBy(dx: -dx, dy: -4).contains(point)
                }
                if hit { return edit }
            }
            return nil
        }

        private func presentValue(_ edit: MedValueEdit, from field: UITextView) {
            guard let presenter = field.medTopViewController() else { return }
            // Typing while the popover is up would shift the text it's editing.
            field.resignFirstResponder()
            var range = edit.valueRange
            var current = ((field.text ?? "") as NSString).substring(with: range)
            var hit = edit.hitRange
            weak var shown: UIViewController?
            let popover = MedValuePopover(edit: edit, onChange: { [weak self, weak field] value in
                guard let self, let field else { return }
                let ns = (field.text ?? "") as NSString
                guard NSMaxRange(range) <= ns.length, ns.substring(with: range) == current else { return }
                let replacement = edit.text(for: value)
                field.text = ns.replacingCharacters(in: range, with: replacement)
                let newLength = (replacement as NSString).length
                hit.length += newLength - range.length
                range.length = newLength
                current = replacement
                self.textViewDidChange(field)
            }, onRemove: { [weak self, weak field] in
                if let self, let field {
                    let ns = (field.text ?? "") as NSString
                    if NSMaxRange(hit) <= ns.length {
                        field.text = ns.replacingCharacters(in: MedValueEdit.removalRange(for: hit, in: ns), with: "")
                        self.textViewDidChange(field)
                    }
                }
                shown?.dismiss(animated: true)
            })
            let host = UIHostingController(rootView: popover)
            shown = host
            host.sizingOptions = .preferredContentSize
            host.modalPresentationStyle = .popover
            if let pop = host.popoverPresentationController {
                pop.sourceView = field
                pop.sourceRect = MedTextView.chipRects(for: edit.hitRange, in: field).first ?? .zero
                pop.permittedArrowDirections = [.up, .down]
                pop.delegate = self
            }
            presenter.present(host, animated: true)
        }

        /// Keep the popover a popover on iPhone instead of turning it into a sheet.
        func adaptivePresentationStyle(for controller: UIPresentationController,
                                       traitCollection: UITraitCollection) -> UIModalPresentationStyle {
            .none
        }

        /// The field's own tap waits for ours, which fails at once unless it landed on a reference.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            // The field's own long presses wait for the reorder press, which fails at once
            // while the field is being edited (or can't be reordered).
            if gestureRecognizer === reorderPress, let field {
                guard otherGestureRecognizer is UILongPressGestureRecognizer,
                      let view = otherGestureRecognizer.view, view.isDescendant(of: field) else { return false }
                return true
            }
            guard gestureRecognizer === refTap, let field,
                  let other = otherGestureRecognizer as? UITapGestureRecognizer,
                  other.numberOfTapsRequired == 1,
                  let view = other.view, view.isDescendant(of: field) else { return false }
            return true
        }

        @objc func handleReorderPress(_ press: UILongPressGestureRecognizer) {
            if press.state == .began {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            }
            parent.onReorder?(press.state, press.location(in: nil).y)
        }

        @objc func handleRefTap() {
            if let edit = pendingValue, let field {
                pendingValue = nil
                presentValue(edit, from: field)
                return
            }
            guard let pool = pendingPool else { return }
            pendingPool = nil
            parent.onOpenPool?(pool)
        }

        /// The well a `~name` reference under `point` draws from (the pool after `=`, if any), or nil.
        private func poolRef(at point: CGPoint, in field: UITextView) -> String? {
            guard let position = field.closestPosition(to: point) else { return nil }
            let offset = field.offset(from: field.beginningOfDocument, to: position)
            let text = field.text ?? ""
            let ns = text as NSString
            let regex = try! NSRegularExpression(
                pattern: #"(~)([A-Za-z_][A-Za-z0-9_]*)(?:(=)([A-Za-z_][A-Za-z0-9_]*))?"#)
            for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                guard NSLocationInRange(offset, match.range)
                        || offset == NSMaxRange(match.range) else { continue }
                let drawn = match.range(at: 4).location != NSNotFound ? match.range(at: 4) : match.range(at: 2)
                return ns.substring(with: drawn)
            }
            return nil
        }

        func textViewDidChange(_ textView: UITextView) {
            parent.text = textView.text
            guard textView.markedTextRange == nil else { return }
            recolor(textView)
        }

        /// The keyboard bar's timing menu: puts the timing in, then opens its popover.
        func addTiming(_ kind: MedTimingKind) {
            guard let field, !parent.dimmed, let start = kind.insert(into: field) else { return }
            textViewDidChange(field)
            field.layoutIfNeeded()
            let edit = MedItemTextView.valueTargets(in: field.text ?? "").lazy.compactMap { target -> MedValueEdit? in
                if case .value(let edit) = target, edit.hitRange.location == start { return edit }
                return nil
            }.first
            if let edit { presentValue(edit, from: field) }
        }

        func textViewDidBeginEditing(_ textView: UITextView) { parent.onFocus() }
        func textViewDidEndEditing(_ textView: UITextView) { parent.onBlur() }

        func textView(_ textView: UITextView, editMenuForTextIn range: NSRange,
                      suggestedActions: [UIMenuElement]) -> UIMenu? {
            guard let onExtract = parent.onExtract,
                  let selection = medExtractableRange(range, in: textView.text ?? "") else { return nil }
            let make = UIAction(title: "Make Pool…", image: UIImage(systemName: "tray")) { [weak textView] _ in
                // The binding follows the field only while typing; bring it up to date first.
                if let textView { self.parent.text = textView.text }
                onExtract(selection)
            }
            return UIMenu(children: [make] + suggestedActions)
        }

        func recolor(_ field: UITextView) {
            let storage = field.textStorage
            let full = NSRange(location: 0, length: storage.length)
            let base: [NSAttributedString.Key: Any] = [
                .font: medFont,
                .foregroundColor: parent.dimmed ? UIColor.secondaryLabel : UIColor.label,
            ]
            field.typingAttributes = base
            guard full.length > 0 else { return }
            let selection = field.selectedRange
            let text = field.text ?? ""
            storage.beginEditing()
            storage.setAttributes(base, range: full)
            if parent.dimmed {
                storage.addAttributes([.strikethroughStyle: NSUnderlineStyle.single.rawValue,
                                       .strikethroughColor: UIColor.secondaryLabel], range: full)
            } else {
                for rule in medSyntaxRules {
                    rule.regex.enumerateMatches(in: text, options: [], range: full) { match, _, _ in
                        guard let match else { return }
                        for (group, color) in rule.groupColors where group < match.numberOfRanges {
                            let r = match.range(at: group)
                            guard r.location != NSNotFound, r.length > 0 else { continue }
                            storage.addAttribute(.foregroundColor, value: color, range: r)
                        }
                    }
                }
                // Room on each side of a time or pause, as in the script, so its chip doesn't
                // crowd the words next to it.
                let ns = text as NSString
                func addGap(at index: Int) {
                    guard index >= 0, index < storage.length else { return }
                    let existing = (storage.attribute(.kern, at: index, effectiveRange: nil) as? CGFloat) ?? 0
                    storage.addAttribute(.kern, value: existing + medChipGap, range: NSRange(location: index, length: 1))
                }
                // A `~name` link draws no chip, so it needs room only before a chip right after
                // it, which would otherwise crowd it (as in the script).
                let chipStarts = Set(MedItemTextView.valueTargets(in: text).compactMap { target -> Int? in
                    if case .value(let edit) = target, medIsBlockPause(edit, in: ns) { return nil }
                    return target.hitRange.location
                })
                medPoolReference.enumerateMatches(in: text, range: full) { match, _, _ in
                    guard let range = match?.range else { return }
                    var next = NSMaxRange(range)
                    while next < ns.length, ns.character(at: next) == 32 || ns.character(at: next) == 9 { next += 1 }
                    if chipStarts.contains(next) { addGap(at: NSMaxRange(range) - 1) }
                }
                for target in MedItemTextView.valueTargets(in: text)
                where target.hitRange.length > 0 && NSMaxRange(target.hitRange) <= ns.length {
                    // A pause alone on its line is a rest, not a value in a sentence: quiet grey
                    // text, no chip, no room around it.
                    if case .value(let edit) = target, medIsBlockPause(edit, in: ns) {
                        storage.addAttribute(.foregroundColor, value: UIColor.secondaryLabel, range: edit.hitRange)
                        continue
                    }
                    // A repeat count is a note, not a chip: smaller, bolder, in the boxes' blue,
                    // set a little apart from the line it repeats.
                    if case .value(let edit) = target, edit.kind == .repeatCount {
                        storage.addAttributes([.font: medCountFont,
                                               .foregroundColor: UIColor.systemBlue.withAlphaComponent(0.75)],
                                              range: edit.hitRange)
                        let before = edit.hitRange.location - 1
                        if before >= 0, before < storage.length {
                            storage.addAttribute(.kern, value: medCountGap, range: NSRange(location: before, length: 1))
                        }
                        continue
                    }
                    addGap(at: target.hitRange.location - 1)
                    addGap(at: NSMaxRange(target.hitRange) - 1)
                }
            }
            storage.endEditing()
            field.selectedRange = selection
            (field as? MedItemTextView)?.showsChips = !parent.dimmed
            (field as? MedItemTextView)?.setChipsNeedUpdate()
        }
    }
}

/// A pool item's text view: draws the same rounded chips as the script behind each time,
/// pause and repeat count.
final class MedItemTextView: UITextView {
    var showsChips = true
    /// Called for a backspace with the caret at the very start; true if it handled it.
    var onBackspaceAtStart: (() -> Bool)?

    override func deleteBackward() {
        if selectedRange == NSRange(location: 0, length: 0), onBackspaceAtStart?() == true { return }
        super.deleteBackward()
    }
    private let chipView = UIView()
    private var chipLayers: [CALayer] = []
    private var chipsNeedUpdate = true
    private var chipWidth: CGFloat = 0

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        chipView.isUserInteractionEnabled = false
        chipView.backgroundColor = .clear
        insertSubview(chipView, at: 0)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The times, pauses and counts in an item. An item is one line on its own, so a leading
    /// `#` (commented out) or `~name` is never a title or a pool here.
    static func valueTargets(in text: String) -> [MedQuickEditTarget] {
        MedQuickEdit.allTargets(in: text, outside: " ").filter {
            if case .value = $0 { return true }
            return false
        }
    }

    func setChipsNeedUpdate() {
        chipsNeedUpdate = true
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if chipView.superview === self { sendSubviewToBack(chipView) }
        guard chipsNeedUpdate || bounds.width != chipWidth else { return }
        chipsNeedUpdate = false
        chipWidth = bounds.width
        updateChips()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        setChipsNeedUpdate()
    }

    private func updateChips() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        chipLayers.forEach { $0.removeFromSuperlayer() }
        chipLayers = []
        chipView.frame = CGRect(origin: .zero, size: bounds.size)
        guard showsChips else { return }
        var paths: [UIColor: UIBezierPath] = [:]
        let ns = (text ?? "") as NSString
        for target in Self.valueTargets(in: text ?? "") {
            if case .value(let edit) = target, medIsBlockPause(edit, in: ns) || edit.kind == .repeatCount { continue }
            let tint = target.tapTint
            let path = paths[tint] ?? UIBezierPath()
            for chip in MedTextView.chipRects(for: target, in: self) {
                path.append(UIBezierPath(roundedRect: chip, cornerRadius: min(8, chip.height / 2)))
            }
            paths[tint] = path
        }
        for (color, path) in paths {
            let resolved = color.resolvedColor(with: traitCollection)
            let layer = CAShapeLayer()
            layer.path = path.cgPath
            layer.fillColor = resolved.withAlphaComponent(0.10).cgColor
            layer.strokeColor = resolved.withAlphaComponent(0.35).cgColor
            layer.lineWidth = 0.75
            chipView.layer.addSublayer(layer)
            chipLayers.append(layer)
        }
    }
}

/// What a script row's keyboard bar can do to its line.
struct MedLineActions {
    var canIndent: Bool
    var canOutdent: Bool
    var indent: () -> Void
    var outdent: () -> Void
    var repeatLine: () -> Void
    var cutLine: () -> Void
    var copyLine: () -> Void
    var deleteLine: () -> Void
}

private func makeItemToolbar(for field: UITextView, references: (pools: [String], picks: [String]),
                             onAddTiming: @escaping (MedTimingKind) -> Void,
                             lineActions: (() -> MedLineActions?)? = nil) -> UIView {
    let bar = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
    bar.backgroundColor = .systemBackground.withAlphaComponent(0.55)
    bar.clipsToBounds = true

    let stack = UIStackView()
    stack.axis = .horizontal
    stack.alignment = .center
    stack.spacing = 2
    stack.translatesAutoresizingMaskIntoConstraints = false
    bar.contentView.addSubview(stack)

    let pools = SymbolButton(label: "~…", accessibilityLabel: "Insert a pool reference") {}
    pools.showsMenuAsPrimaryAction = true
    func insertAction(_ name: String) -> UIAction {
        UIAction(title: "~\(name)") { [weak field] _ in field?.insertText("~\(name)") }
    }
    var sections: [UIMenuElement] = []
    if !references.pools.isEmpty {
        sections.append(UIMenu(title: "Pools", options: .displayInline, children: references.pools.map(insertAction)))
    }
    if !references.picks.isEmpty {
        sections.append(UIMenu(title: "Remembered picks", options: .displayInline, children: references.picks.map(insertAction)))
    }
    if sections.isEmpty {
        sections.append(UIAction(title: "No pools defined yet", attributes: .disabled) { _ in })
    }
    pools.menu = UIMenu(children: sections)
    stack.addArrangedSubview(makeTimingMenuButton(onAdd: onAddTiming))
    stack.addArrangedSubview(pools)
    stack.addArrangedSubview(AccessoryGap(width: 12))
    for (label, char, name) in [("·", "·", "One second pause"), ("″", "\u{2033}", "Seconds marker")] {
        stack.addArrangedSubview(SymbolButton(label: label, accessibilityLabel: name) { [weak field] in
            field?.insertText(char)
        })
    }
    if let lineActions {
        // A script line: in and out of the repeat above it, and what to do with the whole line.
        stack.addArrangedSubview(AccessoryGap(width: 12))
        let outdent = AccessoryIconButton(systemName: "decrease.indent")
        outdent.accessibilityLabel = "Out of the repeat"
        outdent.addAction(UIAction { _ in lineActions()?.outdent() }, for: .touchUpInside)
        let indent = AccessoryIconButton(systemName: "increase.indent")
        indent.accessibilityLabel = "Into the repeat above"
        indent.addAction(UIAction { _ in lineActions()?.indent() }, for: .touchUpInside)
        let more = AccessoryIconButton(systemName: "ellipsis.circle")
        more.accessibilityLabel = "Line"
        more.showsMenuAsPrimaryAction = true
        more.menu = UIMenu(children: [UIDeferredMenuElement.uncached { completion in
            guard let actions = lineActions() else { return completion([]) }
            completion([
                UIAction(title: "Repeat Line", image: UIImage(systemName: "repeat")) { _ in actions.repeatLine() },
                UIMenu(options: .displayInline, children: [
                    UIAction(title: "Cut Line", image: UIImage(systemName: "scissors")) { _ in actions.cutLine() },
                    UIAction(title: "Copy Line", image: UIImage(systemName: "doc.on.doc")) { _ in actions.copyLine() },
                ]),
                UIAction(title: "Delete Line", image: UIImage(systemName: "trash"), attributes: .destructive) { _ in actions.deleteLine() },
            ])
        }])
        for button in [outdent, indent, more] {
            button.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                button.widthAnchor.constraint(equalToConstant: 40),
                button.heightAnchor.constraint(equalToConstant: 36),
            ])
            stack.addArrangedSubview(button)
        }
    }

    let done = AccessoryIconButton(systemName: "keyboard.chevron.compact.down")
    done.accessibilityLabel = "Dismiss keyboard"
    done.translatesAutoresizingMaskIntoConstraints = false
    done.addAction(UIAction { [weak field] _ in field?.resignFirstResponder() }, for: .touchUpInside)
    bar.contentView.addSubview(done)

    let topRule = UIView()
    topRule.translatesAutoresizingMaskIntoConstraints = false
    topRule.backgroundColor = .separator.withAlphaComponent(0.35)
    bar.contentView.addSubview(topRule)

    NSLayoutConstraint.activate([
        topRule.leadingAnchor.constraint(equalTo: bar.contentView.leadingAnchor),
        topRule.trailingAnchor.constraint(equalTo: bar.contentView.trailingAnchor),
        topRule.topAnchor.constraint(equalTo: bar.contentView.topAnchor),
        topRule.heightAnchor.constraint(equalToConstant: 0.5),
        stack.leadingAnchor.constraint(equalTo: bar.contentView.leadingAnchor, constant: 8),
        stack.topAnchor.constraint(equalTo: bar.contentView.topAnchor),
        stack.bottomAnchor.constraint(equalTo: bar.contentView.bottomAnchor),
        done.trailingAnchor.constraint(equalTo: bar.contentView.trailingAnchor, constant: -4),
        done.centerYAnchor.constraint(equalTo: bar.contentView.centerYAnchor),
        done.widthAnchor.constraint(equalToConstant: 48),
        done.heightAnchor.constraint(equalToConstant: 42),
    ])
    bar.frame = CGRect(x: 0, y: 0, width: 0, height: 48)
    return bar
}
