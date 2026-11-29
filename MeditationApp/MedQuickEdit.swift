import SwiftUI
import UIKit

// MARK: - Tap targets
//
// Small edits that shouldn't need the cursor: tapping a time, a repeat count or a pool
// in the script editor opens a popover or sheet, and the change is written back into the
// text. The `.med` text stays the only source of truth.

/// A number in the script that a popover can change: a pause, countdown, break, dots or repeat count.
struct MedValueEdit {
    enum Kind { case pause, countdown, breakRest, dots, repeatCount }

    let kind: Kind
    let value: Int
    /// The text an edit replaces. Empty for a bare `‖`, whose duration is inserted after it.
    let valueRange: NSRange
    /// The text a tap must land on.
    let hitRange: NSRange
    /// Written as `3′` rather than `180″`, so it steps by minutes.
    var minutes = false
    /// Written with `"` and `'` instead of `″` and `′`.
    var ascii = false
    /// `×` or `x`.
    var repeatSign = "\u{00D7}"

    var isDuration: Bool { kind == .pause || kind == .countdown || kind == .breakRest }

    var title: String {
        switch kind {
        case .pause, .dots: return "Pause"
        case .countdown: return "Countdown"
        case .breakRest: return "Break between rounds"
        case .repeatCount: return "Repeat"
        }
    }

    var bounds: ClosedRange<Int> {
        switch kind {
        case .pause, .countdown, .breakRest: return 1...3600
        case .dots: return 1...20
        case .repeatCount: return 1...99
        }
    }

    var smallStep: Int { isDuration && minutes ? 60 : 1 }
    var bigStep: Int? { isDuration ? (minutes ? 300 : 10) : nil }

    /// The values the slider steps through: fine where small values differ a lot, coarser
    /// further up, so one slider covers seconds to minutes.
    var sliderStops: [Int] {
        switch kind {
        case .pause, .countdown, .breakRest:
            return Array(1...20) + Array(stride(from: 25, through: 60, by: 5))
                + Array(stride(from: 75, through: 180, by: 15)) + Array(stride(from: 210, through: 600, by: 30))
                + Array(stride(from: 660, through: 1800, by: 60)) + Array(stride(from: 2100, through: 3600, by: 300))
        case .dots:
            return Array(1...20)
        case .repeatCount:
            return Array(1...20) + [25, 30, 40, 50]
        }
    }

    /// The script text for a value.
    func text(for value: Int) -> String {
        switch kind {
        case .pause, .countdown, .breakRest:
            return Self.durationText(value, ascii: ascii)
        case .dots:
            return String(repeating: "·", count: value)
        case .repeatCount:
            return "\(repeatSign)\(value)"
        }
    }

    /// How the popover shows a value: "22 sec", "1 min 30 sec", "4 times".
    func display(_ value: Int) -> String {
        switch kind {
        case .pause, .countdown, .breakRest, .dots:
            let m = value / 60, s = value % 60
            if m == 0 { return "\(s) sec" }
            return s == 0 ? "\(m) min" : "\(m) min \(s) sec"
        case .repeatCount:
            return value == 1 ? "once" : "\(value) times"
        }
    }

    /// A short label for a step or quick pick: "10s", "2m", "4×".
    func shortLabel(_ value: Int) -> String {
        switch kind {
        case .pause, .countdown, .breakRest, .dots:
            return value >= 60 && value % 60 == 0 ? "\(value / 60)m" : "\(value)s"
        case .repeatCount:
            return "\(value)×"
        }
    }

    /// What Remove takes out for a token at `hit`: the token, and the spaces before it (or,
    /// at the start of a line's text, after it), so no double space or stray indent is left.
    static func removalRange(for hit: NSRange, in ns: NSString) -> NSRange {
        func isSpace(_ i: Int) -> Bool { ns.character(at: i) == 0x20 || ns.character(at: i) == 0x09 }
        var start = hit.location
        var end = NSMaxRange(hit)
        while start > 0, isSpace(start - 1) { start -= 1 }
        if start > 0, ns.character(at: start - 1) != 10 {
            return NSRange(location: start, length: end - start)
        }
        // Nothing before it on the line: keep the indent, take the spaces after it instead.
        start = hit.location
        while end < ns.length, isSpace(end) { end += 1 }
        return NSRange(location: start, length: end - start)
    }

    var removeTitle: String {
        switch kind {
        case .pause, .dots: return "Remove Pause"
        case .countdown: return "Remove Countdown"
        case .breakRest: return "Remove Break"
        case .repeatCount: return "Remove Repeat"
        }
    }

    static func durationText(_ seconds: Int, ascii: Bool) -> String {
        if seconds >= 60 && seconds % 60 == 0 {
            return "\(seconds / 60)\(ascii ? "'" : "\u{2032}")"
        }
        return "\(seconds)\(ascii ? "\"" : "\u{2033}")"
    }
}

