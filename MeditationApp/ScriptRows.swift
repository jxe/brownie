import SwiftUI

// MARK: - The script as rows

/// The script as a flat list: lines, and the starts and ends of multi-line repeats around them.
/// The text format is unchanged (`[`, indented lines, `] ×N`); this is only how the editor holds
/// it, so moving a line in or out of a repeat is moving a marker, and the nesting is worked out
/// from the markers rather than measured from laid-out text.
enum ScriptElement: Equatable {
    case line(id: UUID, text: String)
    /// The start of a repeat; its end carries the same id.
    case open(id: UUID)
    case close(id: UUID, count: Int)

    var id: UUID {
        switch self {
        case .line(let id, _), .open(let id), .close(let id, _): id
        }
    }

    var isLine: Bool {
        if case .line = self { return true }
        return false
    }
}

enum ScriptRows {
    private static let closeLine = try! NSRegularExpression(pattern: #"^\][ \t]*[×x](\d+)$"#)

    /// `] ×6` (trimmed): the count, else nil.
    static func closeCount(_ trimmed: String) -> Int? {
        let ns = trimmed as NSString
        guard let match = closeLine.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return Int(ns.substring(with: match.range(at: 1)))
    }

    /// Reads the script. A line's indentation inside a repeat (two spaces a level) is the
    /// repeat's, not the line's; anything else is kept as written. A `[` that's never closed
    /// stays an ordinary line.
    static func parse(_ script: String) -> [ScriptElement] {
        var elements: [ScriptElement] = []
        var open: [Int] = []  // indices of unclosed `.open`s
        for raw in script.components(separatedBy: "\n") {
            let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            if trimmed == "[" {
                open.append(elements.count)
                elements.append(.open(id: UUID()))
            } else if let count = closeCount(trimmed), let start = open.popLast() {
                elements.append(.close(id: elements[start].id, count: count))
            } else {
                let lead = raw.prefix { $0 == " " }.count
                let strip = min(lead, 2 * open.count)
                elements.append(.line(id: UUID(), text: String(raw.dropFirst(strip))))
            }
        }
        // Never closed: back to plain lines, as written.
        for index in open.reversed() {
            elements[index] = .line(id: UUID(), text: "[")
        }
        if !elements.contains(where: \.isLine) { elements.append(.line(id: UUID(), text: "")) }
        return elements
    }

    static func text(_ elements: [ScriptElement]) -> String {
        var lines: [String] = []
        var depth = 0
        for element in elements {
            switch element {
            case .line(_, let text):
                lines.append(text.isEmpty ? "" : String(repeating: "  ", count: depth) + text)
            case .open:
                lines.append(String(repeating: "  ", count: depth) + "[")
                depth += 1
            case .close(_, let count):
                depth = max(0, depth - 1)
                lines.append(String(repeating: "  ", count: depth) + "] ×\(count)")
            }
        }
        return lines.joined(separator: "\n")
    }

    /// How many repeats each element is inside.
    static func depths(_ elements: [ScriptElement]) -> [Int] {
        var depth = 0
        return elements.map { element in
            switch element {
            case .open: defer { depth += 1 }; return depth
            case .close: depth = max(0, depth - 1); return depth
            case .line: return depth
            }
        }
    }

    /// The start and end of the repeat whose markers carry this id.
    static func span(of id: UUID, in elements: [ScriptElement]) -> (open: Int, close: Int)? {
        guard let open = elements.firstIndex(where: { if case .open(let x) = $0 { return x == id }; return false }),
              let close = elements.firstIndex(where: { if case .close(let x, _) = $0 { return x == id }; return false })
        else { return nil }
        return (open, close)
    }

    /// The innermost repeat around the element at `index`.
    static func enclosing(_ index: Int, in elements: [ScriptElement]) -> (open: Int, close: Int)? {
        var depth = 0
        var i = index - 1
        while i >= 0 {
            switch elements[i] {
            case .close: depth += 1
            case .open(let id):
                if depth == 0 { return span(of: id, in: elements) }
                depth -= 1
            case .line: break
            }
            i -= 1
        }
        return nil
    }

    // MARK: A line's own repeat count

    private static let trailingCount = try! NSRegularExpression(pattern: #"[ \t]+[×x](\d+)$"#)

    /// A line ending in `×N` repeats on its own: the text before it, and N.
    static func splitCount(_ text: String) -> (body: String, count: Int?) {
        let ns = text as NSString
        guard let match = trailingCount.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              let count = Int(ns.substring(with: match.range(at: 1))) else { return (text, nil) }
        return (ns.substring(to: match.range.location), count)
    }

    static func joinCount(_ body: String, _ count: Int?) -> String {
        guard let count else { return body }
        return body.isEmpty ? "×\(count)" : "\(body) ×\(count)"
    }

    // MARK: A break at the end of a repeat

    /// The break (`‖25″`) that ends a line, when nothing follows it: the line's text before it
    /// (trailing spaces trimmed) and the break as a tappable value. At the end of a repeat's
    /// last line it's the rest between rounds, so it's shown on the box's edge by the count.
    static func trailingBreak(_ body: String) -> (before: String, edit: MedValueEdit)? {
        let ns = body as NSString
        guard let last = MedItemTextView.valueTargets(in: body).last,
              case .value(let edit) = last, edit.kind == .breakRest else { return nil }
        let after = ns.substring(from: NSMaxRange(edit.hitRange))
        guard after.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        var before = ns.substring(to: edit.hitRange.location)
        while before.last == " " || before.last == "\t" { before.removeLast() }
        return (before, edit)
    }

    // MARK: Moving lines in and out of repeats

    /// Indent: the line joins the repeat just above it. A line just above, at the same level,
    /// becomes a repeat of the two (with that line's own count, if it had one, else ×2).
    static func canIndent(_ index: Int, in elements: [ScriptElement]) -> Bool {
        guard index > 0 else { return false }
        switch elements[index - 1] {
        case .close, .line: return true
        case .open: return false
        }
    }

    static func indent(_ index: Int, in elements: inout [ScriptElement]) {
        guard canIndent(index, in: elements) else { return }
        switch elements[index - 1] {
        case .close:
            // Move the repeat's end below this line.
            let close = elements.remove(at: index - 1)
            elements.insert(close, at: index)
        case .line(let id, let text):
            let (body, count) = splitCount(text)
            let box = UUID()
            elements[index - 1] = .line(id: id, text: body)
            elements.insert(.close(id: box, count: count ?? 2), at: index + 1)
            elements.insert(.open(id: box), at: index - 1)
        case .open:
            break
        }
    }

    static func canOutdent(_ index: Int, in elements: [ScriptElement]) -> Bool {
        enclosing(index, in: elements) != nil
    }

    /// Outdent: the line leaves its repeat. First or last, it steps out above or below; from the
    /// middle, the repeat splits around it, the same count on each part.
    static func outdent(_ index: Int, in elements: inout [ScriptElement]) {
        guard let span = enclosing(index, in: elements),
              case .close(let id, let count) = elements[span.close] else { return }
        if index == span.open + 1 {
            let line = elements.remove(at: index)
            elements.insert(line, at: span.open)
        } else if index == span.close - 1 {
            let line = elements.remove(at: index)
            elements.insert(line, at: span.close)
        } else {
            let rest = UUID()
            elements.insert(.open(id: rest), at: index + 1)
            elements.insert(.close(id: id, count: count), at: index)
            // The rest's end takes the new id.
            if let end = elements.lastIndex(where: { if case .close(let x, _) = $0 { return x == id }; return false }) {
                elements[end] = .close(id: rest, count: count)
            }
        }
        removeEmptyRepeats(&elements)
    }

    /// Takes the repeat away and keeps its lines.
    static func unwrap(_ id: UUID, in elements: inout [ScriptElement]) {
        guard let span = span(of: id, in: elements) else { return }
        elements.remove(at: span.close)
        elements.remove(at: span.open)
    }

    static func removeEmptyRepeats(_ elements: inout [ScriptElement]) {
        var changed = true
        while changed {
            changed = false
            for i in elements.indices.dropLast() {
                if case .open(let a) = elements[i], case .close(let b, _) = elements[i + 1], a == b {
                    elements.removeSubrange(i...(i + 1))
                    changed = true
                    break
                }
            }
        }
    }
}

// MARK: - The editor

/// The script, one row per line, the way the pool cards are. Each line is its own field with
/// its chips and popovers; a multi-line repeat is a box drawn around its rows, its count on the
/// box's bottom edge. Return splits a line, backspace at its start joins it to the one above,
/// and the keyboard bar moves the line into the repeat above it or out of its own.
struct ScriptRowsEditor: View {
    @Binding var script: String
    let references: (pools: [String], picks: [String])
    var onOpenPool: (String) -> Void = { _ in }
    /// Make Pool… on selected text: a new pool `name` holding `text` (the line already has `~name`).
    var onMakePool: (_ name: String, _ text: String) -> Void = { _, _ in }

    @State private var elements: [ScriptElement] = []
    /// The script as these rows last wrote or read it, so a change from elsewhere is picked up.
    @State private var known: String?
    @State private var focused: UUID?
    @State private var caret: Int?
    @State private var countEditing: UUID?
    /// The box whose edge break's popover is open.
    @State private var breakEditing: UUID?
    /// Make Pool… in progress: the line, and the selected text's range in its body.
    @State private var extracting: (line: UUID, range: NSRange)?
    @State private var newPoolName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(blocks(in: 0..<elements.count)) { block in
                blockView(block)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 16)
        .onAppear { readIfChanged() }
        .onChange(of: script) { readIfChanged() }
        .alert("Make Pool", isPresented: Binding(
            get: { extracting != nil },
            set: { if !$0 { extracting = nil } }
        )) {
            TextField("name", text: $newPoolName)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Cancel", role: .cancel) { extracting = nil }
            Button("Create") { makePool() }
        } message: {
            Text("The selected text becomes an item of the new pool, and ~name takes its place.")
        }
    }

    /// Takes the selected text out of its line into a new pool, leaving `~name` behind.
    private func makePool() {
        defer { extracting = nil }
        guard let extracting, let name = MedTextEditor.Coordinator.poolName(from: newPoolName),
              let i = index(of: extracting.line), case .line(let id, let text) = elements[i] else { return }
        let (body, count) = ScriptRows.splitCount(text)
        let ns = body as NSString
        guard NSMaxRange(extracting.range) <= ns.length else { return }
        let selected = ns.substring(with: extracting.range)
        focused = nil
        change { elements in
            elements[i] = .line(id: id, text: ScriptRows.joinCount(
                ns.replacingCharacters(in: extracting.range, with: "~\(name)"), count))
        }
        onMakePool(name, selected)
    }

    // MARK: Reading and writing

    private func readIfChanged() {
        guard script != known else { return }
        known = script
        elements = ScriptRows.parse(script)
    }

    private func write() {
        let text = ScriptRows.text(elements)
        known = text
        if text != script { script = text }
    }

    private func change(_ body: (inout [ScriptElement]) -> Void) {
        var copy = elements
        body(&copy)
        if !copy.contains(where: \.isLine) { copy.append(.line(id: UUID(), text: "")) }
        elements = copy
        write()
    }

    private func index(of id: UUID) -> Int? {
        elements.firstIndex { $0.isLine && $0.id == id }
    }

    private func focus(_ id: UUID?, at offset: Int?) {
        caret = offset
        focused = id
    }

    // MARK: Layout

    private struct Block: Identifiable {
        let id: UUID
        /// A line's index, or a repeat's start and end with what's inside.
        let line: Int?
        let span: (open: Int, close: Int)?
        let inner: Range<Int>?
    }

    private func blocks(in range: Range<Int>) -> [Block] {
        var result: [Block] = []
        var i = range.lowerBound
        while i < range.upperBound {
            switch elements[i] {
            case .line(let id, _):
                result.append(Block(id: id, line: i, span: nil, inner: nil))
                i += 1
            case .open(let id):
                guard let span = ScriptRows.span(of: id, in: elements), span.close < range.upperBound else { i += 1; continue }
                result.append(Block(id: id, line: nil, span: span, inner: (span.open + 1)..<span.close))
                i = span.close + 1
            case .close:
                i += 1
            }
        }
        return result
    }

    @ViewBuilder
    private func blockView(_ block: Block) -> some View {
        if let line = block.line {
            lineRow(line)
        } else if let span = block.span, let inner = block.inner {
            AnyView(repeatBox(span: span, inner: inner))
        }
    }

    private func repeatBox(span: (open: Int, close: Int), inner: Range<Int>) -> some View {
        let id = elements[span.open].id
        let count: Int = {
            if case .close(_, let n) = elements[span.close] { return n }
            return 2
        }()
        let depth = ScriptRows.depths(elements)[span.open]
        let tint = Color(uiColor: .systemBlue)
        let edge = edgeBreak(in: span)
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(blocks(in: inner)) { block in
                blockView(block)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(tint.opacity(0.04))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(tint.opacity(0.22), lineWidth: 1))
        )
        // The count on the box's bottom edge, the edge stopping short of it.
        .overlay(alignment: .bottomTrailing) {
            HStack(spacing: 2) {
            if let edge {
                breakLabel(edge.edit, box: id, line: edge.line)
            }
            countLabel(count, id: id) { new in
                change { elements in
                    if let span = ScriptRows.span(of: id, in: elements) {
                        elements[span.close] = .close(id: id, count: new)
                    }
                }
            } remove: {
                change { ScriptRows.unwrap(id, in: &$0) }
            }
            }
            .background { Color(uiColor: .systemBackground).frame(height: 3) }
            .padding(.trailing, 12)
            .alignmentGuide(.bottom) { $0[VerticalAlignment.center] }
        }
        // The outermost box reaches out to where the pool cards' edges are; one inside another
        // sits within it.
        .padding(.horizontal, depth == 0 ? -12 : 0)
        .padding(.vertical, 6)
    }

