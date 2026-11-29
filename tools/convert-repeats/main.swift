import Foundation

// One-off: rewrites old prefix and stanza repeats (`×4 text`, `×5𝄐28″ …`) in every script of a
// library folder into today's syntax, using the fixes the editor offers. Each changed file keeps
// its modification date, so the main screen's ordering doesn't move. Files without old repeats
// aren't touched.
//
//   main <library folder> --dry-run              lists what would change, with each line before and after
//   main <library folder> --backup <folder>      copies the whole library there first, then converts

let args = CommandLine.arguments
guard args.count >= 3 else {
    print("usage: run.sh <library folder> (--dry-run | --backup <folder>)")
    exit(2)
}
let root = URL(fileURLWithPath: (args[1] as NSString).expandingTildeInPath, isDirectory: true)
let dryRun = args[2] == "--dry-run"
var backupFolder: URL?
if !dryRun {
    guard args[2] == "--backup", args.count >= 4 else {
        print("Give --dry-run, or --backup <folder> to convert.")
        exit(2)
    }
    backupFolder = URL(fileURLWithPath: (args[3] as NSString).expandingTildeInPath, isDirectory: true)
}

let fm = FileManager.default

/// Applies the deprecation fixes until none are left (a fix can uncover a nested one).
func convert(_ source: String) -> (text: String, unfixed: [MeditationDiagnostic]) {
    var text = source
    for _ in 0..<50 {
        let old = MeditationParser.diagnose(text).filter(\.isDeprecation)
        guard let fix = old.compactMap(\.fix).first else { return (text, old) }
        text = (text as NSString).replacingCharacters(in: fix.range, with: fix.replacement)
    }
    return (text, MeditationParser.diagnose(text).filter(\.isDeprecation))
}

/// What a script plays, with spoken text left out (pools pick it at random).
func shape(_ source: String) -> String {
    MeditationParser.parse(source).steps.map { step -> String in
        switch step {
        case .speak: return "speak"
        case .pause(let t): return "pause \(t)"
        case .countdown(let t): return "countdown \(t)"
        case .bell(let id): return "bell \(id)"
        }
    }.joined(separator: "\n")
}

var files: [URL] = []
if let walker = fm.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
    for case let url as URL in walker where url.pathExtension == "med" { files.append(url) }
}
files.sort { $0.path < $1.path }

var changes: [(url: URL, text: String, date: Date?)] = []
var problems = 0
for url in files {
    guard let source = try? String(contentsOf: url, encoding: .utf8) else {
        print("✗ can't read \(url.path)"); problems += 1; continue
    }
    guard MeditationParser.diagnose(source).contains(where: \.isDeprecation) else { continue }
    let name = String(url.path.dropFirst(root.path.count + 1))
    let (text, unfixed) = convert(source)
    if !unfixed.isEmpty {
        print("✗ \(name): \(unfixed.count) old repeat(s) with no automatic fix, left as is:")
        for d in unfixed { print("    line \(d.line): \(d.message)") }
        problems += 1
        continue
    }
    // Same steps before and after, where the script plays the same way each time.
    if shape(source) == shape(source), shape(source) != shape(text) {
        print("✗ \(name): converted script wouldn't play the same, left as is")
        problems += 1
        continue
    }
    let date = (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    changes.append((url, text, date))
    print("• \(name)")
    let before = source.components(separatedBy: "\n"), after = text.components(separatedBy: "\n")
    let beforeSet = Set(after), afterSet = Set(before)
    for line in before where !beforeSet.contains(line) { print("    - \(line)") }
    for line in after where !afterSet.contains(line) { print("    + \(line)") }
}

print("\n\(changes.count) of \(files.count) scripts to convert, \(problems) left as is.")
if dryRun || changes.isEmpty { exit(problems > 0 ? 1 : 0) }

if let backupFolder {
    let stamp = Int(Date().timeIntervalSince1970)
    let copy = backupFolder.appendingPathComponent("Meditations-before-repeats-\(stamp)", isDirectory: true)
    do {
        try fm.createDirectory(at: backupFolder, withIntermediateDirectories: true)
        try fm.copyItem(at: root, to: copy)
        print("Backed up to \(copy.path)")
    } catch {
        print("Backup failed, nothing changed: \(error)")
        exit(1)
    }
}

for change in changes {
    do {
        try change.text.write(to: change.url, atomically: true, encoding: .utf8)
        if let date = change.date {
            try fm.setAttributes([.modificationDate: date], ofItemAtPath: change.url.path)
        }
    } catch {
        print("✗ couldn't write \(change.url.path): \(error)")
    }
}
print("Converted \(changes.count) scripts.")