enum MedQuickEditTarget {
    case value(MedValueEdit)
    /// A `~name` reference to a pool the script defines.
    case pool(name: String, hitRange: NSRange)
    /// A whole pool definition: the `~name` line and its indented lines, drawn as one chip.
    case poolBlock(name: String, hitRange: NSRange)
    /// The title line or a tag line under it.
    case header(hitRange: NSRange)

    var hitRange: NSRange {
        switch self {
        case .value(let edit): return edit.hitRange
        case .pool(_, let range): return range
        case .poolBlock(_, let range): return range
        case .header(let range): return range
        }
    }

    /// Spans several lines but draws and hits as one rect around all of them.
    var isBlock: Bool {
        if case .poolBlock = self { return true }
        return false
    }
}

// MARK: - Title and tags

/// The script's `# Title #tag` line and any pure `#tag` lines right under it.
enum MedHeader {
    /// Same lines MeditationMetadataWriter replaces: the title line and tag lines at the very top.
    static func range(in text: String) -> NSRange? {
        let ns = text as NSString
        var end: Int?
        var titleSeen = false
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length),
                               options: [.byLines]) { line, lineRange, _, stop in
            let trimmed = (line ?? "").trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("#") else { stop.pointee = true; return }
            let words = trimmed.components(separatedBy: .whitespaces).filter { !$0.isEmpty }
            let isTagLine = words.allSatisfy { $0 == "#" || ($0.hasPrefix("#") && $0.count > 1) }
            if !isTagLine {
                if titleSeen { stop.pointee = true; return }
                titleSeen = true
            }
            end = NSMaxRange(lineRange)
        }
        guard let end else { return nil }
        return NSRange(location: 0, length: end)
    }
}

