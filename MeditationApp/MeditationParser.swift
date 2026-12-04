import Foundation

/// A likely mistake in a meditation script, located for display in the editor.
struct MeditationDiagnostic: Identifiable {
    let line: Int
    let range: NSRange      // UTF-16 range in the script source
    let message: String
    var fix: MeditationFix? = nil
    var id: String { "\(range.location):\(message)" }
}

/// A rewrite that resolves a diagnostic: replace `range` of the script with `replacement`.
struct MeditationFix {
    let title: String
    let range: NSRange      // UTF-16 range in the script source
    let replacement: String
}

struct MeditationParser {

    // MARK: - Public

    static func parse(_ source: String) -> Meditation {
        let lines = source.components(separatedBy: .newlines)
        let parsedTitle = Self.title(in: source)
        let title = parsedTitle.isEmpty ? "Untitled" : parsedTitle
        var pools: [String: Pool] = [:]
        var bindings: [String: Pick] = [:]
        var steps: [Tagged] = []
        var builder = NodeBuilder()
        let poolHeaders = poolHeaderFlags(lines)
        var i = 0

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // Skip empty lines
            if trimmed.isEmpty { i += 1; continue }

            // Comments and the title line: the title comes from title(in:), skip here
            if trimmed.hasPrefix("#") {
                i += 1; continue
            }

            // Pool definition: "~ name" or "~name" in column 1 (with nothing else on the line),
            // with indented items under it. Any other "~name", even alone on a line, is a
            // pool reference, handled by the tokenizer.
            if poolHeaders[i] {
                let poolName = trimmed.dropFirst().trimmingCharacters(in: .whitespaces)
                var items: [(String, Gender?, Int)] = []
                i += 1
                while i < lines.count {
                    let itemLine = lines[i]
                    guard itemLine.hasPrefix("  ") || itemLine.hasPrefix("\t") else { break }
                    let itemTrimmed = itemLine.trimmingCharacters(in: .whitespaces)
                    if itemTrimmed.isEmpty || itemTrimmed.hasPrefix("#") { i += 1; continue }
                    let (text, gender, weight) = parsePoolItem(itemTrimmed)
                    items.append((text, gender, weight))
                    i += 1
                }
                pools[poolName] = Pool(items: items, previous: pools[poolName])
                continue
            }

            builder.beginLine()
            parseLine(trimmed, into: &builder)
            i += 1

            // Expand as soon as no [ group is open, so pools defined further down
            // aren't visible to lines above them.
            if builder.isAtTopLevel {
                steps.append(contentsOf: expand(builder.takeAll(), round: nil, pools: pools, bindings: &bindings))
            }
        }

        // A [ left open runs to the end of the script.
        steps.append(contentsOf: expand(builder.finish(), round: nil, pools: pools, bindings: &bindings))

