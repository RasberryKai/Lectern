# Module page, module settings and topic map

A module gets its own look (colour, icon, picture), a place for old exams and tutorials, and a topic map: a list of everything the student needs to be able to do, built from the lectures. Solve cards go. Practice comes later and will build on the topic map.

Follow the Lectern design system: https://claude.ai/artifact/Qy1QgQHqu5tUtF2ZxWPBsX; map colours, radii and type to Theme.swift tokens.

Open `boards/*.html` in a browser (static). `screens/*.png` are the same boards as stills. Lectures and topics are real; exams, tutorials, counts and the exam date are sample data.

## Build order: one draft PR to `dev` per step, stop after each one
1. **Remove solve cards** from Generate / Make cards, Review, Study, both study settings, exports, counts and AI prompts. Existing solve cards are hidden everywhere, never deleted. Keep the answer-field code (`SolveCard`, `SolveChecker`, `SolveExerciseView`, `SolveOptionPicker`, `SolveOrderingView`) for Practice.
2. **Practice material**: store files per module, the box on the module page, type detection. The Topic map line stays out until step 3.
3. **Topic map**: `TOPIC-MAP-RULES.md` is the spec. First Generate and the screen, then **stop so Kai can judge the topics** on Financial Accounting. After that: updates on upload, then changes through Ask AI.
4. **Module look**: palette, pictures, module page header, wider module settings. Independent of 1 to 3, can run in parallel.

## Boards
- `Module-1-no-lectures`: new module, no button for the topic map yet.
- `Module-2-generate`: lectures exist, no map. **Generate topic map** is the only green button.
- `Module-3-generating`: progress per lecture, **Stop** brings back the Generate button.
- `Module-4-ready` (+ `-dark`): one line and **Open topic map**. Topics are never listed on this page.
- `Practice-material`: drop a file, reading, row menu (Exam / Exercises / Remove).
- `TopicMap-exam-added` (+ `-dark`): Focus next, info box with Undo and Got it, open part, Ask AI after a change.
- `TopicMap-no-exam`: no Focus next, topics in lecture order.
- `TopicMap-not-in-lectures`: exam questions that no lecture covers.
- `Settings-general` (+ `-dark`), `Settings-study`, `Settings-export`: card 1040 wide instead of 560.

## Behaviour
- The topic map screen opens only when a map exists, so it has no empty or loading state.
- **Import PDFs** is removed. Lectures are added by dropping PDFs on the list or with **Choose files** in its last row. **Module settings** is the only button on the picture.
- Practice material: no form. The AI picks **Exam** or **Exercises**, the row menu changes it. Changing the type or removing a file updates the map.
- The type matters because only an Exam marks parts as asked and ranks Focus next.
- General is a draft with Save / Cancel, and the header on top previews name, exam date, colour, icon and picture live. Study keeps saving by itself.
- New modules get colour, icon and picture from their name (`defaults_from_name` in `art/palette.json`). Existing modules get them on upgrade.
- Row buttons in the lecture list are all secondary: one green button per page.
- Steps 2 to 4 store new data. Back up the library before any schema change, as the schema 4 upgrade does.

## Animations
Only two, both 0.15 s ease-out: the progress fill (`.lec-progress__fill`, width) and the part chevron (`.gpart svg`, 0 to 90°). Reduce Motion: none.

## Decisions (Kai, Dec 21 and 22)
- Map changes apply directly, with Undo. No Apply buttons.
- Only lectures create topics and parts. Practice material never does.
- No progress squares until Practice exists.
- No topics on the module page.
- Module colour only marks the module. Buttons and status colours never change.

## Art (`art/`)
- `palette.json`: 8 module colours with light and dark values, 12 icon paths, name defaults. Add the palette to `Design/` first (AGENTS.md), so the design system needs a re-sync.
- `scene-*.svg` (12, one per icon) and `object-*.svg` (6), light and dark, all in teal. Recolour by role: replace the teal ink / mid / light / ground / paper values with those of the module colour.
- Dark: scenes use the dark values. Objects keep their light ink / mid / light / paper and only the ground changes.
- Objects carry the module's icon. `ModuleArt.source.html` holds the code that draws them (`build`, `glyphOn`). It is a source file and does not open on its own.

## SwiftUI views touched
`Library/ModuleView.swift` (header, topic map line, practice material, list footer), `Library/ModuleSettingsSheet.swift`, `Library/LibraryWindow.swift` (sidebar tiles, module creation, topic map route), `Settings/StudySettingsView.swift`, `Lecture/AskPanel.swift` (pane on the topic map), `Design/Theme.swift`, `LecternCore/AI/ChatSourceToolContract.swift` (Read map, Change map, practice material as a source), `LecternCore/AI/JobRunner.swift`, `LecternCore/Persistence/LibrarySQLite.swift` + `LibraryStore.swift`. Step 1 also: `Review/SolveVariationsView.swift`, `Lecture/ChatSolveCardPreview.swift`, `Resources/rules-v2-solve.md`, `LibraryMCPReader.swift`. `AskPanel` and Review just changed with chat card creation, so check open PRs before step 1.

`css/lectern-pm.css` = module page and settings, `css/lectern-map.css` = topic map, `css/lectern-ds.css` = design system components, `css/tokens.json` + `lectern-tokens.css` = tokens. Board-only styles sit in each board's `<style>`.
