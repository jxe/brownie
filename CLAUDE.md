# Brownie - Meditation & Emotion App

## Overview
iOS app built with SwiftUI combining guided meditation playback with emotion tracking and journaling. Meditations are plain-text `.med` scripts (the language is in SYNTAX.md) parsed into timed steps (speech, pauses, countdowns, bells) and spoken with AVSpeechSynthesizer. The library lives in iCloud Drive or on the device; playback runs in the background.

This file says where things live and what isn't obvious from the code. How a screen looks belongs in the code's own comments, not here.

## Build & Run
- Open `MeditationApp.xcodeproj` in Xcode (Xcode 15+, iOS 17+, iPhone/iPad)
- Build: `xcodebuild -project MeditationApp.xcodeproj -scheme Brownie -destination 'platform=iOS Simulator,name=iPhone 18 Pro'`

## Adding or removing Swift files
`.swift` files are listed by hand in `MeditationApp.xcodeproj/project.pbxproj`, in four places:
1. **PBXBuildFile** — `{isa = PBXBuildFile; fileRef = ...}`
2. **PBXFileReference** — `{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = ...; sourceTree = "<group>"; }`
3. **PBXGroup children** — the file ref ID in the `MeditationApp` group
4. **PBXSourcesBuildPhase files** — the build file ID in the Sources phase

Build file IDs start `A1000012...`, file ref IDs `A2000012...`, incrementing the last hex digits. Widget files go in the widget target's own Sources phase. Removing a file means removing all four lines.

## Files