enum MedQuickEdit {
    // `⏳3′`, `‖28″`, `22″`, `1.5'`. Group 1 is the ⏳ or break before it, 2 the number, 3 the unit.
    private static let durationRegex = try! NSRegularExpression(
        pattern: #"(⏳[ \t]*|‖[ \t]*|\|\|[ \t]*)?(?<![\p{L}\p{N}.])(\d+(?:\.\d+)?)([″"′'])"#)
    // A break with no duration (it rests 28″).
    private static let bareBreakRegex = try! NSRegularExpression(pattern: #"(‖|\|\|)(?![ \t]*\d)"#)
    private static let dotsRegex = try! NSRegularExpression(pattern: "·+")
    // Same shape the highlighter colors as a repeat count.
    private static let repeatRegex = try! NSRegularExpression(
        pattern: #"(?:^|(?<=[\s\]]))([×x])(\d+)(?=$|[\s\[\]‖|])"#)
    private static let refRegex = try! NSRegularExpression(
        pattern: #"~([\p{L}_][\p{L}\p{N}_]*)(?:=([\p{L}_][\p{L}\p{N}_]*))?"#)

    /// Everything editable on the line that holds `offset`, in document coordinates (UTF-16).
    /// `outside` is the rest of the meditation when `text` is only its script (the title and
    /// pools are edited apart from it): its pools count, and `text` has no title line.
    static func targets(onLineAt offset: Int, in text: String, outside: String = "") -> [MedQuickEditTarget] {
        let ns = text as NSString
        guard ns.length > 0 else { return [] }
        var start = 0, end = 0, contentsEnd = 0
        ns.getLineStart(&start, end: &end, contentsEnd: &contentsEnd,
                        for: NSRange(location: min(max(offset, 0), ns.length), length: 0))
        return targets(onLine: NSRange(location: start, length: contentsEnd - start), in: text,
                       context: Context(text, outside: outside))
    }

    /// Everything editable in the script, for showing what can be tapped.
    static func allTargets(in text: String, outside: String = "") -> [MedQuickEditTarget] {
        let ns = text as NSString
        let context = Context(text, outside: outside)
        var targets: [MedQuickEditTarget] = []
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length),
                               options: [.byLines, .substringNotRequired]) { _, lineRange, _, _ in
            // Every line of a pool block reports the block; list it once, from its header line.
            for target in Self.targets(onLine: lineRange, in: text, context: context)
            where !target.isBlock || target.hitRange.location == lineRange.location {
                targets.append(target)
            }
        }
        return targets
    }

    /// What a line's targets depend on elsewhere in the script, worked out once per script.
    private struct Context {
        let pools: Set<String>
        let header: NSRange?
        /// Each pool definition's name and its whole block's range.
        let poolBlocks: [(name: String, range: NSRange)]
        init(_ text: String, outside: String = "") {
            pools = Set(MeditationParser.referenceableNames(in: outside.isEmpty ? text : outside + "\n" + text).pools)
            header = outside.isEmpty ? MedHeader.range(in: text) : nil
            poolBlocks = MedPoolBlock.blockRanges(in: text)
        }
    }

    private static func targets(onLine lineRange: NSRange, in text: String, context: Context) -> [MedQuickEditTarget] {
        let ns = text as NSString
        let start = lineRange.location
        let line = ns.substring(with: lineRange)
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return [] }

        func shifted(_ r: NSRange) -> NSRange { NSRange(location: r.location + start, length: r.length) }
        let lead = (line.prefix { $0 == " " || $0 == "\t" } as Substring).utf16.count
        let trimmedRange = shifted(NSRange(location: lead, length: trimmed.utf16.count))

        if let header = context.header, NSLocationInRange(start, header) {
            return [.header(hitRange: trimmedRange)]
        }
        // Anywhere in a pool definition, the whole block is a target. An item's own times, dots
        // and ~refs come first, so a tap on one of them edits it rather than the pool.
        if let block = context.poolBlocks.first(where: { NSLocationInRange(start, $0.range) }) {
            let blockTarget = MedQuickEditTarget.poolBlock(name: block.name, hitRange: block.range)
            let isHeader = start == block.range.location
            if isHeader || trimmed.hasPrefix("#") { return [blockTarget] }
            return tokenTargets(onLine: line, at: start, in: text, context: context) + [blockTarget]
        }
        if trimmed.hasPrefix("#") { return [] }
        return tokenTargets(onLine: line, at: start, in: text, context: context)
    }

    /// The times, dots, repeat counts and pool references on one line.
    private static func tokenTargets(onLine line: String, at start: Int, in text: String,
                                     context: Context) -> [MedQuickEditTarget] {
        let lineNS = line as NSString
        let full = NSRange(location: 0, length: lineNS.length)
        func shifted(_ r: NSRange) -> NSRange { NSRange(location: r.location + start, length: r.length) }

        var targets: [MedQuickEditTarget] = []

        for m in durationRegex.matches(in: line, range: full) {
            let number = lineNS.substring(with: m.range(at: 2))
            let unit = lineNS.substring(with: m.range(at: 3))
            let isMinutes = unit == "′" || unit == "'"
            let seconds = Int(((Double(number) ?? 0) * (isMinutes ? 60 : 1)).rounded())
            var kind = MedValueEdit.Kind.pause
            if m.range(at: 1).location != NSNotFound {
                kind = lineNS.substring(with: m.range(at: 1)).hasPrefix("⏳") ? .countdown : .breakRest
            }
            let valueRange = NSRange(location: m.range(at: 2).location,
                                     length: NSMaxRange(m.range(at: 3)) - m.range(at: 2).location)
            targets.append(.value(MedValueEdit(
                kind: kind, value: max(1, seconds),
                valueRange: shifted(valueRange), hitRange: shifted(m.range),
                minutes: isMinutes && seconds % 60 == 0, ascii: unit == "\"" || unit == "'")))
        }

        for m in bareBreakRegex.matches(in: line, range: full) {
            let after = NSRange(location: NSMaxRange(m.range), length: 0)
            targets.append(.value(MedValueEdit(
                kind: .breakRest, value: 28, valueRange: shifted(after), hitRange: shifted(m.range),
                ascii: lineNS.substring(with: m.range) == "||")))
        }

        for m in dotsRegex.matches(in: line, range: full) {
            targets.append(.value(MedValueEdit(
                kind: .dots, value: m.range.length, valueRange: shifted(m.range), hitRange: shifted(m.range))))
        }

        for m in repeatRegex.matches(in: line, range: full) {
            let count = Int(lineNS.substring(with: m.range(at: 2))) ?? 1
            targets.append(.value(MedValueEdit(
                kind: .repeatCount, value: count, valueRange: shifted(m.range), hitRange: shifted(m.range),
                repeatSign: lineNS.substring(with: m.range(at: 1)))))
        }

        let pools = context.pools
        for m in refRegex.matches(in: line, range: full) {
            let name = lineNS.substring(with: m.range(at: 1))
            let source = m.range(at: 2).location != NSNotFound ? lineNS.substring(with: m.range(at: 2)) : name
            let pool = pools.contains(source) ? source : boundPool(for: name, in: text)
            if let pool, pools.contains(pool) {
                targets.append(.pool(name: pool, hitRange: shifted(m.range)))
            }
        }

        return targets
    }

    /// The pool a remembered pick `~name=pool` draws from, if the script binds `name`.
    private static func boundPool(for name: String, in text: String) -> String? {
        let ns = text as NSString
        for m in refRegex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        where m.range(at: 2).location != NSNotFound && ns.substring(with: m.range(at: 1)) == name {
            return ns.substring(with: m.range(at: 2))
        }
        return nil
    }
}

// MARK: - Pool blocks

/// A pool definition as written: the `~name` line and the indented lines under it.
struct MedPoolBlock {
    struct Item: Identifiable {
        let id = UUID()
        var text: String
        var gender: Gender?
        /// Extra 🪨 weight markers.
        var rocks: Int
        /// Written as `# item`: kept in the pool but never drawn.
        var commented: Bool
        /// The line as written, kept for an unchanged item so its spacing and marker order survive.
        fileprivate var original: (line: String, text: String, gender: Gender?, rocks: Int, commented: Bool)?