    private func lineRow(_ index: Int) -> some View {
        guard case .line(let id, let text) = elements[index] else { return AnyView(EmptyView()) }
        let (fullBody, count) = ScriptRows.splitCount(text)
        // A break ending a repeat's last line is drawn on the box's edge; the field holds the
        // rest of the line, and the break is put back after it on every edit.
        let edge = isEdgeBreakLine(index) ? ScriptRows.trailingBreak(fullBody) : nil
        let body = edge?.before ?? fullBody
        // A line that was only the break has nothing left to show.
        if edge != nil, body.isEmpty, focused != id { return AnyView(EmptyView()) }
        let bodyBinding = Binding<String>(
            get: {
                guard let i = self.index(of: id), case .line(_, let text) = elements[i] else { return body }
                let full = ScriptRows.splitCount(text).body
                guard isEdgeBreakLine(i), let edge = ScriptRows.trailingBreak(full) else { return full }
                return edge.before
            },
            set: { new in
                guard let i = self.index(of: id), case .line(_, let old) = elements[i] else { return }
                let (oldBody, oldCount) = ScriptRows.splitCount(old)
                var newBody = new
                if isEdgeBreakLine(i), let edge = ScriptRows.trailingBreak(oldBody) {
                    let breakText = (oldBody as NSString).substring(with: NSRange(
                        location: edge.edit.hitRange.location,
                        length: (oldBody as NSString).length - edge.edit.hitRange.location))
                    newBody = new.isEmpty ? breakText : new + " " + breakText
                }
                let updated = ScriptRows.joinCount(newBody, oldCount)
                guard updated != old else { return }
                elements[i] = .line(id: id, text: updated)
                write()
            })
        return AnyView(HStack(alignment: .firstTextBaseline, spacing: 8) {
            MedItemField(
                text: bodyBinding, references: references,
                dimmed: false, focused: focused == id,
                onFocus: { focused = id; caret = nil },
                onBlur: { if focused == id { focused = nil } },
                onExtract: { range in
                    newPoolName = ""
                    extracting = (id, range)
                },
                onOpenPool: onOpenPool,
                onSplit: { after in split(id, after: after) },
                onBackspaceAtStart: { joinUp(id) },
                onPasteLines: { lines, rest in paste(lines, rest: rest, after: id) },
                caret: focused == id ? caret : nil,
                lineActions: lineActions(for: id))
                .overlay(alignment: .leading) {
                    if body.isEmpty && count == nil && elements.filter(\.isLine).count == 1 {
                        Text("Write the script…").font(Font(medFont)).foregroundStyle(.tertiary).allowsHitTesting(false)
                    }
                }
            if let count {
                countLabel(count, id: id) { new in
                    setLineCount(id, new)
                } remove: {
                    setLineCount(id, nil)
                }
            }
        }
        .padding(.vertical, 3))
    }

