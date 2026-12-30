# Simple Lectern board comparison

This checklist covers all 70 [Simple Lectern boards](https://github.com/RasberryKai/Lectern/blob/4606bebd89e9f2cc937c2448a089770dbe4af4c6/Docs/design/simple-lectern/BOARDS.md), the four [module sidebar boards](https://github.com/RasberryKai/Lectern/tree/4606bebd89e9f2cc937c2448a089770dbe4af4c6/Docs/design/module-sidebar-animations/boards) and four checkpoints from the interactive index. HowItWorks and HowItLearns explain the design model and have no app screen.

The implementation starts at `dev` commit `2020f3c`. It reuses the existing composer, atomic reordering, sidebar activity animations, header fix and question prompt. The upload conflict extends the question rules and keeps the same question UI.

Status refers to the portion covered by the evidence column. Offscreen cases use synthetic libraries and rendered production SwiftUI views. Native-only interactions and full motion cycles are tracked separately from stills. Design samples provide reference content.

The final offscreen checks used `b7ce855`. Later commits only affect documentation and tests. A signed, clean QA bundle at `12f51cf` built and launched twice under a leased slot, but Computer Use reported `cgWindowNotFound` each time. The synthetic app was closed and the lease released. The native file picker, keyboard input, focus, modal dismissal, open menu and navigation remain unverified. Offscreen view capture excludes the separate macOS menu window. No live AI service or personal library was used.

[ModuleReadingArtwork.swift](../Sources/LecternApp/Library/ModuleReadingArtwork.swift) defines the 2.4 s reading loop, 3.6 s instruction transfer, 0.55 s line stagger and 1.3 s progress sweep. [ModuleNotesView.swift](../Sources/LecternApp/Library/ModuleNotesView.swift) sets a 0.7 s initial delay, 0.26 s stagger, 0.3 s entrance and 0.15 s tick. Rendered frames and source checks do not establish frame-by-frame parity.

| Board | Expected state | Light app | Dark app | Differences and evidence |
| --- | --- | --- | --- | --- |
| HowItWorks | How it works | reference only | reference only | |
| HowItLearns | How it learns | reference only | reference only | |
| ModuleNew | New module, nothing noted yet | Offscreen | Offscreen | Empty notes/Other files and Add files entry render. Existing library shell and exact exam sample data excluded from the fixture. |
| ModulePage | Module page | Offscreen | Offscreen | Latest wide layout has side-by-side hero links and the normal four imported lecture rows. Fixture study progress and next lecture differ from the board. The app's Other files pane is narrower. |
| ModuleTold | Ask AI open, after you told it something | Offscreen | Offscreen | Module chat renders one Noted receipt and one Undo. Fixture reply and sample note counts differ. |
| FileReading | You add a file — Lectern doesn’t know yet what it is | Offscreen | Offscreen | Upright artwork with active page-count stage. The host used a synthetic operation state so stop input and the row location were unverified in the native app. |
| FileTopics | It turned out to be an old exam — comparing topics | Offscreen | Offscreen | Classification result, comparing artwork and second-step state match. Earlier transcript messages in the fixture remain in the app. |
| FileNotes | Then at what it knows | Offscreen | Offscreen | Completed classification and topic results, and checking notes artwork render. |
| ExamAdded | Old exam read — one receipt, one question where the message box was | Offscreen | Offscreen | Latest layout renders the titled Topics, Practice, and Noted sections, one Undo, See all notes, and the reused question. Receipt order follows existing transcript here. |
| ExamOther | Question — you pick Other and type | Offscreen component | Offscreen component | Reused prompt with focused Other editor renders. Whole upload/receipt flow with typed Other was unverified in the native app. |
| ExamAnswered | Question answered, the message box is back | Offscreen | Offscreen | The app restores its composer after a scripted answer. Board answers Yes, fixture answers No. |
| ExamUndone | Old exam undone | Offscreen | Offscreen | The app shows Changes undone and removes the upload. It preserves the earlier conversation. |
| SummaryAdded | You add a summary | Offscreen | Offscreen | Latest receipt shows Type, Topics, Noted, Open topic map and one Undo in both appearances. The app underlines the link and retains earlier conversation in the synthetic run. Fixture dates, progress and file contents differ. |
| TypeMenu | Changing the type of a file | Source reviewed | Source reviewed | Other files renders a SwiftUI menu with the four choices, explanatory text and a checkmark for the current type. The app also exposes Remove and conditionally Retry AI check. Opened native menu layout, descriptions and selection were unverified when Computer Use could not find the QA window. |
| TypeChanged | Summary is a lecture now | Offscreen | Offscreen | The synthetic background file moves to Lectures and gets an Open lecture action. |
| LectureReading | You add another file — Lectern doesn’t know yet what it is | Offscreen | Offscreen | Landscape PDF artwork and page count precede classification. Stop input was unverified in the native app. |
| LectureTopics | It turned out to be a lecture — it moves up to the lectures | Offscreen | Offscreen | The row moves to Lectures while compare is active and shows its progress bar. |
| LectureRead | Lecture read, open it when you want | Offscreen | Offscreen | Latest receipt exposes Open lecture and Undo with topic effect and stays on module page with an existing map. |
| MoveStart | First time you open a module that has instructions | Offscreen sheet | Offscreen sheet | App sheet renders all text and artwork. Original block uses extra vertical space on short text. Native modal placement and dismissal were unverified. |
| MoveRunning | Moving | Offscreen sheet | Offscreen sheet | Stage copy, migration artwork and progress bar render. Individual timing samples differ. |
| MoveFailed | If the AI doesn’t answer | Offscreen sheet | Offscreen sheet | App error adds the provider's diagnostic below the fixed recovery copy. |
| MoveTip1 | Then What Lectern knows opens — hint 1 | Offscreen | Offscreen | The checkpoint moves the hint beside the rows as designed. App preserves the input sequence of instructions. |
| MoveTip2 | Hint 2 | Offscreen | Offscreen | The checkpoint moves the second hint beside the rows as designed. |
| MoveTip3 | Hint 3, in the sidebar | Offscreen | Offscreen | Latest render verifies full-width hint above the composer with complete text and pointer. |
| FirstTime | First time | Offscreen | Offscreen | Matches sample check states. App empty chat uses the handoff's Tell or ask anything and includes Add a note. |
| Noting | Noting this down | Offscreen component | Offscreen component | Artwork and footer render. Motion overlap with the note list is unverified. |
| Noted | Notes added | Offscreen mounted | Offscreen mounted | Five new notes show blue markers and one Undo. The receipt precedes the closing reply. The fixture uses one message for the five notes and leaves the next draft empty. The board uses two messages, a prefilled draft, and professor attribution on the FIFO note. |
| AddNoteEmpty | Add a note — opens at the bottom | Offscreen | Offscreen | New empty row and editor appear above Add a note. Native focus, caret and Return were unverified. |
| AddNote | Add a note — written | Offscreen | Offscreen | App has the drafted note row at the bottom. Native submit and empty-blur behavior were unverified. |
| NoteChanged | A note changed | Offscreen mounted | Offscreen mounted | Replacing 90 with 120 shows the blue marker and previous-value source on the changed row, with older rows unmarked. The fixture changes one value. The board also adds the adjusting-entries note in the same turn. |
| Evidence | Where a note comes from | Offscreen component | Offscreen component | Expanded source link and bullet evidence render. Synthetic evidence differs and this capture excludes the full matching chat transcript. |
| FilledByClaude | Filled by Claude | Offscreen and MCP | Offscreen and MCP | Actual synthetic MCP write shows the nine sourced notes, four receipt rows, and five more. One Undo removes the entire batch. |
| ThreeWeeks | 3 weeks before the exam | Offscreen | Offscreen | Live fixture shows the three exact prompts at 20 days to the exam. The storage claim was consumed and would not display again. |
| ThreeWeeksTold | 3 weeks before, after you told it | Offscreen | Offscreen | The notes and receipt appear below the retained exam prompt in the injected same-session state. The fixture adds three notes and the board adds four. |
| CardsMade | Cards made, notes used | Offscreen | Offscreen | The receipt shows created cards, review and Undo, and reason lines for all three skipped slides. The board condenses the skip reasons into its summary. Slide content, selected slide and card totals are fixture differences. |
| CardsTold | Telling it something in a lecture | Offscreen | Offscreen | The lecture sidebar shows the sourced Noted receipt with See all notes and Undo before the closing reply. The previous card receipt retains its three inline reason lines. Slide content is synthetic. |
| CorrectOnce | First card — changed, not noted | Offscreen | Offscreen | Edited card and edit receipt render without a durable note for the first one-card wish. |
| CorrectTwice | Second card, same wish — noted | Offscreen | Offscreen | A second distinct correction renders a durable note with both-card source text. Older edit receipts fold in the app. |
| NoteUndone | Note undone | Offscreen | Offscreen | Undo replaces the note receipt with status and keeps the edited card text. |
| CorrectFact | A wrong fact — never noted | Offscreen | Offscreen | Fact correction updates the affected card without adding a new note. Earlier receipt history is folded by the app. |
| CorrectAll | Meant for every card — noted at once | Offscreen | Offscreen | The applied card correction and durable preference with source are visible. |
| AfterPractice | After practice | Offscreen | Offscreen | Both return types and Skip it buttons match the reference. Synthetic skill totals and task chips differ. |
| AfterPracticeSkipped | One thing skipped | Offscreen | Offscreen | The skipped card strikes through its detail and exposes Undo. Synthetic skill totals and task chips differ. |
| HowItWorksDark | How it works, dark | see HowItWorks | see HowItWorks | |
| ModulePageDark | Module page, dark | see ModulePage | see ModulePage | |
| FileTopicsDark | It turned out to be an old exam — comparing topics, dark | see FileTopics | see FileTopics | |
| ExamAddedDark | Old exam read — one receipt, one question where the message box was, dark | see ExamAdded | see ExamAdded | |
| LectureReadDark | Lecture read, open it when you want, dark | see LectureRead | see LectureRead | |
| MoveStartDark | First time you open a module that has instructions, dark | see MoveStart | see MoveStart | |
| MoveTip1Dark | Then What Lectern knows opens — hint 1, dark | see MoveTip1 | see MoveTip1 | |
| FirstTimeDark | First time, dark | see FirstTime | see FirstTime | |
| NotedDark | Notes added, dark | see Noted | see Noted | |
| CardsMadeDark | Cards made, notes used, dark | see CardsMade | see CardsMade | |
| CorrectTwiceDark | Second card, same wish — noted, dark | see CorrectTwice | see CorrectTwice | |
| AfterPracticeDark | After practice, dark | see AfterPractice | see AfterPractice | |
| ElementsPage | Elements on the pages | Offscreen partial | Offscreen partial | Next-step, note, file and recap controls were compared in their app contexts. Opened file type menu and native selection were unverified. |
| ElementsSidebar | Elements in the sidebar | Offscreen | Offscreen | Reading stages, notes receipt, clarification, edit receipt and header controls were compared in their app contexts. Full timing and native input were unverified. |
| ElementsPageDark | Elements on the pages, dark | see ElementsPage | see ElementsPage | |
| ElementsSidebarDark | Elements in the sidebar, dark | see ElementsSidebar | see ElementsSidebar | |
| AnimMove | Moving the module instructions. Repeats while the AI works. A line leaves the page, then its note is written on the right. 3.6 s, 0.55 s apart. | Offscreen frame | Offscreen frame | Animated and Reduce Motion end states sampled. Full timing not yet visually timed. |
| AnimReading | 1. Reading upright pages. Repeats. The lines draw one after another — 2.4 s, 0.24 s apart, ease-out. | Offscreen frame | Offscreen frame | Upright component in FileReading. Full timing not visually timed. |
| AnimSlides | 1. Reading landscape pages. Repeats. A slide is read line by line, then moves off the stack. 2.4 s. | Offscreen frame | Offscreen frame | Landscape component in LectureReading. Full timing not visually timed. |
| AnimTopics | 2. Comparing with your topics. Repeats. It goes down the topics, 0.4 s apart. The ones that match fill. 2.4 s. | Offscreen frame | Offscreen frame | Topics component in FileTopics. Full timing not visually timed. |
| AnimNotes | 3. Checking what Lectern knows. Repeats. It goes down the notes, then writes a new one. 2.4 s. | Offscreen frame | Offscreen frame | Notes component in FileNotes. Full timing not visually timed. |
| AnimNoting | Noting this down. Repeats. Same drawing as reading a file. | Offscreen frame | Offscreen frame | Upright Noting block sampled. |
| AnimBar | File being read, on the module page. Repeats. The bar slides back and forth — 1.3 s, ease-in-out. | Offscreen frame | Offscreen frame | Progress track visible in reading states. Full cycle not visually timed. |
| AnimLand | New notes land in the list. Once in the app, on repeat here. Each note 0.3 s, 0.26 s apart, 0.7 s after “Noting this down” starts. | Offscreen in flight | Offscreen in flight | A mounted fixture shows one revealed row, one partially faded row and an existing stable row around 0.95 s after persistence. Reduced Motion shows settled rows. Exact durations, easing and synchronization to the live Noting indicator were unmeasured. |
| AnimLearn | Something gets noted. Once in the app, on repeat here. The block lands in 0.3 s. Same block for everything that gets noted. | Offscreen end state | Offscreen end state | Receipt renders in Noted fixtures. Full entrance was not captured. |
| AnimAsk | The AI asks a question. Once in the app, on repeat here. The question slides up over the message box in 0.28 s. | Offscreen end state | Offscreen end state | Existing question component remains in use. Entrance function and native focus were unverified. |
| AnimTick | A line gets its tick. While you type, on repeat here. 0.15 s. | Offscreen end state | Offscreen end state | FirstTime renders four matching prompts. Tick transition was not measured visually. |
| Module sidebar Spec | Four call stages, three source modes and animation frames | Offscreen | Offscreen | All titles, useful counts and chips render. Existing activity tests verify timed glyph phase boundaries and reduced motion. |
| Module sidebar Sidebar | Live thinking, overview, search, read, map, and answer | Offscreen components | Offscreen components | Thinking, overview, search, source modes, map and writing render. Native complete transcript sequence was unverified. |
| Module sidebar Spec-dark | Dark reference for staged activity and source modes | See Module sidebar Spec | See Module sidebar Spec | |
| Module sidebar Sidebar-dark | Dark reference for the live staged transcript | See Module sidebar Sidebar | See Module sidebar Sidebar | |
| index Coverage | Show the skip explanation inline | Offscreen | Offscreen | The skipped slide rows have red outlines and an inline source reason. A nearby uncovered row shows plain No cards. Fixture details and counts differ, and the dark reference scrolls to an earlier section. |
| index narrow | Resize module and Ask AI, preserving compact mode | Offscreen partial | Offscreen partial | Module and Ask AI compact layout sampled. Native focus and resize behavior were unverified. |
| index map | Open map with new notes and automatic update | Offscreen | Offscreen | Isolated synthetic topic map renders. Receipts show comparison results. Main study navigation was unverified. |
| index flow | Run reading, making cards, correction, practice and migration in sequence | Native blocked | Native blocked | Individual checkpoints were rendered and the relevant core models exercised with synthetic data. A continuous interaction from the packaged app entry point was unverified because Computer Use could not find a window after two leased launches. |