        init(text: String = "", gender: Gender? = nil, rocks: Int = 0, commented: Bool = false) {
            self.text = text
            self.gender = gender
            self.rocks = rocks
            self.commented = commented
        }

        fileprivate var isUnchanged: Bool {
            guard let original else { return false }
            return original.text == text && original.gender == gender && original.rocks == rocks
                && original.commented == commented
        }
    }

    private enum Line {
        case item
        /// A blank indented line (or a bare `#`), kept where it was.
        case other(String)
    }

    let name: String
    /// From the start of the `~name` line to the end of the block's last line, without its newline.
    let range: NSRange
    /// The block's text as it was found, to check it hasn't changed before writing back.
    let source: String
    let items: [Item]
    private let header: String
    private let indent: String
    private let lines: [Line]

    /// Every pool definition's name and block range, in script order.
    /// Header lines are read the way the parser reads them, so an indented `~name` item under
    /// a pool (a reference) is never taken for a pool of its own.
    static func blockRanges(in text: String) -> [(name: String, range: NSRange)] {
        var blocks: [(name: String, range: NSRange)] = []
        var seen = Set<String>()
        let ns = text as NSString
        let ranges = lineRanges(of: ns)
        let headers = MeditationParser.poolHeaderFlags(ranges.map { ns.substring(with: $0) })
        for (index, range) in ranges.enumerated() where headers[index] {
            let name = ns.substring(with: range).trimmingCharacters(in: .whitespaces)
                .dropFirst().trimmingCharacters(in: .whitespaces)
            guard seen.insert(name).inserted, let block = find(named: name, in: text) else { continue }
            blocks.append((name, block.range))
        }
        return blocks
    }

    private static func lineRanges(of ns: NSString) -> [NSRange] {
        var lineRanges: [NSRange] = []
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length),
                               options: [.byLines, .substringNotRequired]) { _, range, _, _ in
            lineRanges.append(range)
        }
        return lineRanges
    }

    /// The first definition of pool `name` in the script.
    static func find(named name: String, in text: String) -> MedPoolBlock? {
        let ns = text as NSString
        let ranges = Self.lineRanges(of: ns)
        let headers = MeditationParser.poolHeaderFlags(ranges.map { ns.substring(with: $0) })
        for (index, headerRange) in ranges.enumerated() where headers[index] {
            let header = ns.substring(with: headerRange)
            let trimmed = header.trimmingCharacters(in: .whitespaces)
            guard trimmed.dropFirst().trimmingCharacters(in: .whitespaces) == name else { continue }

            // Same rule as the parser: the block runs while lines start with two spaces or a tab.
            var lines: [Line] = []
            var items: [Item] = []
            var indent: String?
            var last = headerRange
            for bodyRange in ranges[(index + 1)...] {
                let line = ns.substring(with: bodyRange)
                guard line.hasPrefix("  ") || line.hasPrefix("\t") else { break }
                last = bodyRange
                var itemText = line.trimmingCharacters(in: .whitespaces)
                // `# item` is a commented-out item: the parser skips it, the sheet can turn it back on.
                let commented = itemText.hasPrefix("#")
                if commented { itemText = String(itemText.drop { $0 == "#" }).trimmingCharacters(in: .whitespaces) }
                if itemText.isEmpty {
                    lines.append(.other(line))
                    continue
                }
                let (text, gender, weight) = MeditationParser.parsePoolItem(itemText)
                var item = Item(text: text, gender: gender, rocks: weight - 1, commented: commented)
                item.original = (line, text, gender, weight - 1, commented)
                items.append(item)
                lines.append(.item)
                if indent == nil { indent = String(line.prefix { $0 == " " || $0 == "\t" }) }
            }
            let range = NSRange(location: headerRange.location, length: NSMaxRange(last) - headerRange.location)
            return MedPoolBlock(name: name, range: range, source: ns.substring(with: range), items: items,
                                header: header, indent: indent ?? "  ", lines: lines)
        }
        return nil
    }

    /// The block rewritten with `newItems`. Comments stay in place, unchanged items keep their
    /// original line, and new items go after the last existing one.
    func text(with newItems: [Item]) -> String {
        var remaining = newItems.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }[...]
        var out = [header]
        guard let lastItemSlot = lines.lastIndex(where: { if case .item = $0 { return true } else { return false } }) else {
            out += remaining.map(render)
            // A new pool's placeholder blank line goes once it has items.
            for case .other(let line) in lines
            where remaining.isEmpty || !line.trimmingCharacters(in: .whitespaces).isEmpty {
                out.append(line)
            }
            return out.joined(separator: "\n")
        }
        for (i, line) in lines.enumerated() {
            switch line {
            case .other(let text):
                out.append(text)
            case .item:
                if let next = remaining.popFirst() { out.append(render(next)) }
            }
            if i == lastItemSlot {
                out += remaining.map(render)
                remaining = []
            }
        }
        return out.joined(separator: "\n")
    }

    private func render(_ item: Item) -> String {
        if item.isUnchanged, let original = item.original { return original.line }
        var line = indent + (item.commented ? "# " : "") + item.text
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespaces)
        switch item.gender {
        case .female: line += " \u{2640}"
        case .male: line += " \u{2642}"
        case nil: break
        }
        if item.rocks > 0 { line += " " + String(repeating: "\u{1FAA8}", count: item.rocks) }
        return line
    }
}