    /// A repeat count: plain, a little smaller and bolder, in the boxes' blue. A tap opens its
    /// popover: more or fewer times, or no repeat.
    private func countLabel(_ count: Int, id: UUID, set: @escaping (Int) -> Void, remove: @escaping () -> Void) -> some View {
        Button {
            countEditing = id
        } label: {
            Text("×\(count)")
                .font(Font(medCountFont))
                .foregroundStyle(Color(uiColor: .systemBlue).opacity(0.75))
                .padding(.horizontal, 4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Repeat \(count) times")
        .popover(isPresented: Binding(
            get: { countEditing == id },
            set: { if !$0 { countEditing = nil } }
        )) {
            RepeatCountPopover(count: count, set: set, remove: {
                countEditing = nil
                remove()
            })
            .presentationCompactAdaptation(.popover)
        }
    }

    // MARK: The break on a box's edge

    /// Whether the element at `index` is the last line of a repeat, with no count of its own.
    private func isEdgeBreakLine(_ index: Int) -> Bool {
        guard index + 1 < elements.count, case .close = elements[index + 1],
              case .line(_, let text) = elements[index] else { return false }
        return ScriptRows.splitCount(text).count == nil
    }

    /// The break ending a repeat's last line, if there is one.
    private func edgeBreak(in span: (open: Int, close: Int)) -> (line: UUID, edit: MedValueEdit)? {
        let last = span.close - 1
        guard last > span.open, isEdgeBreakLine(last), case .line(let id, let text) = elements[last],
              let found = ScriptRows.trailingBreak(ScriptRows.splitCount(text).body) else { return nil }
        return (id, found.edit)
    }

    /// The rest between rounds, on the box's edge beside its count: quiet grey, tappable for
    /// the break's popover (change it, or take it out).
    private func breakLabel(_ edit: MedValueEdit, box: UUID, line: UUID) -> some View {
        Button {
            breakEditing = box
        } label: {
            Text("‖" + edit.text(for: edit.value))
                .font(Font(medCountFont))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Rest between rounds, \(edit.value) seconds")
        .popover(isPresented: Binding(
            get: { breakEditing == box },
            set: { if !$0 { breakEditing = nil } }
        )) {
            MedValuePopover(edit: edit, onChange: { value in
                editEdgeBreak(line) { body, edit in
                    (body as NSString).replacingCharacters(in: edit.valueRange, with: edit.text(for: value))
                }
            }, onRemove: {
                breakEditing = nil
                editEdgeBreak(line) { body, edit in
                    let ns = body as NSString
                    var out = ns.replacingCharacters(in: MedValueEdit.removalRange(for: edit.hitRange, in: ns), with: "")
                    while out.last == " " || out.last == "\t" { out.removeLast() }
                    return out
                }
            })
            .presentationCompactAdaptation(.popover)
        }
    }

    /// Rewrites the line's body around its current trailing break; a line left empty goes.
    private func editEdgeBreak(_ line: UUID, _ transform: @escaping (String, MedValueEdit) -> String) {
        change { elements in
            guard let i = elements.firstIndex(where: { $0.isLine && $0.id == line }),
                  case .line(_, let text) = elements[i] else { return }
            let (body, count) = ScriptRows.splitCount(text)
            guard let found = ScriptRows.trailingBreak(body) else { return }
            let updated = transform(body, found.edit)
            if updated.trimmingCharacters(in: .whitespaces).isEmpty && count == nil {
                elements.remove(at: i)
                ScriptRows.removeEmptyRepeats(&elements)
            } else {
                elements[i] = .line(id: line, text: ScriptRows.joinCount(updated, count))
            }
        }
    }

    // MARK: Edits

    private func setLineCount(_ id: UUID, _ count: Int?) {
        change { elements in
            guard let i = elements.firstIndex(where: { $0.isLine && $0.id == id }),
                  case .line(_, let text) = elements[i] else { return }
            elements[i] = .line(id: id, text: ScriptRows.joinCount(ScriptRows.splitCount(text).body, count))
        }
    }

    /// Return: the text after the caret becomes a new line below, at the same level.
    private func split(_ id: UUID, after: String) {
        let new = UUID()
        change { elements in
            guard let i = elements.firstIndex(where: { $0.isLine && $0.id == id }),
                  case .line(_, let text) = elements[i] else { return }
            // The field already kept the text before the caret; the line's own count (shown
            // beside the field) stays with it.
            _ = text
            elements.insert(.line(id: new, text: after), at: i + 1)
        }
        focus(new, at: 0)
    }

    /// Backspace at a line's start: it joins the line above. The first line in a repeat steps
    /// out of the repeat instead; the first line of the script does nothing.
    private func joinUp(_ id: UUID) {
        guard let i = index(of: id) else { return }
        if i > 0, case .open = elements[i - 1] {
            change { ScriptRows.outdent(i, in: &$0) }
            focus(id, at: 0)
            return
        }
        guard let above = elements[..<i].lastIndex(where: \.isLine),
              case .line(let aboveID, let aboveText) = elements[above],
              case .line(_, let text) = elements[i] else { return }
        let joinAt = (ScriptRows.splitCount(aboveText).body as NSString).length
        change { elements in
            let (aboveBody, aboveCount) = ScriptRows.splitCount(aboveText)
            let (body, count) = ScriptRows.splitCount(text)
            elements[above] = .line(id: aboveID, text: ScriptRows.joinCount(aboveBody + body, count ?? aboveCount))
            elements.remove(at: i)
            ScriptRows.removeEmptyRepeats(&elements)
        }
        focus(aboveID, at: joinAt)
    }

    /// Pasted lines go in below, at the same level; brackets in them make repeats.
    private func paste(_ lines: [String], rest: String, after id: UUID) {
        guard !lines.isEmpty else { return }
        var pasted = ScriptRows.parse(lines.joined(separator: "\n"))
        // What followed the paste goes on the end of its last line.
        if let last = pasted.lastIndex(where: \.isLine), case .line(let lastID, let text) = pasted[last] {
            pasted[last] = .line(id: lastID, text: text + rest)
        }
        let target = pasted.last(where: \.isLine)?.id
        change { elements in
            guard let i = elements.firstIndex(where: { $0.isLine && $0.id == id }) else { return }
            elements.insert(contentsOf: pasted, at: i + 1)
        }
        if let target, case .line(_, let text)? = elements.first(where: { $0.id == target }) {
            focus(target, at: (text as NSString).length - (rest as NSString).length)
        }
    }

    private func lineActions(for id: UUID) -> MedLineActions {
        let i = index(of: id) ?? 0
        return MedLineActions(
            canIndent: ScriptRows.canIndent(i, in: elements),
            canOutdent: ScriptRows.canOutdent(i, in: elements),
            indent: {
                guard let i = index(of: id) else { return }
                change { ScriptRows.indent(i, in: &$0) }
            },
            outdent: {
                guard let i = index(of: id) else { return }
                change { ScriptRows.outdent(i, in: &$0) }
            },
            repeatLine: {
                guard let i = index(of: id), case .line(_, let text) = elements[i],
                      ScriptRows.splitCount(text).count == nil else { return }
                setLineCount(id, 2)
            },
            cutLine: {
                guard let i = index(of: id), case .line(_, let text) = elements[i] else { return }
                UIPasteboard.general.string = text
                deleteLine(id)
            },
            copyLine: {
                guard let i = index(of: id), case .line(_, let text) = elements[i] else { return }
                UIPasteboard.general.string = text
            },
            deleteLine: { deleteLine(id) })
    }

    private func deleteLine(_ id: UUID) {
        guard let i = index(of: id) else { return }
        let next = elements[(i + 1)...].first(where: \.isLine)?.id ?? elements[..<i].last(where: \.isLine)?.id
        change { elements in
            elements.remove(at: i)
            ScriptRows.removeEmptyRepeats(&elements)
        }
        focus(next, at: 0)
    }
}

/// A repeat count's popover: the count, one more or fewer, and taking the repeat away.
private struct RepeatCountPopover: View {
    @State var count: Int
    let set: (Int) -> Void
    let remove: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("Repeat").font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                Button(role: .destructive, action: remove) {
                    Image(systemName: "trash")
                }
                .accessibilityLabel("Remove Repeat")
            }
            Text("\(count) times").font(.title2.weight(.semibold)).monospacedDigit()
            HStack {
                Button("−1") { step(-1) }.disabled(count <= 2)
                Spacer()
                Button("+1") { step(1) }
            }
            .font(.title3)
        }
        .padding(16)
        .frame(width: 240)
    }

    private func step(_ delta: Int) {
        count = max(2, count + delta)
        set(count)
    }
}
