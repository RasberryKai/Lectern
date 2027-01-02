# Batch uploads

Import many PDFs at once, by drop, button or folder. Files are saved first and read one after the other. The import can be paused, survives quitting, and ends with one topic update and one receipt. The module stays usable the whole time.

Based on the PRD "Resumable batch imports" (Kai hands it over with this) and dev ab668c2. The PRD still holds for storage, crash recovery, idempotency and acceptance. **Where the two differ, this file wins.**

Follow the Lectern design system: https://claude.ai/artifact/Qy1QgQHqu5tUtF2ZxWPBsX; map colours, radii and type to Theme.swift tokens.

## Boards (`boards/`, open them in a browser)

Every state also exists as `…Light`. `src/batch.css` holds only the CSS of this feature; `boards/batch.js` is the behaviour.

- **`Play`**: clickable, start here. The black bar at the bottom is not part of the app.
- `Build`: the rules below, as a board.
- Adding: `DragLectures`, `DragOther`, `Folder` (sheet for a folder with folders in it), `LeftOut`.
- Reading: `First`, `Middle` (a waiting file can be taken out), `Both` (lectures and other files), `Many` (30 files), `Closed` (Ask AI closed), `Chat` (list folded away), `One` (one file, three steps).
- End: `Notes`, `Topics`, `Receipt`, `Question` (an exam contradicts a note), `ClosedDone`.
- Stopped: `Paused`, `ClosedPaused`, `Removed`, `Limit`, `Offline`, `Failed` (one file).
- `Waits`: another module is read first.
- `Claude`, `ClaudeDone`: **later, don't build the MCP tools now.** Only keep the queue independent of the UI.

## Decisions by Kai

- The block lists all files of the import and shows which one is read and which is next.
- Uploads by hand and from Claude look the same: same block, same place, same animation.
- Paused uses the same full width as reading. The progress bar never jumps back.
- What Lectern knows is visible in the import, not only the topics.

## Behaviour

**Adding**
- Check before queueing: not a PDF, password, unreadable, already in the module. These files are left out at once with the reason, get no row, no number and no AI call. "2 files left out" stays below the list until dismissed and is also in the receipt.
- Copy all other files into the library right away, then show their rows. Lectures can be opened while they wait, also for making cards.
- Order by name, 2 before 10 (`PDFMerge.naturalOrder`), not by selection. Lectures take the first free numbers; the plan grows if needed. A drop on an empty numbered row starts at that number. Taking a file out doesn't renumber the others.
- A folder without subfolders is added directly. With subfolders, the sheet asks for each one: Lectures, Other files or Leave out, guessed from the folder name.
- "Add files" above Lectures becomes "Add lectures". "Add files" above Other files is new.
- A drop next to both lists still lets Lectern decide (`.automatic`). Such a file waits above the lists and gets its place and number once it's sorted.
- Files added during an import join it. If the topic update has started, they are read first, then it goes on.

**Reading**
- One file at a time in the whole app. A second module waits; "Read these first" puts it in front after the current file.
- The queue must not set `working`. Ask AI, Start, file types, new drops and navigation stay available. An open question doesn't refuse an import.
- Check each file against What Lectern knows and save its notes together with the file, so they count at once and survive quitting. Such a file shows "1 note".
- After the last file: write the short text of What Lectern knows once (hold `KnowledgeWriter` back until then, skip it without new notes), then update the topics once. No topic update if no file was read or the map was deleted. The old map stays until the new one is there.
- The topic update shows "Lecture 4 of 9" and can be paused. `workspace.cache` already keeps each reading.
- Then the receipt, then the conflicts, one question after the other. Today only the first is kept.

**The block**
- Starting an import opens Ask AI with the block. If Ask AI is closed, the same block is on the page above both lists, full width, files in three columns. It doesn't open again by itself. In another module or a lecture nothing opens; the library sidebar shows "4 / 9", then "Notes", then "Topics".
- The list keeps the file being read in view and scrolls inside the block. "Hide files" folds it; so does sending a message.
- One bar for files, notes and topics together. Weights: a file 1, the notes 0.4, each lecture of the topic update 0.4, sorting the topics 0.4. Within a file it moves smoothly and finishes that part when the file is read. It never goes back: if files join, it waits. The row of the file being read has its own bar (`ProgressBar`, AI tone).
- Update the block in place. `FileReadingBlock` has an `.id` with the file name, which restarts the animation with every file. Remove it.
- Finished while Ask AI was closed: one line on the page with "Show", which opens Ask AI.

**Pause, remove, quit**
- Pause is immediate. The file being read starts again at its unfinished step.
- Only when paused: "Remove the other 5". It deletes what hasn't been read, except lectures that already have cards, notes or ticked slides. Notes and topics still update for the files that were read.
- A bad file fails alone: "Not read" with "Try again" in its row. The lecture still opens.
- An AI problem (limit, offline, signed out) pauses the whole import, marks nothing as failed and goes on by itself. Show a time only if the provider gives one.
- Quitting asks nothing. After reopening the import goes on, unless it was paused.
- Archiving the module pauses it until it's unarchived.
- Undo in the receipt takes back the whole import. With more than one file it asks first.

## Animations

With Reduce Motion, all of them stand still.

| What | Selector, keyframes | Timing |
| --- | --- | --- |
| Reading a lecture, a file, the notes, the topics | `.art3.sd`, `.ab`, `.nts`, `.tps` | as built in `ModuleReadingArtwork` (2.4 s loops), change only with the kind, not with the file |
| Paused | `.still .art3` | stands still at 55% opacity, bar turns grey |
| Progress bars | `.pr3 i`, `width` | 0.2 s linear |
| List follows the file being read | `draw()` in `batch.js` | the system's smooth scroll, file in the middle |
| Question comes up | `.qst`, `qup` | as built in `ChatQuestionSlot` |

## Code

- `Library/ModuleFileActions.swift`: `UploadBatch` and `readFiles` become a view of the saved queue. `FileReadingBlock` and `FileReadingReceipt` change.
- `Library/ModuleReadingArtwork.swift`: `ModuleWorkingBlock` gets the file list and the footer with buttons.
- `Library/ModuleView.swift`, `Library/PracticeMaterialBox.swift`: rows, drop areas, "left out", the block on the page. `Library/TopicAskPanel.swift`: the block in Ask AI. The library sidebar: the count.
- `LecternCore/AI/ModuleFileReading.swift`: split saving, reading and the end of the import. `finishUpload` saves all notes at the end today.
- The folder sheet takes its look from `ImportPDFsSheet` and uses `SegmentedControl`.
- Test besides the PRD's list: name order, joining during the topic update, notes after quitting halfway, limit and offline, "Remove the other" with a lecture that has cards, two modules, and that the bar never goes back.
