import SwiftUI

/// Pushed from the meditation list. The title sits at the top as a field (Evergreen, Share and Archive
/// are in a small ⋯ menu by the title, listening stats in a line over it), then the script, then
/// each pool as a well; the file is still the same plain text, written with its pools gathered
/// at the top. Play (a floating button) tries out the script as it stands; pause and stop are on
/// the now-playing bar, and it keeps playing after you go back. Opening another meditation's
/// editor stops what's playing. Any edit stops playback, so the next play starts from the top.
/// Edits save themselves a moment after you stop typing, and again on leaving the page or the app.
struct MeditationEditorView: View {
    // The page's own copies, not bindings to the list's: the list reuses its values for the
    // next editor it opens, and an editor on its way out, still bound to them, once saved the
    // next meditation's text over its own file.
    @State var content: String
    @State var filename: String
    @State var isNew: Bool
    /// The file as it was opened; nil for a new one. Once autosave has written the file, or
    /// renamed it, `fileURL` is where it is now.
    let sourceURL: URL?
    let onSave: (_ filename: String, _ content: String) -> Void
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appPalette) private var palette
    @Environment(\.nowPlayingBarShown) private var nowPlayingBarShown
    @Environment(MeditationPlayer.self) private var player
    @State private var pendingFix: MeditationFix? = nil
    /// The script and filename as last written to disk (or as opened).
    @State private var saved: (content: String, filename: String)?
    /// The file's name follows the title (`date-slug`) while this is set: for a new
    /// meditation, or one whose name still is what its title gives.
    @State private var followsTitle = false
    /// The name this page's file has on disk: the opened file's, or what autosave last wrote.
    /// A rename removes it; a name that belongs to some other meditation is never written over.
    @State private var diskName: String?
    /// Set once this page plays its script, so a new meditation (no file yet) knows it's the
    /// one playing.
    @State private var startedHere = false
    /// The meditation in its three parts: the title, the pools, and the script. Worked out
    /// from `content` when the page opens or something else changes it, so typing in the
    /// script never moves text around under the caret.
    @State private var doc = MedDocument("")
    /// The well whose section to scroll to, once it's laid out.
    @State private var scrollTarget: String?
    /// The well to give a new blank item and focus, once it's laid out.
    @State private var focusRequest: String?
    /// The well with an item being typed in.
    @State private var focusedWell: String?
    @State private var namingNewPool = false
    @State private var newPoolName = ""
    /// Whether it's in the Evergreen folder.
    @State private var evergreen = false
    /// Without eras everything is Evergreen, so there's nothing to mark.
    @State private var hasEras = true
    /// Share to Store is open.
    @State private var sharing = false
    /// Archived from the ⋯ menu: the page is on its way out and saves nothing more.
    @State private var archived = false
    /// The title as typed. Written into the header as it changes, but read back from it only
    /// while the field isn't being typed in: the header keeps one space between words, so
    /// reading it back mid-word would reset the field and throw the caret to the end.
    @State private var titleDraft = ""
    @FocusState private var titleFocused: Bool
    /// Set while the page writes out repeats as it opens, which isn't an edit.
    @State private var layingOutRepeats = false

    /// Where this page's file is now, so a play counts for (and lights up) the right row after
    /// a new meditation's first autosave or a rename.
    private var fileURL: URL? {
        guard let diskName else { return sourceURL }
        return MeditationLibrary.shared.url(forName: diskName) ?? sourceURL
    }

    private var hasChanges: Bool {
        guard let saved else { return false }
        return saved.content != content || saved.filename != filename
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    // Long lines are hard to follow on iPad, so cap the measure and center it.
                    VStack(alignment: .leading, spacing: 0) {
                        statsBanner
                        headerFields
                        // One row per line; repeats are boxes around their rows.
                        ScriptRowsEditor(
                            script: scriptBinding,
                            references: MeditationParser.referenceableNames(in: content),
                            onOpenPool: { dismissKeyboard(); gatherTypedPools(); scrollToWell($0) },
                            onMakePool: { addPool(named: $0, item: $1) }
                        )
                        wells
                    }
                    .frame(maxWidth: 720)
                    .frame(maxWidth: .infinity)
                    .background {
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture { dismissKeyboard() }
                    }
                }
                .scrollDismissesKeyboard(.interactively)
                // A tap on the page's empty space (between and below the wells) puts the
                // keyboard away; fields and buttons on top take their own taps.
                .background {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { dismissKeyboard() }
                }
                // Play floats at the bottom corner while nothing plays; once something does,
                // the now-playing bar takes its place.
                .overlay(alignment: .bottomTrailing) {
                    playButton
                        .padding(.trailing, 20)
                        .padding(.bottom, 16)
                }
                .onChange(of: scrollTarget) { _, name in
                    guard let name else { return }
                    scrollTarget = nil
                    withAnimation(.snappy) { proxy.scrollTo(WellSection.anchor(name), anchor: .top) }
                }
            }

            // A new pool is empty while its first item is typed; that's not a mistake yet.
            let diagnostics = MeditationParser.diagnose(content).filter { diagnostic in
                guard let well = focusedWell else { return true }
                return diagnostic.message != "Pool ~\(well) has no indented items under it."
            }
            if !diagnostics.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(diagnostics.prefix(3)) { diagnostic in
                        // A diagnostic with a known rewrite can be tapped to apply it.
                        Button {
                            pendingFix = diagnostic.fix
                        } label: {
                            HStack(alignment: .firstTextBaseline) {
                                Label {
                                    Text("Line \(diagnostic.line): \(diagnostic.message)")
                                } icon: {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .foregroundStyle(.orange)
                                }
                                .foregroundStyle(Color.primary)
                                if diagnostic.fix != nil {
                                    Spacer(minLength: 8)
                                    Text("Fix")
                                        .fontWeight(.semibold)
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                            .multilineTextAlignment(.leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    if diagnostics.count > 3 {
                        Text("and \(diagnostics.count - 3) more")
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.bar)
            }
        }
        .confirmationDialog(
            pendingFix?.title ?? "",
            isPresented: Binding(
                get: { pendingFix != nil },
                set: { if !$0 { pendingFix = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingFix
        ) { fix in
            if fix.replacement.isEmpty {
                Button("Delete", role: .destructive) { apply(fix) }
            } else {
                Button("Fix") { apply(fix) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { fix in
            if !fix.replacement.isEmpty {
                Text(fix.replacement.trimmingCharacters(in: .whitespaces))
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .alert("New Pool", isPresented: $namingNewPool) {
            TextField("name", text: $newPoolName)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Cancel", role: .cancel) {}
            Button("Create") {
                if let name = MedTextEditor.Coordinator.poolName(from: newPoolName) { addPool(named: name) }
            }
        } message: {
            Text("Its items go in the pool; use it in the script as ~name.")
        }
        .onAppear {
            syncDocument()
            titleDraft = headerTitle
            hasEras = !EraIndex.load().eras.isEmpty
            if saved == nil {
                evergreen = sourceURL.map(MeditationLibrary.isEvergreen) ?? false
                if !isNew { diskName = filename.trimmingCharacters(in: .whitespaces) }
                let derived = MedFilename.derived(from: headerTitle, keepingDateOf: filename)
                followsTitle = isNew
                    || (filename == derived
                        && MeditationStore.shared.link(for: filename) == nil)
                // Before `saved`, so naming a new meditation isn't an edit to save.
                if followsTitle { filename = derived }
                // Lines with several repeats show as boxes in boxes, written out in brackets.
                // It plays the same, so it isn't an edit: not saved until something is, and
                // what's playing carries on.
                // Blank lines at the end are left off too, the same way: they'd only take room.
                let laidOut = medTrimmingTrailingBlankLines(MedRepeatLayout.expandingRepeats(in: doc.script))
                if laidOut != doc.script {
                    layingOutRepeats = true
                    update { $0.script = laidOut }
                }
                saved = (content, filename)
                // Editing one meditation while another plays isn't supported: the now-playing
                // bar would sit under the wrong script. What's playing stops; this script, if
                // it's the one playing, carries on.
                if [MeditationPlayer.State.preparing, .playing, .paused].contains(player.state), !isPlayingThisScript { player.stop() }
            }
        }
        // Autosave once typing pauses. Changing either restarts the wait.
        .task(id: "\(filename)\u{0}\(content)") {
            guard hasChanges else { return }
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            saveIfNeeded()
        }
        .onDisappear {
            removeEmptyWells(except: nil)
            saveIfNeeded()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { saveIfNeeded() }
        }
        // Any edit stops this script's playback; the next play starts again from the top.
        .onChange(of: content) {
            syncDocument()
            if layingOutRepeats {
                layingOutRepeats = false
                return
            }
            stopIfPlaying()
        }
        .onChange(of: filename) { stopIfPlaying() }
        .sheet(isPresented: $sharing) {
            ShareToStoreView(filename: storeID, title: headerTitle, content: content)
        }
    }

    // MARK: Title and pools

    private var headerTitle: String { MeditationParser.title(in: doc.header) }

    /// Picks up a change to `content` made elsewhere (a diagnostic's fix, say); the page's own
    /// edits already match it.
    private func syncDocument() {
        if doc.joined != content { doc = MedDocument(content) }
    }

    private func update(_ change: (inout MedDocument) -> Void) {
        var next = doc
        change(&next)
        doc = next
        if content != next.joined { content = next.joined }
    }

    private var scriptBinding: Binding<String> {
        Binding(get: { doc.script }, set: { script in update { $0.script = script } })
    }

    /// Writes the title line; any old `#tags` in the header go with the rewrite.
    private func setHeader(title: String) {
        update { doc in
            let title = title.trimmingCharacters(in: .whitespaces)
            doc.header = title.isEmpty ? "" : "# \(title)"
        }
        if followsTitle {
            let name = MedFilename.derived(from: title, keepingDateOf: filename)
            if name != filename { filename = name }
        }
    }

    /// Moves the file into the Evergreen folder or back out to its era. A new meditation is
    /// saved first, so there's a file to move.
    private func setEvergreen(_ on: Bool) {
        saveIfNeeded()
        guard let url = fileURL else { return }
        MeditationLibrary.shared.setEvergreen(url, on)
        evergreen = on
        NotificationCenter.default.post(name: .meditationsDidChange, object: nil)
    }

    /// The title, centered, with the ⋯ menu just to its right.
    private var headerFields: some View {
        TitleWithTrailingIcon {
            TextField("Title", text: $titleDraft)
                .focused($titleFocused)
                .font(.title2.weight(.semibold))
                .multilineTextAlignment(.center)
                .submitLabel(.done)
                .onSubmit { dismissKeyboard() }
                .onChange(of: titleDraft) { _, typed in
                    if typed != headerTitle { setHeader(title: typed) }
                }
                // Changed some other way (or typing is done): show the title as the file has it.
                .onChange(of: headerTitle) { _, title in
                    if !titleFocused, titleDraft != title { titleDraft = title }
                }
                .onChange(of: titleFocused) { _, focused in
                    if !focused, titleDraft != headerTitle { titleDraft = headerTitle }
                }
            optionsMenu
        }
        .padding(.horizontal, 20)
        .padding(.top, 4)
        .padding(.bottom, 6)
    }

    /// The meditation's own options, in a small menu by the title: Evergreen, sharing to the
    /// store, and Archive.
    private var optionsMenu: some View {
        let link = MeditationStore.shared.link(for: storeID)
        return Menu {
            if hasEras {
                Button { setEvergreen(!evergreen) } label: {
                    Label(evergreen ? "Remove from All Time Hits" : "Add to All Time Hits", systemImage: "leaf")
                }
            }
            // Downloads stay with their author.
            if link?.role != .downloaded {
                Button {
                    saveIfNeeded()
                    sharing = true
                } label: {
                    Label(link?.role == .shared ? "Update in Store…" : "Share to Store…",
                          systemImage: "square.and.arrow.up")
                }
                .disabled(isNew && fileURL == nil)
            }
            if let recordName = link?.recordName {
                ShareLink(item: MeditationStore.shareURL(for: recordName)) {
                    Label("Share Store Link…", systemImage: "link")
                }
            }
            Divider()
            Button { archive() } label: {
                Label("Archive", systemImage: "archivebox")
            }
            .disabled(fileURL == nil && !hasChanges)
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.body)
                .foregroundStyle(.tertiary)
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        .simultaneousGesture(TapGesture().onEnded { dismissKeyboard() })
        .accessibilityLabel("Options")
    }

    /// What its listening, store link and eras are kept under: the file's name, no extension.
    private var storeID: String {
        diskName ?? filename.trimmingCharacters(in: .whitespaces)
    }

    /// Saves what's typed, moves the file to the archive and goes back to the list.
    private func archive() {
        saveIfNeeded()
        guard let url = fileURL else { return }
        if let playing = player.currentSourceURL,
           MeditationLibrary.shared.id(for: playing) == MeditationLibrary.shared.id(for: url) {
            player.stop()
        }
        archived = true
        _ = FileManager.default.archiveMeditation(at: url)
        NotificationCenter.default.post(name: .meditationsDidChange, object: nil)
        dismiss()
    }

    /// A quiet line over the title: this meditation's listening (last 24 hours, last 7 days,
    /// all time) and when it was last played, with a leaf when it's Evergreen. Nothing for
    /// one never played.
    private var statsBanner: some View {
        let id = storeID
        let active = player.listeningHistory.activeFile == id
        return TimelineView(.periodic(from: .now, by: active ? 1 : 60)) { context in
            let now = context.date
            let record = isNew ? nil : player.listeningHistory.record(for: id, at: now)
            HStack(spacing: 6) {
                if evergreen && hasEras {
                    Image(systemName: "leaf.fill")
                        .foregroundStyle(.green)
                        .accessibilityLabel("All time hit")
                }
                if let record {
                    let day = record.seconds(inLastDayAt: now)
                    let week = record.seconds(inLastDays: 7, at: now)
                    let parts = [
                        day > 0 ? "\(JournalTimeFormatter.string(from: day)) last 24h" : nil,
                        week > day ? "\(JournalTimeFormatter.string(from: week)) this week" : nil,
                        // Each only when it adds something: this week beyond the last 24h,
                        // the total beyond both.
                        record.totalSeconds > max(day, week)
                            ? "\(JournalTimeFormatter.string(from: record.totalSeconds)) total" : nil,
                    ].compactMap { $0 }
                    Text(parts.joined(separator: " · "))
                        .monospacedDigit()
                    if !active {
                        Text("· \(record.lastPlayed.formatted(.relative(presentation: .named)))")
                    }
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity)
            .frame(minHeight: record == nil && !evergreen ? 0 : 16)
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
    }

    // MARK: Wells

    /// The pools in the order the script first reaches them, depth first: a pool the script
    /// draws from, then the pools its items draw from. Pools nothing reaches come last.
    private var wellOrder: [String] {
        let defined = doc.poolNames
        var order: [String] = []
        func visit(_ name: String) {
            guard defined.contains(name), !order.contains(name),
                  let index = doc.poolIndex(named: name) else { return }
            order.append(name)
            let items = doc.pools[index].split(separator: "\n", omittingEmptySubsequences: false)
                .dropFirst().joined(separator: "\n")
            for reference in MeditationParser.poolReferences(in: items) { visit(reference) }
        }
        for reference in MeditationParser.poolReferences(in: doc.script) { visit(reference) }
        for name in defined where !order.contains(name) { order.append(name) }
        return order
    }

    /// One section per pool under the script, its items edited in place, then New Pool.
    private var wells: some View {
        let unused = MeditationParser.unusedPoolNames(in: content)
        let references = MeditationParser.referenceableNames(in: content)
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(wellOrder, id: \.self) { name in
                if let index = doc.poolIndex(named: name) {
                    WellSection(
                        name: name,
                        poolText: doc.pools[index],
                        isUnused: unused.contains(name),
                        canInline: MeditationParser.canInlinePool(name, in: content),
                        references: references,
                        focusRequest: $focusRequest,
                        onWrite: { items in writeWell(name, items: items) },
                        onFocusChange: { wellFocusChanged(name, focused: $0) },
                        onDelete: {
                            update { doc in
                                if let i = doc.poolIndex(named: name) { doc.pools.remove(at: i) }
                            }
                        },
                        onInline: { inlinePool(named: name, with: $0) },
                        onExtract: { items, newPool, text in
                            extract(from: name, items: items, into: newPool, text: text)
                        },
                        onOpenPool: { dismissKeyboard(); scrollToWell($0) })
                    .id(WellSection.anchor(name))
                }
            }
            // Centered under the wells, where the next one would go.
            Button {
                newPoolName = ""
                namingNewPool = true
            } label: {
                Label("New Pool", systemImage: "plus")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 8)
            .padding(.top, 12)
            // Room to scroll the last well clear of the play button.
            .padding(.bottom, 88)
        }
    }

    /// Writes a well's items back into its pool block, and returns the block as written.
    private func writeWell(_ name: String, items: [MedPoolBlock.Item]) -> String {
        var written = ""
        update { doc in
            guard let i = doc.poolIndex(named: name) else { return }
            doc.pools[i] = MedPoolBlock.find(named: name, in: doc.pools[i])?.text(with: items) ?? doc.pools[i]
            written = doc.pools[i]
        }
        return written
    }

    /// A pool typed by hand into the script moves into the wells, where pools are edited.
    private func gatherTypedPools() {
        guard !MedPoolBlock.blockRanges(in: doc.script).isEmpty else { return }
        update { $0 = MedDocument($0.joined) }
    }

    private func scrollToWell(_ name: String) {
        // After this update, so a well just added is there to scroll to.
        DispatchQueue.main.async { scrollTarget = name }
    }

    /// Defines a pool (unless it exists) and scrolls to it. `item`, text taken out of the
    /// script or another pool, is its first item, or one more if the pool exists; without
    /// one, the pool gets a new blank item to type in.
    private func addPool(named name: String, item: String? = nil) {
        let item = item?.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        let firstItem = item.flatMap { $0.isEmpty ? nil : $0 }
        if let index = doc.poolIndex(named: name) {
            if let firstItem, let block = MedPoolBlock.find(named: name, in: doc.pools[index]) {
                update { $0.pools[index] = block.text(with: block.items + [MedPoolBlock.Item(text: firstItem)]) }
            }
        } else {
            // A pool needs an indented line under its `~name` to be one, so a new empty pool
            // gets a blank one until it has items (and goes away if it never does).
            update { $0.pools.append("~ \(name)\n  " + (firstItem ?? "")) }
        }
        if firstItem == nil { focusRequest = name }
        scrollToWell(name)
    }

    /// Typing moved into or out of a well. Leaving one removes any well left with no items,
    /// once it's clear the typing didn't just move to another item of the same well.
    private func wellFocusChanged(_ name: String, focused: Bool) {
        if focused {
            focusedWell = name
            return
        }
        if focusedWell == name { focusedWell = nil }
        DispatchQueue.main.async { removeEmptyWells(except: focusedWell ?? focusRequest) }
    }

    /// Removes pools with no items: with nothing under its `~name` line one wouldn't be a
    /// pool, just a line drawing from one.
    private func removeEmptyWells(except keep: String?) {
        let empty = doc.pools.indices.filter { i in
            guard let block = MedPoolBlock.blockRanges(in: doc.pools[i]).first,
                  let found = MedPoolBlock.find(named: block.name, in: doc.pools[i]) else { return true }
            return block.name != keep && found.items.isEmpty
        }
        guard !empty.isEmpty else { return }
        update { doc in
            for i in empty.reversed() { doc.pools.remove(at: i) }
        }
    }

    /// Writes `text` in place of every `~name`, in the script and the other pools, and removes the pool.
    private func inlinePool(named name: String, with text: String) {
        update { doc in
            guard let index = doc.poolIndex(named: name) else { return }
            doc.pools.remove(at: index)
            doc.pools = doc.pools.map { MeditationParser.inliningPool(name, with: text, in: $0) }
            doc.script = MeditationParser.inliningPool(name, with: text, in: doc.script)
        }
    }

    /// Saves pool `name` with `items` (selected text in one of them now `~newPool`), then
    /// moves the text into `newPool` and scrolls to that one.
    private func extract(from name: String, items: [MedPoolBlock.Item], into newPool: String, text: String) {
        update { doc in
            if let i = doc.poolIndex(named: name) {
                doc.pools[i] = MedPoolBlock.find(named: name, in: doc.pools[i])?.text(with: items) ?? doc.pools[i]
            }
        }
        addPool(named: newPool, item: text)
    }

    /// A round play button floating at the bottom corner: plays the script as it stands. Pause
    /// and stop are on the now-playing bar, so it shows only while that bar is down. It's the
    /// bar's colour, and it becomes the bar: on Play a stand-in drawn over everything
    /// (`ButtonMorphView`, in MeditationApp.swift) stretches from it into the bar, and a stop
    /// shrinks the bar back into it. Meanwhile the real one stays hidden.
    private var playButton: some View {
        let morph = PlayButtonMorph.shared
        let shown = showsPlay && !nowPlayingBarShown && !morph.held
        return Button {
            dismissKeyboard()
            // Write any pending edit first, so a new meditation has a file (and a row)
            // and the play is counted under the name it has now.
            saveIfNeeded()
            startedHere = true
            morph.requestedAt = Date()
            // The player records listening time under the file it is given, so pass where the
            // script is now (after any rename the save just did).
            player.play(MeditationParser.parse(content), sourceURL: fileURL)
        } label: {
            Image(systemName: "play.fill")
                .font(.title2)
                .foregroundStyle(palette.tint)
                .frame(width: 56, height: 56)
                .background(Circle().fill(palette.highlight))
                .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Play")
        .opacity(shown ? 1 : 0)
        .allowsHitTesting(shown)
        .accessibilityHidden(!shown)
        // Where it rests with the bar down: where a morph starts and ends.
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
            if !nowPlayingBarShown { morph.restFrame = frame }
        }
        .onAppear { morph.editorsShown += 1 }
        .onDisappear { morph.editorsShown -= 1 }
    }

    /// Play shows while nothing plays; once something does, pause and stop are on the bar.
    private var showsPlay: Bool { player.state == .idle || player.state == .finished }

    /// Whether what's playing (or paused, or starting) came from this page's script.
    private var isPlayingThisScript: Bool {
        switch player.state {
        case .playing, .paused, .preparing:
            // By name: it may have moved folders (Evergreen, say) since the page opened.
            if let url = player.currentSourceURL,
               url == sourceURL || (diskName != nil && MeditationLibrary.name(of: url) == diskName) { return true }
            return startedHere && player.currentSourceURL == nil
        case .idle, .finished:
            return false
        }
    }

    private func saveIfNeeded() {
        guard hasChanges, !archived else { return }
        let name = filename.trimmingCharacters(in: .whitespaces)
        // A new meditation needs a name first; wait until it has one.
        guard !name.isEmpty else { return }
        // Autosave runs mid-typing, so the name may match another meditation (two new ones on
        // the same day both start as the date). Never write over it: use the next free name.
        let target = freeName(for: name)
        // Renamed: the file moves to its new name where it is, then takes the new text. Its
        // eras, listening stats and store link know it by name, so they move along.
        if let diskName, diskName != target, let old = MeditationLibrary.shared.url(forName: diskName) {
            MeditationLibrary.shared.rename(old, to: target)
            player.listeningHistory.rename(diskName, to: target)
            MeditationStore.shared.renameLink(diskName, to: target)
        }
        onSave(target, content)
        diskName = target
        saved = (content, filename)
        isNew = false
    }

    /// `name`, or `name-2`, `name-3`… when another meditation, in any folder, already has it.
    private func freeName(for name: String) -> String {
        func taken(_ candidate: String) -> Bool {
            candidate != diskName && MeditationLibrary.shared.isNameTaken(candidate)
        }
        var candidate = name
        var n = 2
        while taken(candidate) {
            candidate = "\(name)-\(n)"
            n += 1
        }
        return candidate
    }

    /// Stops this script if it's what's playing; something else playing carries on.
    private func stopIfPlaying() {
        if isPlayingThisScript { player.stop() }
    }

    private func apply(_ fix: MeditationFix) {
        let ns = content as NSString
        // The script may have changed since the dialog opened; skip a fix that no longer fits.
        guard NSMaxRange(fix.range) <= ns.length else { return }
        content = ns.replacingCharacters(in: fix.range, with: fix.replacement)
    }
}


/// One pool under the script: a `~name` header with its item count (long-press it for options), then its
/// items, each edited in place and written straight back to the pool block.
private struct WellSection: View {
    let name: String
    /// The pool block as it is in the document.
    let poolText: String
    /// No line draws from this pool.
    let isUnused: Bool
    /// See `MeditationParser.canInlinePool`.
    let canInline: Bool
    /// The meditation's pools and remembered picks, for the item fields' `~…` menu.
    let references: (pools: [String], picks: [String])
    /// A well's name when it should get a new blank item, focused. Cleared once done.
    @Binding var focusRequest: String?
    /// Writes the items back, returning the block as written.
    let onWrite: ([MedPoolBlock.Item]) -> String
    let onFocusChange: (Bool) -> Void
    let onDelete: () -> Void
    let onInline: (String) -> Void
    /// Make Pool… on text selected in an item: the items with `~name` in place of the
    /// selection, the new pool's name, and the selected text for it.
    let onExtract: (_ items: [MedPoolBlock.Item], _ newPool: String, _ text: String) -> Void
    /// Tapping a `~name` reference in an item jumps to that well.
    let onOpenPool: (String) -> Void

    /// The items being edited, with their ids kept while typing; blank ones aren't written.
    @State private var items: [MedPoolBlock.Item] = []
    /// The block as this section last read or wrote it, so a change from elsewhere is picked up.
    @State private var known: String?
    @State private var focused: UUID?
    @State private var confirmingDelete = false
    @State private var confirmingInline = false
    @State private var extracting: (item: UUID, range: NSRange)?
    @State private var newPoolName = ""

    /// The item swiped left to show Delete behind it, and how far; one at a time.
    @State private var swiped: (id: UUID, offset: CGFloat)?
    /// Where the swiped item sat when the current swipe began.
    @State private var swipeStart: CGFloat?
    /// How far a swipe opens an item.
    private static let deleteWidth: CGFloat = 72
    /// The item being dragged to a new place, where the finger was when it was picked up, and
    /// how far its slot has moved since (by the heights of the rows it passed).
    @State private var dragging: (id: UUID, startY: CGFloat, y: CGFloat, shift: CGFloat)?
    @State private var rowHeights: [UUID: CGFloat] = [:]

    static func anchor(_ name: String) -> String { "well:\(name)" }

    /// The pool's one live item, when it has exactly one.
    private var onlyItem: String? {
        let live = items.filter { !$0.commented }
            .map { $0.text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return live.count == 1 ? live[0] : nil
    }

    /// Whether new lines start with a capital letter: when most of the pool's lines that start
    /// with a letter start with a capital one (sentences), and not when most don't (fragments
    /// like "your breath" spoken mid-sentence). A pool with none yet doesn't.
    private var capitalizes: Bool {
        var upper = 0, lower = 0
        for item in items where !item.commented {
            guard let first = item.text.trimmingCharacters(in: .whitespaces).first, first.isLetter else { continue }
            if first.isUppercase { upper += 1 } else { lower += 1 }
        }
        return upper > lower
    }

    private var liveCount: Int {
        items.filter { !$0.commented && !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }.count
    }

    var body: some View {
        card
            .accessibilityAction(named: "Delete Pool") { confirmingDelete = true }
        // Content inside lines up with the title and script (8 + 12 = 20). Room above for the
        // name on the top edge.
        .padding(.horizontal, 8)
        .padding(.top, 22)
        .onAppear {
            readIfChanged()
            takeFocusRequest()
        }
        .onChange(of: poolText) { readIfChanged() }
        .onChange(of: focusRequest) { takeFocusRequest() }
        .onChange(of: focused) { old, id in
            // A blank item goes once typing leaves it.
            if let old, old != id, let item = items.first(where: { $0.id == old }),
               item.text.trimmingCharacters(in: .whitespaces).isEmpty {
                items.removeAll { $0.id == old }
            }
            onFocusChange(id != nil)
        }
        .confirmationDialog("Delete ~\(name) and its \(liveCount) items?",
                            isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete Pool", role: .destructive, action: onDelete)
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Write “\(onlyItem ?? "")” in place of each ~\(name), and remove the pool?",
                            isPresented: $confirmingInline, titleVisibility: .visible) {
            Button("Replace with Text") {
                if let onlyItem { onInline(onlyItem) }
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
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(items) { item in
                swipeable(item.id)
                    .zIndex(dragging?.id == item.id ? 1 : 0)
            }
            Button {
                addItem(after: nil)
            } label: {
                Label("Item", systemImage: "plus")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 12)
            // Lines cut or copied elsewhere go in from here too, for a well with none to paste below.
            .contextMenu {
                Button { pasteLines(after: nil) } label: {
                    Label("Paste Lines", systemImage: "doc.on.clipboard")
                }
                .disabled(!UIPasteboard.general.hasStrings)
            }
        }
        .padding(.top, 14)
        .padding(.bottom, 4)
        // A faint card holds each well, so its items read as one group, with the same subtle
        // border as the script's repeat boxes.
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.secondary.opacity(0.06))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.secondary.opacity(0.22), lineWidth: 1))
                // Opaque under the tint, so Delete behind shows only where the card moved off.
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(uiColor: .systemBackground)))
        )
        // The pool's name sits on the card's top edge, like a repeat box's count on its
        // bottom edge.
        .overlay(alignment: .topLeading) {
            header
                .alignmentGuide(.top) { $0[VerticalAlignment.center] }
        }
    }

    /// An item row that swipes left, as in Mail: a live item for Comment Out, a commented-out
    /// one for Delete. A long swipe does it straight away. The card stays put: the pool itself
    /// is deleted from its name (see `headerRow`).
    private func swipeable(_ id: UUID) -> some View {
        let offset = swiped?.id == id ? swiped!.offset : 0
        let commented = items.first { $0.id == id }?.commented ?? false
        let lifted = dragging?.id == id
        return ZStack(alignment: .trailing) {
            if offset < 0 {
                Button {
                    swipeAction(id)
                } label: {
                    Image(systemName: commented ? "trash" : "number")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: max(0, -offset - 4))
                        .frame(maxHeight: .infinity)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(commented ? Color.red : Color.gray))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(commented ? "Delete Item" : "Comment Out")
                .padding(.trailing, 4)
                .padding(.vertical, 1)
            }
            row(id)
                // Opaque while moved, in the card's own colour, so Delete shows only beside it.
                .background {
                    if offset < 0 || lifted {
                        Rectangle().fill(Color.secondary.opacity(0.06))
                            .background(Color(uiColor: .systemBackground))
                    }
                }
                .offset(x: offset)
                // While it's open, a tap on the row closes it instead of editing.
                .overlay {
                    if offset < 0 {
                        Color.clear
                            .contentShape(Rectangle())
                            .offset(x: offset)
                            .onTapGesture { closeSwipe() }
                    }
                }
        }
        // Clipped only while open, so nothing of the row shows past the card's edge.
        .mask(Rectangle().padding(offset < 0 ? 0 : -40))
        .gesture(swipe(id))
        .accessibilityAction(named: commented ? "Delete Item" : "Comment Out") { swipeAction(id) }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { rowHeights[id] = $0 }
        // A dragged item rides under the finger, lifted a little.
        .scaleEffect(lifted ? 1.03 : 1)
        .shadow(color: .black.opacity(lifted ? 0.15 : 0), radius: 8, y: 3)
        .offset(y: lifted ? dragging!.y - dragging!.startY - dragging!.shift : 0)
    }

    /// A swiped item's action: comment out a live one, delete a commented-out one.
    private func swipeAction(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        guard !items[index].commented else { remove(id); return }
        withAnimation(.snappy) {
            swiped = nil
            items[index].commented = true
            items = Self.commentedLast(items)
        }
        write()
    }

    /// A long press picked up a live item: it follows the finger, trading places with each
    /// live item it passes halfway. Commented-out items stay at the end.
    private func reorder(_ id: UUID, _ state: UIGestureRecognizer.State, _ y: CGFloat) {
        switch state {
        case .began:
            closeSwipe()
            withAnimation(.snappy) { dragging = (id, y, y, 0) }
        case .changed:
            guard var drag = dragging, drag.id == id,
                  var index = items.firstIndex(where: { $0.id == id }) else { return }
            drag.y = y
            let liveCount = items.filter { !$0.commented }.count
            while true {
                let offset = drag.y - drag.startY - drag.shift
                if offset > 0, index + 1 < liveCount,
                   let height = rowHeights[items[index + 1].id], offset > height / 2 {
                    withAnimation(.snappy) { items.swapAt(index, index + 1) }
                    drag.shift += height
                    index += 1
                } else if offset < 0, index > 0,
                          let height = rowHeights[items[index - 1].id], -offset > height / 2 {
                    withAnimation(.snappy) { items.swapAt(index, index - 1) }
                    drag.shift -= height
                    index -= 1
                } else {
                    break
                }
            }
            dragging = drag
        default:
            guard dragging?.id == id else { return }
            withAnimation(.snappy) { dragging = nil }
            write()
        }
    }

    /// A sideways drag on an item. A UIKit pan that only begins sideways, so up-and-down
    /// drags that start on it still scroll the page. None on the item being edited: there a
    /// sideways drag is selecting text.
    private func swipe(_ id: UUID) -> LeftSwipeGesture {
        LeftSwipeGesture(allowsRight: true, canBegin: { focused != id && dragging == nil }) { dx in
            if swipeStart == nil {
                // Another item left open closes as this one opens.
                swipeStart = swiped?.id == id ? swiped!.offset : 0
                dismissKeyboard()
            }
            guard let start = swipeStart else { return }
            swiped = (id, min(0, start + dx))
        } onEnded: { dx in
            guard let start = swipeStart else { return }
            swipeStart = nil
            let end = start + dx * 1.3
            if end < -Self.deleteWidth * 3 {
                swipeAction(id)
                return
            }
            withAnimation(.snappy) {
                swiped = end < -Self.deleteWidth / 2 ? (id, -Self.deleteWidth) : nil
            }
        }
    }

    private func closeSwipe() {
        withAnimation(.snappy) { swiped = nil }
    }

    /// The name row. Its options are a long press on it, but not while one of the pool's items
    /// is being edited: there a long press is selecting text.
    @ViewBuilder
    private var header: some View {
        if focused == nil {
            headerRow.contextMenu { headerMenu }
        } else {
            headerRow
        }
    }

    private var headerRow: some View {
        HStack(spacing: 8) {
            Text("~\(name)")
            // The font and colour of references to it in the script, so they read as the same thing.
            .font(.body)
            .foregroundStyle(Color(uiColor: .systemPurple))
            .opacity(isUnused ? 0.45 : 1)
            if isUnused {
                Text("unused")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                // Nothing draws from it, so offer to clear it away. A pool in use is deleted
                // only from the long-press menu.
                Button {
                    confirmingDelete = true
                } label: {
                    Text("Delete")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.red)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 4)
        // The edge stops short of the name: a sliver of the page's colour over the border.
        .background { Color(uiColor: .systemBackground).frame(height: 3) }
        .frame(minHeight: 24)
        .padding(.leading, 8)
        // The pool's options are a long press on its name, not a visible button.
        .contentShape(Rectangle())
        .accessibilityHint(isUnused ? "Not used in the script" : "")
    }

    @ViewBuilder
    private var headerMenu: some View {
        if onlyItem != nil {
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
        // The menu's items appear as it opens: put the keyboard away then.
        .onAppear { dismissKeyboard() }
}

    private func row(_ id: UUID) -> some View {
        let item = binding(for: id)
        return HStack(alignment: .center, spacing: 8) {
            MedItemField(text: item.text, references: references,
                         dimmed: item.wrappedValue.commented, focused: focused == id,
                         onFocus: { focused = id },
                         onBlur: { if focused == id { focused = nil } },
                         onSubmit: { addItem(after: id) },
                         onExtract: { range in
                             newPoolName = ""
                             extracting = (id, range)
                         },
                         onOpenPool: onOpenPool,
                         onPasteLines: { lines, rest in
                             // Pasted lines past the first become items of their own, after this one.
                             var lines = lines
                             if !lines.isEmpty { lines[lines.count - 1] += rest }
                             insert(MedPoolBlock.itemsFromClipboard(lines.joined(separator: "\n")), after: id)
                         },
                         onReorder: item.wrappedValue.commented ? nil : { state, y in reorder(id, state, y) },
                         capitalizes: capitalizes)
                .overlay(alignment: .leading) {
                    if item.wrappedValue.text.isEmpty {
                        Text("New item").font(Font(medFont)).foregroundStyle(.tertiary).allowsHitTesting(false)
                    }
                }
            MedItemMarkerMenu(item: item, onDelete: { remove(id) },
                              onCut: {
                                  UIPasteboard.general.string = MedPoolBlock.clipboardText([item.wrappedValue])
                                  remove(id)
                              },
                              onPasteBelow: { pasteLines(after: id) })
        }
        .padding(.leading, 12)
        .padding(.trailing, 12)
        .padding(.vertical, 3)
    }

    private func binding(for id: UUID) -> Binding<MedPoolBlock.Item> {
        Binding(
            get: { items.first { $0.id == id } ?? MedPoolBlock.Item() },
            set: { item in
                guard let index = items.firstIndex(where: { $0.id == id }) else { return }
                let recommented = items[index].commented != item.commented
                items[index] = item
                // Commenting an item out (or back in) moves it to its side of the card.
                if recommented {
                    withAnimation(.snappy) { items = Self.commentedLast(items) }
                }
                write()
            })
    }

    /// Commented-out items after the live ones, each side in its own order.
    private static func commentedLast(_ items: [MedPoolBlock.Item]) -> [MedPoolBlock.Item] {
        items.filter { !$0.commented } + items.filter(\.commented)
    }

    private func write() {
        known = onWrite(items)
    }

    /// Takes up the block as it now is, unless it's what this section wrote.
    private func readIfChanged() {
        guard poolText != known else { return }
        known = poolText
        // Shown with commented-out items last; the file follows on the next write.
        items = Self.commentedLast(MedPoolBlock.find(named: name, in: poolText)?.items ?? [])
    }

    private func takeFocusRequest() {
        guard focusRequest == name else { return }
        focusRequest = nil
        addItem(after: nil)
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

    /// The clipboard's lines as items: after `id`, or at the end of the live items.
    private func pasteLines(after id: UUID?) {
        guard let text = UIPasteboard.general.string else { return }
        insert(MedPoolBlock.itemsFromClipboard(text), after: id)
    }

    private func insert(_ new: [MedPoolBlock.Item], after id: UUID?) {
        guard !new.isEmpty else { return }
        withAnimation(.snappy) {
            var index = items.firstIndex { !$0.commented } == nil ? 0 : items.lastIndex { !$0.commented }! + 1
            if let id, let at = items.firstIndex(where: { $0.id == id }) { index = at + 1 }
            items.insert(contentsOf: new, at: index)
            items = Self.commentedLast(items)
        }
        write()
    }

    private func remove(_ id: UUID) {
        if swiped?.id == id { swiped = nil }
        withAnimation(.snappy) { items.removeAll { $0.id == id } }
        if focused == id { focused = nil }
        write()
    }

    /// Takes the selected text out of its item into pool `newPoolName`, leaving `~name` behind.
    private func extract() {
        defer { extracting = nil }
        guard let extracting,
              let newName = MedTextEditor.Coordinator.poolName(from: newPoolName), newName != name,
              let index = items.firstIndex(where: { $0.id == extracting.item }) else { return }
        let ns = items[index].text as NSString
        guard NSMaxRange(extracting.range) <= ns.length else { return }
        let selected = ns.substring(with: extracting.range)
        var updated = items
        updated[index].text = ns.replacingCharacters(in: extracting.range, with: "~\(newName)")
        focused = nil
        onExtract(updated, newName, selected)
    }
}

/// A meditation in three parts: the title and tag lines, the pool definitions, and the
/// script. Written back as the title, then the pools, then the script, each after a blank line.
struct MedDocument: Equatable {
    /// The title and tag lines, without a final line break; empty when there's no title.
    var header: String
    /// Each pool definition, `~name` line and items, without a final line break.
    var pools: [String]
    /// Everything else, as written.
    var script: String

    init(_ content: String) {
        var rest = String(content.drop { $0 == "\n" })
        if let range = MedHeader.range(in: rest) {
            let ns = rest as NSString
            header = ns.substring(with: range).trimmingCharacters(in: .newlines)
            rest = ns.substring(from: NSMaxRange(range))
        } else {
            header = ""
        }
        let blocks = MedPoolBlock.blockRanges(in: rest)
        let restNS = rest as NSString
        pools = blocks.map { restNS.substring(with: $0.range) }
        // Take the pools out, last first so earlier ranges stay put, along with the line break
        // after each and a blank line that would be left doubled.
        let remaining = NSMutableString(string: rest)
        for block in blocks.reversed() {
            var range = block.range
            if NSMaxRange(range) < remaining.length { range.length += 1 }
            remaining.deleteCharacters(in: range)
            let at = range.location
            if at < remaining.length, remaining.character(at: at) == 10,
               at == 0 || remaining.character(at: at - 1) == 10 {
                remaining.deleteCharacters(in: NSRange(location: at, length: 1))
            }
        }
        script = String(String(remaining).drop { $0 == "\n" })
    }

    /// What comes before the script in the file.
    var prefix: String {
        let parts = [header, pools.joined(separator: "\n\n")].filter { !$0.isEmpty }
        return parts.isEmpty ? "" : parts.joined(separator: "\n\n") + "\n\n"
    }

    var joined: String { prefix + script }

    var poolNames: [String] {
        pools.compactMap(Self.name(of:))
    }

    func poolIndex(named name: String) -> Int? {
        pools.firstIndex { Self.name(of: $0) == name }
    }

    private static func name(of pool: String) -> String? {
        let first = pool.prefix { $0 != "\n" }.trimmingCharacters(in: .whitespaces)
        guard MeditationParser.isPoolDefinitionHeader(first) else { return nil }
        return first.dropFirst().trimmingCharacters(in: .whitespaces)
    }
}

/// Meditation filenames made from titles: `yyyy-MM-dd-the-title`.
enum MedFilename {
    /// The title in lowercase words joined by hyphens; "meditation" when it has none.
    static func slug(_ title: String) -> String {
        let slug = title
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: "-")
        return slug.isEmpty ? "meditation" : slug
    }

    /// `date-slug`, keeping the date `filename` starts with (the day it was made), else today.
    static func derived(from title: String, keepingDateOf filename: String) -> String {
        let date: String
        if let range = filename.range(of: #"^\d{4}-\d{2}-\d{2}"#, options: .regularExpression) {
            date = String(filename[range])
        } else {
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd"
            date = formatter.string(from: Date())
        }
        return "\(date)-\(slug(title))"
    }
}

/// Puts the keyboard away, from whichever field has it.
@MainActor
func dismissKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}

/// The title centered on the page, with an icon hanging just to the right of its text; a long
/// title takes the width the icon leaves.
private struct TitleWithTrailingIcon: Layout {
    var spacing: CGFloat = 4
    var minTitleWidth: CGFloat = 80

    private func widths(_ available: CGFloat, _ subviews: Subviews) -> (title: CGFloat, icon: CGSize) {
        let icon = subviews[1].sizeThatFits(.unspecified)
        let ideal = subviews[0].sizeThatFits(.unspecified).width
        let title = min(max(ideal, minTitleWidth), max(0, available - icon.width - spacing))
        return (title, icon)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        let width = proposal.width ?? 320
        let (title, icon) = widths(width, subviews)
        let titleHeight = subviews[0].sizeThatFits(ProposedViewSize(width: title, height: nil)).height
        return CGSize(width: width, height: max(titleHeight, icon.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let (title, icon) = widths(bounds.width, subviews)
        // The title's own middle on the page's middle, nudged left only if the icon wouldn't fit.
        var x = bounds.midX - title / 2
        x = min(x, bounds.maxX - icon.width - spacing - title)
        x = max(bounds.minX, x)
        subviews[0].place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading,
                          proposal: ProposedViewSize(width: title, height: nil))
        subviews[1].place(at: CGPoint(x: x + title + spacing, y: bounds.midY), anchor: .leading,
                          proposal: ProposedViewSize(icon))
    }
}

/// The editor's Play button and the now-playing bar morph into each other (see
/// `ContentView.expandFromButton` and `collapseIntoButton`). The editor says where its button
/// rests and that a play came from it; while a stand-in draws the button, the real one hides.
@MainActor @Observable final class PlayButtonMorph {
    static let shared = PlayButtonMorph()
    /// The button's frame on screen with the bar down, in global coordinates.
    @ObservationIgnored var restFrame: CGRect = .zero
    /// When the button was last pressed, so the bar coming up knows to grow out of it.
    @ObservationIgnored var requestedAt: Date?
    /// Editors on screen; a stop shrinks the bar into the button only while one is.
    @ObservationIgnored var editorsShown = 0
    /// A stand-in is drawing the button (a stop shrinking into it): the real one stays hidden.
    var held = false
}
