# Lectern, simplified

You add files and tell Lectern things. It updates itself, says what to do next and learns from your corrections. "What Lectern knows", one flat list of notes per module, replaces the module instructions and goes with **every** AI action.

Follow the Lectern design system: https://claude.ai/artifact/Qy1QgQHqu5tUtF2ZxWPBsX; map colours, radii and type to Theme.swift tokens.

This is the whole design. Where to look:
- `index.html`: the clickable version. Click through the black bar on top (the bar is not part of the app). `src/` holds its CSS and script.
- `boards/`: one HTML page per screen, with the exact CSS in `lectern-simple.css`. Animations run. `Elements*` are the UI elements, `Anim*` the animations one by one, large.
- `screens/`: a picture of every board, same names.

`HowItWorks` and `HowItLearns` explain the model and are not app screens. The prefilled text and all module data are samples. Typing your own text shows an error locally, because it needs Claude.

**The screens follow the app on `dev` (f7c00e5); the branch includes `dev` up to 990872f.** Whatever is not named below stays exactly as it is in the code; if a drawing and the app differ in a small detail, the app wins. Changed on purpose:
- Module page: next step, What Lectern knows, one **Add files** button and an **Ask AI** button. Practice material is now **Other files**, in the same box as `PracticeMaterialBox` (dashed when empty), with a type menu per file.
- Coverage shows why the AI skipped a slide right away, instead of behind "Why skipped?" (only in `index.html`: Make cards, then Coverage).
- Gone: module instructions, Generate topic map, Apply for map changes, Clicked, learning points.

## Build on the module sidebar that is already on `dev`
`TopicAskPanel` with `overview: true`, `ModuleLookup` and `ModuleProposal` exist since ba3d740. Extend them, don't build a second sidebar. What changes:
- **Ask AI** moves from the Lectures heading into the header, beside Module settings (`ModulePage`). Compact mode stays. The empty chat says "Tell or ask anything" and the message box "Tell or ask anything · @ adds files and sources".
- Telling Lectern something goes in as a note at once, with Undo, never through an **Apply** card. So `instructions` leaves `propose_module_change` and `get_module_settings`, and the sidebar gets a tool that adds, changes and removes notes.
- Name, exam date, picture, study settings and lecture changes keep their card with **Apply**, as built.
- **Working steps** while it answers a question come from their own handoff, branch `design/module-sidebar-animations`: small lines such as "Searching your sources". The large reading block here is only for added files, "Noting this down" only for notes. They never show together. Where that handoff shows "Reading your module overview" for `get_module_settings`, keep it. Notes are sent with every question, so reading them is not a step.

## How it learns (`HowItLearns`, `CorrectOnce` to `CorrectAll`)
Notes come from three places, and all land in the same list with their source:
1. **You say it** in any Ask AI sidebar, write it with **Add a note**, or let Claude pass it on through MCP.
2. **Files you add**, such as how an old exam is built.
3. **Cards you correct with the AI.** After the card is changed, a background step asks: is this wish about all cards, or only this one? Worded for all cards: noted at once. Only this card: remember the wish without showing it. The same wish on a second, different card: noted, with both cards as evidence. A wrong fact: never noted.

Every AI action reads the whole list. Three weeks before the exam, the sidebar on that page says once what is good to tell now (`ThreeWeeks`).

## Build in four parts: one branch, at least one commit per part, one draft PR to `dev`
1. **Notes.** Store notes per module (text, source, evidence, removed). Move existing module instructions, see **Moving the module instructions**. Send all notes, plus the card rules, with every AI action: making cards, card edits in lecture chat, Review and Study, answers, topic map, practice writing and grading. Today the lecture, Review and Study chats get no module instructions, the module sidebar only looks them up with a tool, and `LectureChatRunner` marks card rules "only for new cards". Build the notes page and telling it things in the sidebar.
2. **One way in for files.** One **Add files** button and drop target. The AI picks Lecture, Old exam, Exercises or Background. The module page shows Lectures and Other files, and the next step with its reason. The topic map starts with the first lecture and updates without Apply.
3. **Learning from corrections.** Remove Clicked, learning points and their card suggestions. Use the same background step to look for lasting wishes. Keep the summary of long chats in `ChatDistillation.swift`.
4. **After practice and MCP.** Recap with "Comes back", the 3 weeks before the exam, and the MCP tools `get_module_notes` and `add_module_notes`.

Store everything in one schema upgrade and back up the library first. Hide existing learning points, don't delete them.