// MARK: - Popover for a number

struct MedValuePopover: View {
    let edit: MedValueEdit
    let onChange: (Int) -> Void
    /// Takes the token out of the text (and closes the popover).
    var onRemove: (() -> Void)? = nil
    @State private var value: Int

    init(edit: MedValueEdit, onChange: @escaping (Int) -> Void, onRemove: (() -> Void)? = nil) {
        self.edit = edit
        self.onChange = onChange
        self.onRemove = onRemove
        _value = State(initialValue: edit.value)
    }

    var body: some View {
        VStack(spacing: 12) {
            // The kind on the left, Remove as a small trash on the right.
            HStack {
                Text(edit.title)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                if let onRemove {
                    Button(role: .destructive, action: onRemove) {
                        Image(systemName: "trash")
                            .font(.subheadline)
                            .frame(width: 32, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .tint(.red)
                    .accessibilityLabel(edit.removeTitle)
                }
            }

            Text(edit.display(value))
                .font(.title2.monospacedDigit().weight(.semibold))
                .contentTransition(.numericText())

            HStack(spacing: 6) {
                if let big = edit.bigStep { stepButton(-big) }
                stepButton(-edit.smallStep)
                Spacer(minLength: 4)
                stepButton(edit.smallStep)
                if let big = edit.bigStep { stepButton(big) }
            }

            let stops = edit.sliderStops
            Slider(value: Binding(
                get: { Double(Self.nearestIndex(of: value, in: stops)) },
                set: { set(stops[min(max(Int($0.rounded()), 0), stops.count - 1)]) }
            ), in: 0...Double(stops.count - 1), step: 1)
        }
        .padding(16)
        .frame(width: 300)
    }

    private static func nearestIndex(of value: Int, in stops: [Int]) -> Int {
        stops.indices.min { abs(stops[$0] - value) < abs(stops[$1] - value) } ?? 0
    }

    private func stepButton(_ delta: Int) -> some View {
        Button {
            set(value + delta)
        } label: {
            Text((delta < 0 ? "−" : "+") + edit.shortLabel(abs(delta)).replacingOccurrences(of: "×", with: ""))
                .font(.callout.monospacedDigit().weight(.medium))
                .lineLimit(1)
                .fixedSize()
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.small)
        .buttonRepeatBehavior(.enabled)
        .disabled(delta < 0 ? value <= edit.bounds.lowerBound : value >= edit.bounds.upperBound)
    }

    private func set(_ newValue: Int) {
        let clamped = min(max(newValue, edit.bounds.lowerBound), edit.bounds.upperBound)
        guard clamped != value else { return }
        withAnimation(.snappy) { value = clamped }
        onChange(clamped)
    }
}

// MARK: - Adding a timing

/// What the keyboard bar's timing menu adds: a pause, countdown or break at the caret, or a
/// repeat count at the end of the line.
enum MedTimingKind: CaseIterable {
    case pause, countdown, breakRest, repeatLine

    var title: String {
        switch self {
        case .pause: return "Pause"
        case .countdown: return "Countdown"
        case .breakRest: return "Break Between Repeats"
        case .repeatLine: return "Repeat Line"
        }
    }

    var systemImage: String {
        switch self {
        case .pause: return "pause"
        case .countdown: return "hourglass"
        case .breakRest: return "pause.rectangle"
        case .repeatLine: return "repeat"
        }
    }

    var token: String {
        switch self {
        case .pause: return "10\u{2033}"
        case .countdown: return "\u{23F3}1\u{2032}"
        case .breakRest: return "\u{2016}28\u{2033}"
        case .repeatLine: return "\u{00D7}3"
        }
    }

    /// Puts the token into `textView` (undoably) with a space on each side where it needs one,
    /// and returns where the token itself starts, or nil if nothing was inserted.
    func insert(into textView: UITextView) -> Int? {
        let ns = (textView.text ?? "") as NSString
        let selection = textView.selectedRange
        guard NSMaxRange(selection) <= ns.length else { return nil }
        func isSpace(_ i: Int) -> Bool { ns.character(at: i) == 0x20 || ns.character(at: i) == 0x09 }
        var at = NSMaxRange(selection)
        if self == .repeatLine {
            // After everything on the line, trailing spaces aside.
            var lineStart = 0, lineEnd = 0, contentsEnd = 0
            ns.getLineStart(&lineStart, end: &lineEnd, contentsEnd: &contentsEnd,
                            for: NSRange(location: at, length: 0))
            at = contentsEnd
            while at > lineStart, isSpace(at - 1) { at -= 1 }
        }
        let before = at > 0 && !isSpace(at - 1) && ns.character(at: at - 1) != 10
        let after = at < ns.length && !isSpace(at) && ns.character(at: at) != 10
        let text = (before ? " " : "") + token + (after ? " " : "")
        guard let start = textView.position(from: textView.beginningOfDocument, offset: at),
              let range = textView.textRange(from: start, to: start) else { return nil }
        textView.replace(range, withText: text)
        return at + (before ? 1 : 0)
    }
}

// MARK: - Sheet for a pool

struct MedPoolEditorSheet: View {
    let name: String
    /// The script's pools and remembered picks, for the item fields' `~…` menu.
    let references: (pools: [String], picks: [String])
    /// No line draws from this pool.
    let isUnused: Bool
    let onDone: ([MedPoolBlock.Item]) -> Void
    let onCancel: () -> Void
    /// Removes the whole pool, its `~name` line and items, from the script.
    let onDelete: () -> Void
    /// Make Pool… on text selected in an item: this pool's items with `~name` in place of the
    /// selection, the new pool's name, and the selected text for it. Nil hides it.
    let onExtract: ((_ items: [MedPoolBlock.Item], _ newPool: String, _ text: String) -> Void)?
    /// Writes a one-item pool's item in place of every `~name` and removes the pool. Nil hides it.
    let onInline: ((_ text: String) -> Void)?
    /// Whether the pool can be written out in place: see `MeditationParser.canInlinePool`.
    let canInline: Bool
    @State private var items: [MedPoolBlock.Item]
    @State private var focused: UUID?
    @State private var confirmingDelete = false
    @State private var confirmingInline = false
    @State private var extracting: Extraction?
    @State private var newPoolName = ""

    private struct Extraction {
        let item: UUID
        let range: NSRange
    }

    init(name: String, items: [MedPoolBlock.Item], references: (pools: [String], picks: [String]),
         isUnused: Bool = false,
         onDone: @escaping ([MedPoolBlock.Item]) -> Void, onCancel: @escaping () -> Void,
         onDelete: @escaping () -> Void = {},
         onExtract: (([MedPoolBlock.Item], String, String) -> Void)? = nil,
         onInline: ((String) -> Void)? = nil,
         canInline: Bool = false) {
        self.name = name
        self.references = references
        self.isUnused = isUnused
        self.onDone = onDone
        self.onCancel = onCancel
        self.onDelete = onDelete
        self.onExtract = onExtract
        self.onInline = onInline
        self.canInline = canInline
        _items = State(initialValue: items)
    }

    /// The pool's one live item, when it has exactly one.
    private var onlyItem: String? {
        let live = items.filter { !$0.commented }
            .map { $0.text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return live.count == 1 ? live[0] : nil
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach($items) { $item in
                        HStack(alignment: .center, spacing: 8) {
                            MedItemField(text: $item.text, references: references,
                                         dimmed: item.commented, focused: focused == item.id,
                                         onFocus: { focused = item.id },
                                         onBlur: { if focused == item.id { focused = nil } },
                                         onSubmit: { addItem(after: item.id) },
                                         onExtract: onExtract == nil ? nil : { range in
                                             newPoolName = ""
                                             extracting = Extraction(item: item.id, range: range)
                                         })
                                .overlay(alignment: .leading) {
                                    if item.text.isEmpty {
                                        Text("New item").foregroundStyle(.tertiary).allowsHitTesting(false)
                                    }
                                }
                            markerMenu($item)
                        }
                    }
                    .onDelete { items.remove(atOffsets: $0) }
                    .onMove { items.move(fromOffsets: $0, toOffset: $1) }

                    Button {
                        addItem(after: nil)
                    } label: {
                        Label("Add item", systemImage: "plus")
                    }
                } footer: {
                    Text("Each ~\(name) draws one of these at random; commented-out items are skipped. Swipe to delete, Return for the next item.")
                }

                Section {
                    if onInline != nil, onlyItem != nil {
                        Button {
                            confirmingInline = true
                        } label: {
                            Label("Replace ~\(name) with Its Text", systemImage: "text.insert")
                        }
                        .disabled(!canInline)
                    }
                    Button(role: .destructive) {
                        confirmingDelete = true
                    } label: {
                        Label("Delete Pool", systemImage: "trash")
                    }
                } footer: {
                    if onInline != nil, onlyItem != nil, !canInline {
                        Text("A pick from ~\(name) is remembered (or it's defined more than once), so it can't be written out in place.")
                    } else if isUnused {
                        Text("Nothing in the script uses ~\(name).")
                    }
                }
            }
            // A new pool opens ready for its first item.
            .onAppear { if items.isEmpty { addItem(after: nil) } }
            .confirmationDialog("Delete ~\(name) and its \(items.count) items?",
                                isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Delete Pool", role: .destructive, action: onDelete)
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog("Write “\(onlyItem ?? "")” in place of each ~\(name), and remove the pool?",
                                isPresented: $confirmingInline, titleVisibility: .visible) {
                Button("Replace with Text") {
                    if let onlyItem { onInline?(onlyItem) }
                }
                Button("Cancel", role: .cancel) {}
            }
            .alert("Make Pool", isPresented: Binding(
                get: { extracting != nil },
                set: { if !$0 { extracting = nil } }
            )) {
                TextField("name", text: $newPoolName)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Cancel", role: .cancel) { extracting = nil }
                Button("Create") { extract() }
            } message: {
                Text("The selected text becomes an item of the new pool, and ~name takes its place.")
            }
            .navigationTitle("~\(name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { onDone(items) }
                        .fontWeight(.semibold)
                }
                ToolbarItem(placement: .bottomBar) {
                    EditButton()
                }
            }
        }
    }