### Meditation
- **MeditationApp.swift** - App entry, `AppPalette`, and `ContentView`: the main `NavigationStack`, the left panel, the one now-playing bar, and the stand-ins that animate into it (`RowFlightView`, `ButtonMorphView`)
- **MeditationModels.swift** - Pool (weighted random picker), Gender, PronounResolver, MeditationStep, Meditation
- **MeditationParser.swift** - Script text → steps; `diagnose` for the editor's warnings and fixes; `title(in:)` for the title alone
- **MeditationPlayer.swift** - Playback (`MeditationPlayer.shared`, an `@EnvironmentObject`) and `ListeningHistory`: per-file listening in UserDefaults, by local day, plus the last 24 hours' intervals for that one stat
- **AudioRenderer.swift**, **StreamingPlayer.swift** - Renders steps to audio buffers and streams them; `BellRegistry`
- **MeditationListView.swift** - The main screen (`MeditationShelf.home`) and a past era's page (`.past`); `NowPlayingBar`
- **MeditationEditorView.swift** - The editor: title, script, then one "well" per pool. `MedDocument` splits a file into header, pools and script; `PlayButtonMorph`
- **ScriptRows.swift** - The script editor: one row per line (`ScriptRowsEditor`), each a `MedItemField`; multi-line repeats are boxes around their rows. `ScriptRows` holds the script as lines and repeat start/end markers, parses and writes the unchanged text format (two spaces of indent per repeat), and does indent/outdent
- **MedTextEditor.swift** - `MedItemField` (one line's field: chips, popovers, Return/backspace/paste hooks for script rows, the keyboard bar) and the old whole-script text view `MedTextView`, no longer used by the editor
- **MedQuickEdit.swift** - Tap targets, the value popover, `MedPoolBlock` (read and rewrite a pool block), `MedItemMarkerMenu`, `MedRepeatLayout`
- **EraIndex.swift** - Eras: unnamed stretches of time in `eras.json`
- **MeditationLibrary.swift** - The library's folders (see SYNTAX.md, "The library folder") and every move between them
- **FileManager+Meditations.swift** - Where the library is (on the device, Brownie's iCloud container, or a folder the user picked) and reading/writing files
- **iCloudMeditationWatcher.swift** - Reloads when iCloud brings changes
- **ArchivedMeditationsView.swift**, **SettingsView.swift** - Archive list; settings (voice, rate, palette, library folder, Export Journal)
- **SampleMeditations.swift** - Installs the store's featured meditations into an empty new library
- **MeditationStore.swift**, **MeditationStoreView.swift** - CloudKit public-database store (browse, download, share, update, report) and its sheets. File ↔ record links are in UserDefaults

### Emotion tracking
- **EmotionModels.swift** - `Emotion` (~45 of them, each with a chip colour), `JournalEntry`, `FeelingTodo`
- **EmotionStore.swift** - `@Observable`, shared through `.environment()`: the check-in session (UserDefaults), journal (Documents/emotion_journal.json) and to-dos (Documents/feeling_todos.json)
- **CheckInView.swift** - The Feelings page: tap to count a feeling; `ChipFlightAnimator.swift` flies chips
- **FeelingTodoView.swift** - The to-do experiment (see below)
- **ReflectionView.swift** - The old free-text reflection form, unused; kept in case the to-do experiment is undone
- **JournalView.swift** - The left panel's History, the leaderboard, past eras, past-entry details, `JournalExport`, and `TodosView`

### Widgets
- **BrownieWidget/** - Widget extension (`com.joeedelman.meditations.widget`): Quick Play and Today
- **WidgetShared.swift** - In both targets: App Group `group.com.joeedelman.meditations`, `WidgetSnapshot` (the app writes it, the widget reads it), `PlayMeditationIntent` (an `AudioPlaybackIntent`, so it runs in the app's process). `WidgetPlayHandler` is defined twice on purpose: for real in WidgetSync.swift, as a no-op in BrownieWidget.swift
- **WidgetSync.swift** - App only: builds the snapshot and reloads widgets on scene changes and play/stop

### Outside the app
- **cloudkit/schema.ckdb** - The store's schema; change it alongside any new store field. `tools/cloudkit.sh` imports it and features a starter
- **web/** - med.nxhx.org on Vercel: `/m/<id>` link pages, `/m/<id>.med` raw scripts, apple-app-site-association
- **tools/library-test** - Tries the library's moves on a copy of a folder. **tools/vscode-med** - Syntax highlighting for `.med`

## How things work

### Library and eras
- A script's filename (no extension) is its key for listening history, store links and journal marks. Files are named `yyyy-MM-dd-title-slug` (`MedFilename`) and follow title edits while the name still matches the title and there's no store link. A rename (`MeditationLibrary.rename`) carries eras, listening and store link along; a clash becomes `name-2`
- Folders say where a script shows: the latest era it belongs to (folder named by the era's start date), `Evergreen/`, `Archive/`, `Older/`. There's no index file: the filename's date is the era it was made in, and `eras.json`'s `kept` lists only eras beyond that and its folder's (`EraIndex.eras(of:)`). `sync()` files scripts left at the top into the current era
- A library starts with no eras: one Meditations section, everything counts as Evergreen, no Evergreen toggles. Start Eras (History) moves everything into `Evergreen/` and starts the first; later eras start from the + menu. On the day a new era starts, last era's leftovers show on the main screen with Bring Along
- The UI calls Evergreen "All time hits"; the code and folder keep the old name
- Tags are gone. Old `#tags` in a header are ignored, dropped when the title is edited, and never shared to the store

### Main screen
- Sections: Feelings header, New & updated (in rotation: the latest stretch of edits, back to the first 5-day gap with no edits, sets a window; what was edited in it or played since it began, by last edit; they leave their usual section), this era (by recent listening: a day's plays count half as much every 14 days), Evergreen (by all-time listening). Rarely played ones (under 10 minutes, over 4 days old, made since `ListeningHistory.countedSince`) fold behind a row
- Navigation: no tab bar. The left panel (History) is a second `NavigationStack` behind the main one; its pages open on the main stack through `openFromPanel`. The panel's drag offset lives in `PanelDrag`, read only by the `PanelSlide` modifier, so following a finger doesn't re-render `ContentView`. Edge pan and close pan are UIKit recognizers (`PanelEdgePan`, `PanelClosePan`)
- The now-playing bar is laid over the main stack once, not in any page. Its height is every page's bottom safe area through `NavigationBottomInset` (the navigation controller's `additionalSafeAreaInsets`, animated with a display link because SwiftUI's `safeAreaPadding` doesn't reach pushed pages and UIKit insets don't animate). Pages with their own bottom controls use `safeAreaInset` and `nowPlayingBarShown`
- Playing from the main screen flies a stand-in of the row into the bar; the editor's Play button morphs into it and back. The real bar only appears once the stand-in lands. A flight only starts while the main screen is in front (`setHomePagePushed`)
- A tap on the bar opens the playing meditation's editor (`openNowPlaying` → `EditorRequest.shared.url`)

### Editor
- The file is written back as title, pools, script, but only once something in it is edited. Opening it doesn't rewrite it
- Pools are edited only in wells. A pool typed by hand into the script moves into the wells when its name is tapped, and on the next open
- Opening the editor of what's playing leaves it playing; opening another meditation's editor stops playback. An edit stops only this script. Play saves first. Autosave about a second after typing stops, and on leaving
- Lines with two or more repeats are written out in brackets, and trailing blank lines left off, when the editor opens (not saved until an edit)
- Script editing: Return splits a line, backspace at its start joins it up (or steps it out of its repeat), pasted lines become rows. The keyboard bar's indent pulls a line into the repeat above (or makes a ×2 repeat with the line above), outdent takes it out (splitting the repeat if it's in the middle). A line's own `×N` stays in its text, drawn as a count (no chip, a wider gap before it); tap it to change or remove it. A break (`‖25″`) that ends a repeat's last line is the rest between rounds: it's drawn on the box's bottom edge beside the count (a line that was only the break isn't shown), tappable for its popover; in the file it stays where it was

### Feelings
- The to-do experiment (`FeelingTodo`, since commit 4ba2b55) may still be reverted. It persists in its own file so the journal is untouched either way. A to-do belongs to one feeling in one check-in session (`sessionStartedAt`, `sessionFeelings`)
- Colours: `BackgroundColor` for the main screen and what's pushed from it; the warmer `PanelBackgroundColor` for the panel's pages