## Screens (`boards/*.html` and `screens/*.png`, some also `*Dark`)
- Module page: `ModuleNew`, `ModulePage`, `ModuleTold`, `ExamAdded` (one receipt, one question because two sources disagree), `ExamOther` (typing an own answer), `ExamAnswered`, `ExamUndone`, `SummaryAdded`, `TypeMenu`, `TypeChanged`.
- Reading a file, step by step: `FileReading`, `FileTopics`, `FileNotes`; a lecture: `LectureReading`, `LectureTopics`, `LectureRead`.
- Moving the module instructions: `MoveStart`, `MoveRunning`, `MoveFailed` (only as a still), then the hints `MoveTip1`, `MoveTip2`, `MoveTip3`.
- What Lectern knows: `FirstTime` (a line only gets a tick when the message covers it, clicking it does nothing), `Noting`, `Noted`, `AddNoteEmpty`, `AddNote`, `NoteChanged`, `Evidence`, `FilledByClaude` (through MCP, one Undo for all), `ThreeWeeks`, `ThreeWeeksTold`.
- Making cards: `CardsMade` (says what it skipped and why), `CardsTold`.
- Correcting cards: `CorrectOnce`, `CorrectTwice`, `NoteUndone`, `CorrectFact`, `CorrectAll`.
- After practice: `AfterPractice`, `AfterPracticeSkipped` ("Skip it" can be undone).

## Rules
- Lectern **never** asks what it should know before it starts, also with no notes at all.
- Notes go in directly. One upload or message gives one receipt with one Undo. A removed or undone note never comes back by itself.
- Lectern never overwrites what the student said. If a source contradicts it, the sidebar asks (see "The AI asks a question").
- A correction always changes the card first. It becomes a note at once if it is worded for every card, or when the same wish comes on a second, different card. Wrong facts and single-card wishes never do. `RULES2` in `src/app.js` is a starting point for the prompt.
- **Add a note** opens an empty note with the cursor in it at the bottom of the list, right above the button. Return finishes it. Notes you write there stay below the others, which are newest first. Only one empty note at a time, and it disappears if left empty.
- **Adding any file** keeps you on the module page and opens Ask AI with the reading block. Until step 1 is done Lectern doesn't know what the file is, so every file starts with the same three steps, and its row loads in **Other files**. If step 1 says it is a lecture, the row moves up to the lectures and keeps loading there. An exam never shows up in the lectures.
  1. "Reading 8 pages". The page count comes from the PDF, without AI. Result: type and content, such as "Old exam with 6 questions".
  2. "Comparing with your topics", only if a topic map exists. Result: "6 of 10 topics came up".
  3. "Checking what Lectern knows". Result: "2 new notes" or "Nothing new".
  A step gets its tick and result only when its AI answer is there, never by a timer. Before that, show nothing the app can't know. If two steps share one AI call, make them one step.
- **A lecture** never opens by itself when a topic map exists; the receipt has **Open lecture**. Without a topic map it opens as soon as step 1 says it is a lecture, and the map starts in the background. Changing a file's type to Lecture also reads it again.
- **One block for everything that gets noted**, whoever caused it: title "Noted", each note with its source below, one Undo. After a file the same note rows sit in the file's receipt. More than 6 notes: show 4 and "and 5 more".
- The notes list uses the full width of the page.
- Undoing an upload also removes its open question.
- Existing cards never change because of a new note. Cards edited by hand don't create notes.
- Only lectures create topics. Background files make topic explanations clearer and may add exam tips, but never go into making cards.
- A missed task caused by a forgotten fact brings back the matching card. Otherwise a new task comes next time.
- No AI text fields outside the Ask AI sidebar. Predefined work gets an animated block, a normal answer is text.
- Corrections in Practice ("not like my exam") come later, not in this build.

## Moving the module instructions
- Only the instructions text moves. Name, planned lectures, exam date, picture, Study and Export stay in Module settings. Where the instructions field was: "Module instructions are now in What Lectern knows" and an **Open** button.
- The modal opens the first time you open a module that has instructions. Modules without instructions, and archived ones, don't get it. It has no close button, and Escape or a click beside it does nothing (`interactiveDismissDisabled`).
- **Start** makes one AI call that splits the text into notes, source "Module instructions". Keep the wording, never drop or add anything. Then What Lectern knows opens with Ask AI beside it.
- Save the notes and mark the module as moved in one transaction. If the app quits or the call fails before that, the modal comes back. **Move as one note** needs no AI, so nobody gets locked out of a module without Claude.
- Until a module is moved, every AI action keeps using its old text, for example when a lecture is opened from the Overview. Keep a copy of the old text in the database, but don't show it.
- The three hints come once in total, not per module. There is no Undo here; single notes can be changed or removed.
- MCP: `instructions` in the module settings tools is read-only until the module is moved, then empty, with a pointer to `get_module_notes`.