        return Meditation(title: title, steps: steps.map(\.step), rounds: steps.map(\.round))
    }

    // MARK: - Lightweight Metadata

    /// The title, without full parsing: the first `#` line that isn't only `#word`s, less any
    /// trailing `#word`s. Old `#tag` lines and trailing tags are skipped; tags aren't used.
    static func title(in source: String) -> String {
        for line in source.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("#") else { continue }
            let words = trimmed.components(separatedBy: .whitespaces).filter { !$0.isEmpty }
            if words.allSatisfy({ $0 == "#" || ($0.hasPrefix("#") && $0.count > 1) }) { continue }
            var titleWords = trimmed.dropFirst().components(separatedBy: .whitespaces).filter { !$0.isEmpty }
            while let last = titleWords.last, last.hasPrefix("#"), last.count > 1 { titleWords.removeLast() }
            return titleWords.joined(separator: " ")
        }
        return ""
    }

    // MARK: - Diagnostics

    /// Finds the script problems most likely to go unnoticed until playback, such as a
    /// `~ref` that would be spoken literally because no pool by that name exists yet.
    /// Pools the script defines but no line draws from, so the editor can dim them.
    static func unusedPoolNames(in source: String) -> Set<String> {
        var defined: Set<String> = []
        var used: Set<String> = []
        let lines = source.components(separatedBy: .newlines)
        let headers = poolHeaderFlags(lines)
        for (line, isHeader) in zip(lines, headers) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if isHeader {
                defined.insert(trimmed.dropFirst().trimmingCharacters(in: .whitespaces))
                continue
            }
            let lineNS = line as NSString
            for match in refRegex.matches(in: line, range: NSRange(location: 0, length: lineNS.length)) {
                let poolRange = match.range(at: 2)
                used.insert(lineNS.substring(with: poolRange.location != NSNotFound ? poolRange : match.range(at: 1)))
            }
        }
        return defined.subtracting(used)
    }

    /// The pool each `~name` (or `~name=pool`) in `source` draws from, in the order the lines
    /// reach them, each once. Pool definition lines are skipped; the names may include ones
    /// no pool defines (remembered picks, or typos).
    static func poolReferences(in source: String) -> [String] {
        var order: [String] = []
        let lines = source.components(separatedBy: .newlines)
        let headers = poolHeaderFlags(lines)
        for (line, isHeader) in zip(lines, headers) where !isHeader {
            let lineNS = line as NSString
            for match in refRegex.matches(in: line, range: NSRange(location: 0, length: lineNS.length)) {
                let poolRange = match.range(at: 2)
                let name = lineNS.substring(with: poolRange.location != NSNotFound ? poolRange : match.range(at: 1))
                if !order.contains(name) { order.append(name) }
            }
        }
        return order
    }

    static func diagnose(_ source: String) -> [MeditationDiagnostic] {
        let ns = source as NSString
        var lines: [(text: String, range: NSRange)] = []
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: .byLines) { sub, range, _, _ in
            lines.append((sub ?? "", range))
        }

        // Pool items are drawn later, so refs inside them may name a pool defined anywhere.
        let headers = poolHeaderFlags(lines.map(\.text))
        let allPools = Set(zip(lines, headers).compactMap { line, isHeader -> String? in
            guard isHeader else { return nil }
            return line.text.trimmingCharacters(in: .whitespaces).dropFirst().trimmingCharacters(in: .whitespaces)
        })

        var diagnostics: [MeditationDiagnostic] = []
        var definedPools: Set<String> = []
        var boundNames: Set<String> = []
        var openPool: (name: String, line: Int, range: NSRange, items: Int, redefines: Bool)? = nil
        var openBrackets: [(line: Int, range: NSRange)] = []

        func closeOpenPool() {
            if let pool = openPool, pool.items == 0 {
                diagnostics.append(MeditationDiagnostic(line: pool.line, range: pool.range,
                                                        message: "Pool ~\(pool.name) has no indented items under it."))
            }
            openPool = nil
        }

        for (index, line) in lines.enumerated() {
            let lineNumber = index + 1
            let trimmed = line.text.trimmingCharacters(in: .whitespaces)
            let isIndented = line.text.hasPrefix("  ") || line.text.hasPrefix("\t")
            let isPoolItem = openPool != nil && isIndented

            if !isPoolItem { closeOpenPool() }
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }

            if headers[index] {
                let name = trimmed.dropFirst().trimmingCharacters(in: .whitespaces)
                openPool = (name, lineNumber, line.range, 0, definedPools.contains(name))
                definedPools.insert(name)
                continue
            }
            if isPoolItem { openPool?.items += 1 }

            let lineNS = line.text as NSString
            let lineLength = NSRange(location: 0, length: lineNS.length)

            for match in capitalXRegex.matches(in: line.text, range: lineLength) {
                diagnostics.append(MeditationDiagnostic(
                    line: lineNumber,
                    range: NSRange(location: line.range.location + match.range.location, length: 1),
                    message: "Capital X isn't a repeat marker. Use x or ×.",
                    fix: MeditationFix(title: "Change X to ×",
                                       range: NSRange(location: line.range.location + match.range.location, length: 1),
                                       replacement: "×")))
            }

            if !isPoolItem {
                for (offset, ch) in line.text.utf16.enumerated() where ch == 0x5B || ch == 0x5D {
                    let range = NSRange(location: line.range.location + offset, length: 1)
                    if ch == 0x5B {
                        openBrackets.append((lineNumber, range))
                    } else if openBrackets.popLast() == nil {
                        diagnostics.append(MeditationDiagnostic(line: lineNumber, range: range,
                                                                message: "This ] has no [ before it, so it would be read out.",
                                                                fix: MeditationFix(title: "Remove this ]", range: range, replacement: "")))
                    }
                }
            }

            // Inside a pool's items, its own name means the pool it redefined, if any.
            func isKnownPool(_ name: String) -> Bool {
                guard isPoolItem else { return definedPools.contains(name) }
                if let pool = openPool, pool.name == name { return pool.redefines }
                return allPools.contains(name)
            }
            func message(for name: String) -> String {
                if isPoolItem, let pool = openPool, pool.name == name {
                    return "~\(name) inside its own pool means an earlier ~\(name), and there isn't one, so it would be read out as text."
                }
                return missingPoolMessage(name, definedLater: allPools.contains(name))
            }

            let matches = refRegex.matches(in: line.text, range: NSRange(location: 0, length: lineNS.length))
            for match in matches {
                let name = lineNS.substring(with: match.range(at: 1))
                let range = NSRange(location: line.range.location + match.range.location, length: match.range.length)
                let poolRange = match.range(at: 2)
                if poolRange.location != NSNotFound {
                    // ~name=pool
                    let poolName = lineNS.substring(with: poolRange)
                    if !isKnownPool(poolName) {
                        diagnostics.append(MeditationDiagnostic(line: lineNumber, range: range,
                                                                message: message(for: poolName)))
                    }
                    boundNames.insert(name)
                    continue
                }
                if boundNames.contains(name) { continue }
                if !isKnownPool(name) {
                    diagnostics.append(MeditationDiagnostic(line: lineNumber, range: range,
                                                            message: message(for: name)))
                }
            }
        }
        closeOpenPool()
        for bracket in openBrackets {
            diagnostics.append(MeditationDiagnostic(line: bracket.line, range: bracket.range,
                                                    message: "This [ is never closed, so it runs to the end. Add ] ×N after what it repeats."))
        }
        return diagnostics.sorted { $0.range.location < $1.range.location }
    }

    /// Names a script defines, for offering as `~name` insertions: pools, then remembered picks.
    static func referenceableNames(in source: String) -> (pools: [String], picks: [String]) {
        var pools: [String] = []
        var picks: [String] = []
        let lines = source.components(separatedBy: .newlines)
        let headers = poolHeaderFlags(lines)
        for (line, isHeader) in zip(lines, headers) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") { continue }
            if isHeader {
                let name = trimmed.dropFirst().trimmingCharacters(in: .whitespaces)
                if !pools.contains(name) { pools.append(name) }
                continue
            }
            let ns = line as NSString
            for match in refRegex.matches(in: line, range: NSRange(location: 0, length: ns.length))
            where match.range(at: 2).location != NSNotFound {
                let name = ns.substring(with: match.range(at: 1))
                if !picks.contains(name) { picks.append(name) }
            }
        }
        return (pools, picks)
    }

    private static func missingPoolMessage(_ name: String, definedLater: Bool) -> String {
        definedLater
            ? "~\(name) is used before its pool is defined. Move the pool above this line."
            : "There's no pool named ~\(name), so it would be read out as text."
    }

    /// A capital X where a repeat marker would go.
    private static let capitalXRegex = try! NSRegularExpression(pattern: #"(?:^|(?<=[\s\]]))X\d+(?=$|[\s\[\]])"#)

    /// Whether pool `name` can be written out in place of its references: it's defined once,
    /// and nothing remembers a pick from it (or under its name), since a pick can't be written out.
    static func canInlinePool(_ name: String, in source: String) -> Bool {
        let lines = source.components(separatedBy: .newlines)
        let headers = poolHeaderFlags(lines)
        var definitions = 0
        for (line, isHeader) in zip(lines, headers) {
            if isHeader {
                if line.trimmingCharacters(in: .whitespaces).dropFirst().trimmingCharacters(in: .whitespaces) == name {
                    definitions += 1
                }
                continue
            }
            let ns = line as NSString
            for match in refRegex.matches(in: line, range: NSRange(location: 0, length: ns.length))
            where match.range(at: 2).location != NSNotFound {
                if ns.substring(with: match.range(at: 1)) == name || ns.substring(with: match.range(at: 2)) == name {
                    return false
                }
            }
        }
        return definitions == 1
    }

    /// `source` with each `~name` reference replaced by `text`. Pool definition lines and
    /// unindented `#` lines (title, tags, comments) are left alone. Check `canInlinePool` first.
    static func inliningPool(_ name: String, with text: String, in source: String) -> String {
        let lines = source.components(separatedBy: "\n")
        let headers = poolHeaderFlags(lines)
        return zip(lines, headers).map { line, isHeader in
            let isIndented = line.hasPrefix("  ") || line.hasPrefix("\t")
            if isHeader || (!isIndented && line.trimmingCharacters(in: .whitespaces).hasPrefix("#")) { return line }
            let ns = line as NSString
            var result = line
            // Last first, so earlier ranges still point at the same text.
            for match in refRegex.matches(in: line, range: NSRange(location: 0, length: ns.length)).reversed()
            where match.range(at: 2).location == NSNotFound && ns.substring(with: match.range(at: 1)) == name {
                result = (result as NSString).replacingCharacters(in: match.range, with: text)
            }
            return result
        }.joined(separator: "\n")
    }

    /// Matches `~name` and `~name=pool` the way the tokenizer reads them.
    private static let refRegex = try! NSRegularExpression(
        pattern: #"~([\p{L}_][\p{L}\p{N}_]*)(?:=([\p{L}_][\p{L}\p{N}_]*))?"#)

    // MARK: - Pool Definition Header

    /// Which lines start a pool: a `~name` (or `~ name`) line in column 1 with an indented
    /// line right under it. Anything else, such as a `~name` alone on a line with no items
    /// under it, or an indented `~name` item, draws from the pool instead.
    static func poolHeaderFlags(_ lines: [String]) -> [Bool] {
        func isIndented(_ line: String) -> Bool { line.hasPrefix("  ") || line.hasPrefix("\t") }
        var flags: [Bool] = []
        var inPool = false
        for (index, line) in lines.enumerated() {
            if inPool && isIndented(line) { flags.append(false); continue }
            let next = index + 1 < lines.count ? lines[index + 1] : ""
            inPool = line.hasPrefix("~") && isPoolDefinitionHeader(line) && isIndented(next)
            flags.append(inPool)
        }
        return flags
    }

    /// Whether the line has a pool header's shape, `~ name` or `~name` with nothing else. It
    /// starts a pool only in column 1 with items under it: see `poolHeaderFlags`.
    static func isPoolDefinitionHeader(_ line: String) -> Bool {
        guard line.hasPrefix("~") else { return false }
        let after = line.dropFirst().trimmingCharacters(in: .whitespaces)
        guard !after.isEmpty else { return false }
        return after.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    }

    // MARK: - Pool Item Parsing

    static func parsePoolItem(_ text: String) -> (String, Gender?, Int) {
        let rock = "\u{1FAA8}"
        let rockCount = text.filter { String($0) == rock }.count
        var cleaned = text.replacingOccurrences(of: rock, with: "")
            .trimmingCharacters(in: .whitespaces)

        let gender: Gender?
        if cleaned.hasSuffix("\u{2640}") { // ♀
            cleaned = cleaned.dropLast().trimmingCharacters(in: .whitespaces)
            gender = .female
        } else if cleaned.hasSuffix("\u{2642}") { // ♂
            cleaned = cleaned.dropLast().trimmingCharacters(in: .whitespaces)
            gender = .male
        } else {
            gender = nil
        }

        return (cleaned, gender, rockCount + 1)
    }

    /// Parses "28″", "28\"", "3′", "3'", or "28" -> 28.0 (or 180.0 for minutes)
    private static func parseSeconds(_ token: String) -> TimeInterval {
        let cleaned = token.replacingOccurrences(of: "\u{2033}", with: "") // ″
            .replacingOccurrences(of: "\u{2032}", with: "") // ′
            .replacingOccurrences(of: "\"", with: "")
            .replacingOccurrences(of: "'", with: "")
        let isMinutes = token.contains("\u{2032}") || token.contains("'")
        if isMinutes {
            return (Double(cleaned) ?? 1) * 60
        }
        return Double(cleaned) ?? 0
    }

    /// True if char is a duration unit marker (″, ′, ", or ').
    private static func isDurationUnit(_ ch: Character) -> Bool {
        return ch == "\u{2033}" || ch == "\u{2032}" || ch == "\"" || ch == "'"
    }

    /// True if char is the multiplication sign (× or x).
    private static func isMultSign(_ ch: Character) -> Bool {
        return ch == "\u{00D7}" || ch == "x"
    }

    /// Reads a duration like `28″`, `1.5′` or `28"` starting at `i`, returning seconds and the index after it.
    private static func readDuration(_ chars: [Character], at i: Int) -> (seconds: TimeInterval, next: Int)? {
        var j = i
        var numStr = ""
        while j < chars.count && (chars[j].isNumber || chars[j] == ".") {
            numStr.append(chars[j])
            j += 1
        }
        guard !numStr.isEmpty, j < chars.count, isDurationUnit(chars[j]) else { return nil }
        numStr.append(chars[j])
        return (parseSeconds(numStr), j + 1)
    }

    // MARK: - Repeats, groups and breaks

    /// A script's playable structure. Repeats are kept unexpanded so each round draws pools afresh.
    private indirect enum Node {
        case text(String)               // spoken text with inline pauses, pool refs, countdowns and bells
        case group([Node])              // [ … ]
        case repeated(Int, [Node])      // … ×N
        case rest(TimeInterval)         // ‖28″ — a break between rounds of the enclosing repeat
    }

    /// Collects nodes line by line, keeping `[` groups open across lines.
    private struct NodeBuilder {
        private struct Scope {
            var nodes: [Node] = []
            var lineStart = 0           // where the current line's nodes begin
        }
        private var stack: [Scope] = [Scope()]

        var isAtTopLevel: Bool { stack.count == 1 }

        mutating func beginLine() {
            stack[stack.count - 1].lineStart = stack[stack.count - 1].nodes.count
        }

        mutating func append(_ node: Node) {
            stack[stack.count - 1].nodes.append(node)
        }

        mutating func open() {
            stack.append(Scope())
        }

        /// Closes the innermost `[`. Returns false if none is open.
        @discardableResult
        mutating func close() -> Bool {
            guard stack.count > 1 else { return false }
            let scope = stack.removeLast()
            append(.group(scope.nodes))
            return true
        }

        /// Postfix `×N`: wraps the group just closed, or else everything to its left on this line.
        mutating func repeatTail(_ count: Int, groupOnly: Bool) {
            var scope = stack[stack.count - 1]
            let start = groupOnly ? scope.nodes.count - 1 : scope.lineStart
            guard start >= 0, start < scope.nodes.count else { return }
            let body = Array(scope.nodes[start...])
            scope.nodes.replaceSubrange(start..., with: [.repeated(count, body)])
            stack[stack.count - 1] = scope
        }

        mutating func takeAll() -> [Node] {
            let nodes = stack[0].nodes
            stack[0] = Scope()
            return nodes
        }

        mutating func finish() -> [Node] {
            while close() {}
            return takeAll()
        }
    }

    /// Reads a postfix `×N` / `xN` at `i`: it must stand alone, after a space, line start or `]`.
    private static func readRepeatMarker(_ chars: [Character], at i: Int) -> (count: Int, next: Int)? {
        guard isMultSign(chars[i]) else { return nil }
        if i > 0 && !(chars[i - 1].isWhitespace || chars[i - 1] == "]") { return nil }
        var j = i + 1
        var numStr = ""
        while j < chars.count && chars[j].isNumber {
            numStr.append(chars[j])
            j += 1
        }
        guard let count = Int(numStr) else { return nil }
        if j < chars.count && !(chars[j].isWhitespace || "[]‖|".contains(chars[j])) { return nil }
        return (count, j)
    }

    /// Reads a break `‖28″` / `||28"` at `i`. A break with no duration rests 28 seconds.
    private static func readBreak(_ chars: [Character], at i: Int) -> (seconds: TimeInterval, next: Int)? {
        var j: Int
        if chars[i] == "\u{2016}" {
            j = i + 1
        } else if chars[i] == "|" && i + 1 < chars.count && chars[i + 1] == "|" {
            j = i + 2
        } else {
            return nil
        }
        while j < chars.count && (chars[j] == " " || chars[j] == "\t") { j += 1 }
        return readDuration(chars, at: j) ?? (28, j)
    }

    /// Splits one line into text, `[ ]` groups, postfix `×N` repeats and `‖` breaks.
    private static func parseLine(_ line: String, into builder: inout NodeBuilder) {
        let chars = Array(line)
        var text = ""
        var afterGroup = false      // only whitespace since the last `]`

        func flushText() {
            if !text.allSatisfy(\.isWhitespace) {
                builder.append(.text(text))
            }
            text = ""
        }

        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch == "[" {
                flushText()
                builder.open()
                afterGroup = false
                i += 1
                continue
            }
            if ch == "]" && !builder.isAtTopLevel {
                flushText()
                builder.close()
                afterGroup = true
                i += 1
                continue
            }
            if let marker = readRepeatMarker(chars, at: i) {
                flushText()
                builder.repeatTail(marker.count, groupOnly: afterGroup)
                afterGroup = false
                i = marker.next
                continue
            }
            if let brk = readBreak(chars, at: i) {
                flushText()
                builder.append(.rest(brk.seconds))
                afterGroup = false
                i = brk.next
                continue
            }
            if !ch.isWhitespace { afterGroup = false }
            text.append(ch)
            i += 1
        }
        flushText()
    }

    // MARK: - Expansion

    /// A step and the innermost repeat round it was expanded in.
    private struct Tagged {
        let step: MeditationStep
        var round: Meditation.Round?
    }

    /// Expands nodes into steps. `round` is the innermost enclosing repeat's progress,
    /// which decides what a `‖` break says. Each step is tagged with that round.
    private static func expand(
        _ nodes: [Node],
        round: (index: Int, count: Int)?,
        pools: [String: Pool],
        bindings: inout [String: Pick]
    ) -> [Tagged] {
        let tag = round.map { Meditation.Round(index: $0.index, count: $0.count) }
        var steps: [Tagged] = []
        func add(_ new: [MeditationStep]) {
            steps.append(contentsOf: new.map { Tagged(step: $0, round: tag) })
        }
        for node in nodes {
            switch node {
            case .text(let text):
                add(expandSpeakLine(text, pools: pools, bindings: &bindings))
            case .group(let inner):
                steps.append(contentsOf: expand(inner, round: round, pools: pools, bindings: &bindings))
            case .repeated(let count, let body):
                for index in 0..<max(count, 0) {
                    steps.append(contentsOf: expand(body, round: (index, count), pools: pools, bindings: &bindings))
                }
                if count > 0 && containsOwnBreak(body) {
                    add([.speak("End")])
                }
            case .rest(let secs):
                guard let round = round else {
                    // Outside any repeat a break is just a pause.
                    add([.pause(secs)])
                    continue
                }
                // Skipped after the final round.
                if round.index < round.count - 1 {
                    add([
                        .speak("Rest."),
                        .pause(secs),
                        .speak(round.index < round.count - 2 ? "Again." : "One last time."),
                        .pause(1),
                    ])
                }
            }
        }
        return steps
    }

    /// True if a break in `nodes` belongs to the repeat directly around them (not a nested one).
    private static func containsOwnBreak(_ nodes: [Node]) -> Bool {
        nodes.contains { node in
            switch node {
            case .rest: return true
            case .group(let inner): return containsOwnBreak(inner)
            case .text, .repeated: return false
            }
        }
    }

    // MARK: - Speak Line Expansion

    /// A remembered pool draw, bound with `~name=pool` and replayed by later `~name` references.
    private struct Pick {
        let expansion: Expansion
        let gender: Gender?
    }

    /// What a pool draw expands to: plain text that joins the surrounding sentence,
    /// or separate steps when the drawn item carries its own timing or bells.
    private enum Expansion {
        case text(String)
        case steps([MeditationStep])
    }

    /// Draws from a pool and expands the item, resolving nested pool refs, pauses, etc.
    /// Inside the drawn item, the pool's own name means the pool it redefined, or nothing
    /// (spoken as written) if it redefined none. Pools being drawn can't be drawn again
    /// further in, so pools that reference themselves or each other can't nest forever.
    private static func drawPick(named name: String, from pool: Pool, pools: [String: Pool], bindings: inout [String: Pick]) -> Pick {
        let drawn = pool.draw()
        let gender = pool.lastGender
        // Re-tokenize drawn text to resolve nested pool refs, pauses, etc.
        let innerTokens = tokenize(drawn)
        let hasNestedSpecials = innerTokens.contains(where: {
            if case .text = $0 { return false }; return true
        })
        guard hasNestedSpecials else { return Pick(expansion: .text(drawn), gender: gender) }
        var scope = pools
        scope[name] = pool.previous
        let nestedSteps = expandSpeakLine(drawn, pools: scope, bindings: &bindings)
        if nestedSteps.count == 1, case .speak(let nestedText) = nestedSteps[0] {
            return Pick(expansion: .text(nestedText), gender: gender)
        }
        return Pick(expansion: .steps(nestedSteps), gender: gender)
    }

    /// Whether text ends with the word "I" and a space, so what follows is said by "I".
    static func endsWithI(_ text: String) -> Bool {
        text.range(of: #"(^|[^\p{L}'’])I[ \t]+$"#, options: .regularExpression) != nil
    }

    /// An item said after "I": a leading "be" becomes "am" ("be impressed" → "am impressed").
    /// Anything else is left alone: other verbs read the same after "to" and after "I".
    static func firstPerson(_ text: String) -> String {
        guard let range = text.range(of: #"^\s*[Bb]e(?=\s|$)"#, options: .regularExpression) else { return text }
        let matched = text[range]
        let leading = matched.prefix { $0.isWhitespace }
        let am = matched.contains("B") ? "Am" : "am"
        return leading + am + text[range.upperBound...]
    }

    /// Expands a single speak line into steps, resolving pools, pauses, countdowns, and pronouns.
    private static func expandSpeakLine(_ line: String, pools: [String: Pool], bindings: inout [String: Pick]) -> [MeditationStep] {
        var steps: [MeditationStep] = []
        var currentGender: Gender? = nil

        // Split line into segments: text, pauses, countdowns, pool refs
        let segments = tokenize(line)

        var textBuffer = ""

        func insert(_ pick: Pick) {
            if let g = pick.gender {
                currentGender = g
            }
            // Right after "I", an item that starts with "be" says "am": "to ~purposes" and
            // "I ~purposes" both read right from one "be impressed…" item.
            let afterI = Self.endsWithI(textBuffer)
            switch pick.expansion {
            case .text(let t):
                textBuffer += afterI ? Self.firstPerson(t) : t
            case .steps(let nestedSteps):
                // Flush current text buffer before inserting nested content
                if !textBuffer.trimmingCharacters(in: .whitespaces).isEmpty {
                    let resolved = PronounResolver.resolve(textBuffer.trimmingCharacters(in: .whitespaces), gender: currentGender)
                    steps.append(.speak(resolved))
                    textBuffer = ""
                }
                // Recursively expanded content contains timing or bells, so keep it as separate steps.
                var nested = nestedSteps
                if afterI, case .speak(let first)? = nested.first {
                    nested[0] = .speak(Self.firstPerson(first))
                }
                steps.append(contentsOf: nested)
            }
        }

        for segment in segments {
            switch segment {
            case .text(let t):
                textBuffer += t
            case .poolRef(let name):
                // A bound pick takes precedence over a pool of the same name.
                if let pick = bindings[name] {
                    insert(pick)
                } else if let pool = pools[name] {
                    insert(drawPick(named: name, from: pool, pools: pools, bindings: &bindings))
                } else {
                    textBuffer += "~\(name)"
                }
            case .bind(let name, let poolName):
                // ~name=pool draws fresh, speaks it, and remembers it for later ~name refs.
                if let pool = pools[poolName] {
                    let pick = drawPick(named: poolName, from: pool, pools: pools, bindings: &bindings)
                    bindings[name] = pick
                    insert(pick)
                } else {
                    textBuffer += "~\(name)=\(poolName)"
                }
            case .dots(let count):
                // Flush text buffer, then pause
                if !textBuffer.trimmingCharacters(in: .whitespaces).isEmpty {
                    let resolved = PronounResolver.resolve(textBuffer.trimmingCharacters(in: .whitespaces), gender: currentGender)
                    steps.append(.speak(resolved))
                    textBuffer = ""
                }
                steps.append(.pause(TimeInterval(count)))
            case .seconds(let secs):
                if !textBuffer.trimmingCharacters(in: .whitespaces).isEmpty {
                    let resolved = PronounResolver.resolve(textBuffer.trimmingCharacters(in: .whitespaces), gender: currentGender)
                    steps.append(.speak(resolved))
                    textBuffer = ""
                }
                steps.append(.pause(secs))
            case .countdown(let secs):
                if !textBuffer.trimmingCharacters(in: .whitespaces).isEmpty {
                    let resolved = PronounResolver.resolve(textBuffer.trimmingCharacters(in: .whitespaces), gender: currentGender)
                    steps.append(.speak(resolved))
                    textBuffer = ""
                }
                steps.append(.countdown(secs))
            case .bell(let id):
                if !textBuffer.trimmingCharacters(in: .whitespaces).isEmpty {
                    let resolved = PronounResolver.resolve(textBuffer.trimmingCharacters(in: .whitespaces), gender: currentGender)
                    steps.append(.speak(resolved))
                    textBuffer = ""
                }
                steps.append(.bell(id))
            }
        }

        // Flush remaining text
        if !textBuffer.trimmingCharacters(in: .whitespaces).isEmpty {
            let resolved = PronounResolver.resolve(textBuffer.trimmingCharacters(in: .whitespaces), gender: currentGender)
            steps.append(.speak(resolved))
        }

        return steps
    }

    // MARK: - Tokenizer

    private enum Token {
        case text(String)
        case poolRef(String)
        case bind(String, String)   // ~name=pool
        case dots(Int)
        case seconds(TimeInterval)
        case countdown(TimeInterval)
        case bell(String)
    }

    private static func tokenize(_ line: String) -> [Token] {
        var tokens: [Token] = []
        var textBuf = ""
        let chars = Array(line)
        var i = 0
        func nextIsDigit(after j: Int) -> Bool { j + 1 < chars.count && chars[j + 1].isNumber }

        while i < chars.count {
            let ch = chars[i]

            // Middle dot: ·
            if ch == "\u{00B7}" {
                if !textBuf.isEmpty {
                    tokens.append(.text(textBuf))
                    textBuf = ""
                }
                var dotCount = 0
                while i < chars.count && chars[i] == "\u{00B7}" {
                    dotCount += 1
                    i += 1
                }
                tokens.append(.dots(dotCount))
                continue
            }

            // Countdown: ↓ before a duration (`↓3′`), or the old ⏳ (store scripts may still have it)
            if ch == "\u{23F3}" || (ch == "\u{2193}" && nextIsDigit(after: i)) {
                if !textBuf.isEmpty {
                    tokens.append(.text(textBuf))
                    textBuf = ""
                }
                i += 1
                var numStr = ""
                while i < chars.count && (chars[i].isNumber || chars[i] == "." || isDurationUnit(chars[i])) {
                    numStr.append(chars[i])
                    i += 1
                }
                let secs = parseSeconds(numStr)
                tokens.append(.countdown(secs))
                continue
            }

            // Bell / chime / gong emoji → bell token with id
            if let bellID = BellRegistry.id(for: ch) {
                if !textBuf.isEmpty {
                    tokens.append(.text(textBuf))
                    textBuf = ""
                }
                i += 1
                tokens.append(.bell(bellID))
                continue
            }

            // Pool reference: ~name (must be followed by a letter or underscore)
            if ch == "~" && i + 1 < chars.count && (chars[i+1].isLetter || chars[i+1] == "_") {
                if !textBuf.isEmpty {
                    tokens.append(.text(textBuf))
                    textBuf = ""
                }
                i += 1 // skip ~
                var name = ""
                while i < chars.count && (chars[i].isLetter || chars[i].isNumber || chars[i] == "_") {
                    name.append(chars[i])
                    i += 1
                }
                // Binding: ~name=pool (pool name must start with a letter or underscore)
                if i + 1 < chars.count && chars[i] == "=" && (chars[i+1].isLetter || chars[i+1] == "_") {
                    i += 1 // skip =
                    var poolName = ""
                    while i < chars.count && (chars[i].isLetter || chars[i].isNumber || chars[i] == "_") {
                        poolName.append(chars[i])
                        i += 1
                    }
                    tokens.append(.bind(name, poolName))
                    continue
                }
                tokens.append(.poolRef(name))
                continue
            }

            // Inline seconds: digits followed by a duration unit (″ ′ " ')
            if ch.isNumber {
                var numStr = String(ch)
                var j = i + 1
                while j < chars.count && (chars[j].isNumber || chars[j] == ".") {
                    numStr.append(chars[j])
                    j += 1
                }
                if j < chars.count && isDurationUnit(chars[j]) {
                    // It's a duration
                    if !textBuf.isEmpty {
                        tokens.append(.text(textBuf))
                        textBuf = ""
                    }
                    numStr.append(chars[j])
                    let secs = parseSeconds(numStr)
                    tokens.append(.seconds(secs))
                    i = j + 1
                    continue
                }
                // Not a duration, treat as regular text
                textBuf.append(ch)
                i += 1
                continue
            }

            textBuf.append(ch)
            i += 1
        }

        if !textBuf.isEmpty {
            tokens.append(.text(textBuf))
        }

        return tokens
    }
}
