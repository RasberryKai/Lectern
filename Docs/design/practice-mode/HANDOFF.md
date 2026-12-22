# Practice mode

Practice is where the student solves tasks. Flashcards stay for learning by heart. A session shows one task at a time, checks the answer, and tracks how solid each part of the topic map is.

**Build step 1 only.** Kai tests it with the Math exercises before step 2 starts.

Follow the Lectern design system: https://claude.ai/artifact/Qy1QgQHqu5tUtF2ZxWPBsX; map colours, radii and type to Theme.swift tokens.

Clickable version: https://claude.ai/artifact/KHPNgsRFdFbzkhewZ5pktd. Where it differs, `boards/*.html` win. `screens/*.png` are stills. All names, dates and numbers are sample data.

## Step 1: practise uploaded exercises
- `Practice-home-first` (+dark): the first visit. Modules without tasks offer **Add exercises**, which opens the module page. If no module has tasks, leave out the "Up next" block.
- `Practice-home` (+dark): later, with progress. Squares: black solid, half shaky, grey not yet, dashed no task for it.
- `Module-page-button`, `Topic-map-button`: only the new Practice buttons. The rest of both screens is on dev already.
- `Math-1-writing`, `-2-checking`, `-3-checked` (+dark), `-4-next-part`, `-5-part-right`: one task with linked parts.
- `Answer-fields`: Number, Choice, Order, Grid, Term. Math also needs a formula field.
- `Law-6-source`, `Law-7-ask-ai`: the right pane. Step 1 has only the Source and AI tabs, closed at first.
- `Session-end` (+dark): what moved up or slipped.

## Step 2, later: AI tasks and written answers
- AI versions of uploaded tasks, tasks from lectures, and a smaller step after a miss: bottom of `Answer-fields`, `Law-5-follow-up`.
- Written answers with notes in the margin, and statutes: `Law-1` to `Law-4` (`Law-3-checked` +dark). Formula sheet: `Math-6-formulas`.
- Card suggestions from misses: `Session-end-full`, `Flashcards-band` (only the band is new), `Card-suggestions` (+dark).

## Behaviour
- Sessions cover all modules, one module or one topic, never a lecture. No module switcher inside a task.
- The footer never moves. Check becomes a loading bar, then Revise, a preselected verdict the student can change (1 / 2 / 3), and Continue. Nothing else shifts.
- The counter counts tasks, not parts. An added task raises the total; the done count never drops.
- Any equivalent formula is right. Feedback names only the first mistake. The next part starts from the correct result, so a slip costs once.
- Got it or Partly makes a part shaky. Two Got its at least 3 days apart make it solid. Missed moves it one step down. A hint caps the part at Partly.
- Up next: missed parts first, then the Focus next topics, then parts never practised.
- A module without a topic map can still be practised. Its card shows no squares.
- Ending early keeps finished parts. Solution pages stay hidden in Source until Check.

## Animations
- `ld` (`.ld i` in the Math and Law boards): bar slides from -100% to 260%, 1.1 s, ease-in-out, repeats while checking.
- `.prog i` in `css/lectern-pm.css`: width, 0.15 s, ease-out. Same as `ProgressBar`.
- `blink` (`.caret`, Law): only stands in for the normal text cursor.
- Reduce Motion: none of these move.

## Decisions by Kai
- Uploaded material first, AI tasks on top after that. AI tasks will be needed, because some modules have no exercises.
- Old exams are not practised. They only rank topics. Tasks never come from flashcards. Solve cards stay retired.
- Only lectures add topics. The module page never lists topics.

## Not decided: use the default, and tell Kai
1. A file has no solutions: the AI solves the task at import, and the task says "Answer by AI".
2. A part asks for a drawing: the student draws on paper, Check shows the solution, and the student picks the verdict.
3. Session options button on the home: not designed, leave it out.
4. Asking the AI before Check counts as a hint.
5. For step 2, ask first: German statutes only or with English, and whether added cards skip Review. The § row must not give away which sections matter.

## Code
- `PracticeFile.Question` has only text, page, type and marks. Import (`ModuleIntelligence.importPractice`) also has to read the facts, parts, answer fields and solution. Read files that are already uploaded once more. Exams stay as they are.
- New: saved attempts and a status per topic map part. Each part of a task (A, B, C) links to a topic map part and its verdict counts there; `Evidence` links only whole questions today. Existing libraries must still open.
- Reuse the answer fields and checks kept from solve cards: `SolveCard`, `SolveChecker`, `SolveExerciseView`, `SolveOptionPicker`, `SolveOrderingView`. The formula check is new.
- Touches `LibraryWindow` ("Practice, Soon" row), `ModuleView`, `TopicMapScreen`, `ModuleWorkspaceStore`. Follow `StudySessionHeader`, `AskPanel` and `ModuleArt`. Dark module colours: `../module-topic-map/art/palette.json`.

## Test
A real Math sheet from upload to session end. An equivalent formula, a wrong one, Revise, quitting mid-session and reopening. A module without tasks. An old library.