## The AI asks a question
One prompt for every Ask AI sidebar (module, topic map, lecture, Review, Study). More states: https://claude.ai/artifact/88DxAkpjUzMd5DT3aVx4SG. `question()` in `src/app.js`, `.qst` in `src/real.css`.
- **Tool** `ask_question`: `question`, `options` (2 to 4, each `label` and optional `detail`). One question at a time. The app adds **Other**, the AI never sends it. Add it next to the tools in `ChatSourceToolContract.swift` and, for the module and topic map sidebars, to `MapLookup.scopedTools`; for Claude, Codex and the API provider. Calling it ends the AI's turn and the answer is the next message in the same chat, so no process waits and an open question survives closing the app.
- **When:** only if two readings lead to different results, or a source contradicts a note. Never to collect information before starting.
- **While it's open** it takes the place of the message box, so nothing else can be typed. A draft in the box is kept and comes back.
- **One click answers.** Keys 1 to 5 also work when the question has the focus; it takes the focus only if the message box had it. In Review and Study the numbers keep rating the card.
- **Other** turns into a text field in the same place. Return sends, Shift-Return makes a new line, Esc goes back. The other options stay clickable.
- **Skip:** the AI goes on with its best guess and says which. If a source contradicted a note, the note stays.
- **Afterwards** the question is normal AI text in the chat and the answer a normal message.

## Animations (`src/shared.css`, `src/real.css`; each alone in `boards/Anim*.html`)
- Reading block, 2.4 s per loop, changes with the step: upright pages `.art3.ab` (`wr`), landscape pages `.art3.sd` (`wr`, `sdn`), topics `.art3.tps` (`scn`, `hit`, 0.4 s apart), notes `.art3.nts` (`scn`, `nw`). `Noting this down` uses the upright one.
- `Writing your cards`: the app's `GenerationAnimation`, 3.2 s. Thinking: the app's `DrawingLogoMark`, 2.2 s. Reuse both, don't rebuild them.
- New notes land in the list: `.nt.land`, `land`, 0.3 s ease-out, starts at 0.7 s, 0.26 s between notes.
- Moving the instructions: `.mva.go` in `src/move.css`, 3.6 s, repeats, 0.55 s between lines (`mvo` leaves the page, `mvi` and `mvu` write the note).
- The AI asks: `.qst[data-fresh]`, `qup`, slides up 16 px and fades in, 0.28 s. In SwiftUI use the `.snappy(duration: 0.28)` the composer already uses; opacity only with Reduce Motion.
- The three hints after the move: `.tip` in `src/move.css`, `land`, 0.3 s ease-out.
- Something gets noted: `.rcp[data-fresh]`, `land`, 0.3 s ease-out.
- Reading bar: `.track i`, `sl`, 1.3 s, back and forth. Ticks: background 0.15 s.
- Reduce Motion: none, show the end state.

## Not drawn, ask Kai before deciding differently
- A lecture that was guessed wrong can change its type only while it has no cards.
- Adding several files at once gives one receipt for all of them.

## SwiftUI views and code touched
`Library/ModuleView.swift`, `Library/PracticeMaterialBox.swift`, `Library/ModuleSettingsSheet.swift`, `Library/TopicController.swift`, `Library/TopicAskPanel.swift`, `Library/TopicMapScreen.swift`, `Lecture/AskPanel.swift`, `Lecture/ChatMessageView.swift`, `Lecture/LearningPointDrawer.swift`, `Lecture/LectureChatModel.swift`, `Review/ReviewView.swift`, `Practice/PracticeSummary.swift`, `Settings/SettingsView.swift`. Core: `AI/PromptBuilder.swift`, `AI/LectureChatRunner.swift`, `AI/ChatDistillation.swift`, `AI/TopicMapRunner.swift`, `AI/ModuleLookup.swift`, `AI/MapLookup.swift`, `AI/PracticeVariantRunner.swift`, `AI/PracticeGrading.swift`, `Domain/ModuleWorkspace.swift` (`PracticeFile.Kind`), `Persistence/LibraryMCPModuleSettings.swift`, and `LecternTool/LibraryMCPServer.swift`.