    private func markerMenu(_ item: Binding<MedPoolBlock.Item>) -> some View {
        MedItemMarkerMenu(item: item)
    }

    /// Takes the selected text out of its item into pool `newPoolName`, leaving `~name` behind.
    private func extract() {
        defer { extracting = nil }
        guard let extracting, let onExtract,
              let newName = MedTextEditor.Coordinator.poolName(from: newPoolName), newName != name,
              let index = items.firstIndex(where: { $0.id == extracting.item }) else { return }
        let ns = items[index].text as NSString
        guard NSMaxRange(extracting.range) <= ns.length else { return }
        let selected = ns.substring(with: extracting.range)
        var updated = items
        updated[index].text = ns.replacingCharacters(in: extracting.range, with: "~\(newName)")
        onExtract(updated, newName, selected)
    }

    private func addItem(after id: UUID?) {
        let item = MedPoolBlock.Item()
        if let id, let index = items.firstIndex(where: { $0.id == id }) {
            items.insert(item, at: index + 1)
        } else {
            items.append(item)
        }
        focused = item.id
    }
}

/// A pool item's options: comment it out, pronouns, 🪨 weight, and (with `onDelete`) remove it.
/// Its label shows the markers set, or an up-down chevron when there are none.
struct MedItemMarkerMenu: View {
    @Binding var item: MedPoolBlock.Item
    var onDelete: (() -> Void)? = nil

    var body: some View {
        Menu {
            Button {
                item.commented.toggle()
            } label: {
                if item.commented {
                    Label("Uncomment", systemImage: "text.badge.checkmark")
                } else {
                    Label("Comment Out", systemImage: "number")
                }
            }
            // The menu's items appear as it opens: put the keyboard away then.
            .onAppear { dismissKeyboard() }
            Picker("Weight", selection: $item.rocks) {
                Text("Normal").tag(0)
                ForEach(1...4, id: \.self) { n in
                    Text(String(repeating: "🪨", count: n)).tag(n)
                }
            }
            Picker(selection: $item.gender) {
                Text("No pronouns").tag(Gender?.none)
                Text("♀ she / her").tag(Gender?.some(.female))
                Text("♂ he / him").tag(Gender?.some(.male))
            } label: {
                // An icon like its neighbours', so its text lines up with theirs.
                Label("Pronouns", systemImage: "person")
            }
            // A submenu showing the choice, not three rows of the menu itself: it's rarely set,
            // so it goes at the bottom, just above Delete.
            .pickerStyle(.menu)
            if let onDelete {
                Button(role: .destructive, action: onDelete) {
                    Label("Delete Item", systemImage: "trash")
                }
            }
        } label: {
            let markers = Self.markerText(item)
            Group {
                if markers.isEmpty {
                    // The pop-up picker's chevron: choices for this item.
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Text(markers)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            // At least 36pt wide, an easy tap target; more
            // markers (🪨🪨) grow it leftward rather than being cut to "🪨…".
            .frame(minWidth: 36, minHeight: 26, alignment: .trailing)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Comment, pronouns and weight")
    }

    static func markerText(_ item: MedPoolBlock.Item) -> String {
        var parts: [String] = item.commented ? ["#"] : []
        switch item.gender {
        case .female: parts.append("♀")
        case .male: parts.append("♂")
        case nil: break
        }
        if item.rocks > 0 { parts.append(String(repeating: "🪨", count: item.rocks)) }
        return parts.joined(separator: " ")
    }
}

// MARK: - Repeats as boxes

/// The meditation editor shows each repeat as a box: a line that ends in `×N` is a box of one
/// line, and a `[` line through its `] ×N` line is a box around everything between. A line
/// with more than one repeat on it (`~x 7″ ×3 ‖23″ ×5`) reads better written out in brackets,
/// one box inside another, so it's rewritten that way.
enum MedRepeatLayout {
    struct Box {
        /// The first and last lines, without their line breaks (the same line for a one-line box).
        let firstLine: NSRange
        let lastLine: NSRange
        /// How many bracket boxes this one sits inside.
        let depth: Int
        var isMultiLine: Bool { firstLine.location != lastLine.location }
    }

    private static let repeatRegex = try! NSRegularExpression(
        pattern: #"(?:^|(?<=[\s\]]))([×x])(\d+)(?=$|[\s\[\]‖|])"#)

    private static func isComment(_ trimmed: String) -> Bool { trimmed.hasPrefix("#") }

    /// The repeat markers on a line that has no brackets, or nil if it has brackets or is a comment.
    private static func markers(in line: String) -> [NSTextCheckingResult]? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !isComment(trimmed), !trimmed.contains("["), !trimmed.contains("]") else { return nil }
        let ns = line as NSString
        return repeatRegex.matches(in: line, range: NSRange(location: 0, length: ns.length))
    }

    /// The line written out in brackets, when it has two or more repeats and nothing after the
    /// last one: `a ×3 ‖23″ ×5` becomes `[`, `  a ×3`, `  ‖23″`, `] ×5`. Plays the same.
    static func expandedLine(_ line: String) -> String? {
        guard let matches = markers(in: line), matches.count >= 2, let last = matches.last else { return nil }
        let ns = line as NSString
        guard ns.substring(from: NSMaxRange(last.range)).trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let indent = String(line.prefix { $0 == " " || $0 == "\t" })
        var segments: [String] = []
        var marks: [String] = []
        var cursor = 0
        for match in matches {
            segments.append(ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
                .trimmingCharacters(in: .whitespaces))
            marks.append(ns.substring(with: match.range))
            cursor = NSMaxRange(match.range)
        }
        guard !segments[0].isEmpty else { return nil }
        var body = [segments[0] + " " + marks[0]]
        for i in 1..<marks.count {
            if !segments[i].isEmpty { body.append(segments[i]) }
            body = ["["] + body.map { "  " + $0 } + ["] " + marks[i]]
        }
        return body.map { indent + $0 }.joined(separator: "\n")
    }

    /// The script with every line that has several repeats written out in brackets.
    static func expandingRepeats(in script: String) -> String {
        script.components(separatedBy: "\n").map { expandedLine($0) ?? $0 }.joined(separator: "\n")
    }

    /// The boxes in the script, outer ones before the ones inside them.
    static func boxes(in text: String) -> [Box] {
        let ns = text as NSString
        var boxes: [Box] = []
        var open: [NSRange] = []
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byLines]) { line, range, _, _ in
            let line = line ?? ""
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == "[" {
                open.append(range)
            } else if trimmed.hasPrefix("]"), let first = open.popLast() {
                boxes.append(Box(firstLine: first, lastLine: range, depth: open.count))
            } else if let matches = markers(in: line), matches.count == 1,
                      line.trimmingCharacters(in: .whitespaces).hasSuffix((line as NSString).substring(with: matches[0].range)),
                      (line as NSString).substring(to: matches[0].range.location).contains(where: { !$0.isWhitespace }) {
                boxes.append(Box(firstLine: range, lastLine: range, depth: open.count))
            }
        }
        return boxes.sorted { $0.firstLine.location < $1.firstLine.location || ($0.firstLine.location == $1.firstLine.location && $0.depth < $1.depth) }
    }
}
