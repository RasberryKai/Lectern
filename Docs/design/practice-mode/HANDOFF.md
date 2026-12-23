# Practise a topic or a theme

Start practice from the topic map, for one topic or a whole theme. A session shows one task at a time and checks the answer. The map then shows how well each topic and theme is known.

Follow the Lectern design system: https://claude.ai/artifact/Qy1QgQHqu5tUtF2ZxWPBsX; map colours, radii and type to Theme.swift tokens.

## Boards (`boards/`, stills in `screens/`)
Interactive, open these first. Their renderer scripts are not for the app.
- `TopicMap.html`: both Practice buttons work. `?start=level`, `?start=ai`, `?noexam` (no exercises), `&dark`.
- `Session.html`: a session, start to end. `?scope=theme`, `&dark`.
- `Math.html`: two linked parts with formula fields.

Static:
- `Topic-map` (+dark): level, task count and **Practice topic** beside the title; **Practice theme** as first row of the open theme.
- `Topic-map-levels` (+dark): a theme with solid, shaky and unmeasured topics. `Topic-map-ask-ai`: the same with Ask AI open.
- `Topic-1-writing`, `-2-hint`, `-3-checking`, `-4-checked` (+dark), `-5-next-part`: one task with two parts.
- `Topic-end-shaky` (+dark), `-solid`, `-down`: first good session, second good session, a miss on a solid topic.
- `Theme-1-writing`, `-2-compare`, `Theme-end`: a written answer inside a theme session.
- `Math-1-writing`, `-2-checked` (+dark), `-3-next-part`. `Answer-fields`: the six fields.

All tasks, names and levels are samples.

## Decisions by Kai
- Only topics and themes can be practised for now. No Practice home; the "Practice, Soon" sidebar row stays.
- Nothing is done at once. A skill is done only after it went well twice.
- The topic map shows the level of every topic and theme. **Focus next** goes from the map.
- Uploaded exercises only. Never old exams, never flashcards.
- No right sidebar in practice. No text under skills on the map.

## Level
- **Skill** (a `TopicMap.Part`): count good sessions, 0 to 2. Got it on all its parts in a session: +1. Any Missed: −1. Otherwise no change. At most one step per session, so one session never finishes a skill. 2 = done.
- **Topic**: solid = every skill that has exercises is done. Shaky = at least one has a good session. Else not yet.
- **Theme**: solid topics of all its topics. Bar: black solid, grey shaky. "12 / 80 solid" counts the map.
- No exercises: no ring, no button, but the topic counts in the totals. No exercises in the whole map: plain topic counts, no levels. While searching, themes show hits only.

## Session
- Starts at once, no dialog. Up to 8 tasks, each once. Skills with the fewest good sessions first, then tasks not seen for longest. A theme mixes its topics, weakest first.
- Check becomes the loading bar (only if it takes over 0.3 s), then Revise, verdicts and Continue. The footer never moves. Keys are on the buttons.
- The verdict is preselected and can be changed. After Hint or Revise, preselect Partly at best. Written answers have none preselected; Continue waits for one.
- The next part starts from the correct result, so a slip costs once. Any equivalent formula is right.
- Save each finished task at once. End session or quitting counts finished tasks and drops an unfinished one. With none finished, End session goes straight to the map.
- Back and Back to topic map return to the same topic, theme still open. Back during a session = End session.

## Animations
- Checking: `@keyframes ld` on `.ld i` in `Session.html`, translateX −100% to 260%, 1.1 s, ease-in-out, repeats.
- Progress: `.prog i` in `css/lectern-pm.css`, width, 0.15 s, ease-out. Same as `ProgressBar`.
- Theme chevron as built. Everything else changes at once. Reduce Motion: none move.

## Defaults, not decided by Kai (mention them when you hand over)
1. No solution in the file: the AI solves it at import and the task says "Answer by AI".
2. Drawing parts: on paper, then compare with the solution and pick the verdict.
3. Hint: one sentence, written at import.
4. A miss takes one good session away, so a solid topic can become shaky again.

## Code (dev 46a4022)
- `PracticeFile.Question` has only page, text, type and marks. For exercises, `ModuleIntelligence.importPractice` also has to save facts, parts, answer field, solution, hint and the skill of each part. Read already uploaded exercises once more. `Evidence` links whole questions; use it where a part has no skill.
- New: saved attempts and good sessions per skill, in the module workspace. New fields optional, so existing libraries open. Map updates keep the count while the skill keeps its id; Undo must not lose attempts.
- `TopicIndex.swift`, `TopicMapScreen.swift`: rings, bars, buttons; remove `focus`, `showFocus`, `focusedRow`.
- Reuse `SolveCard`, `SolveChecker`, `SolveExerciseView`, `SolveOptionPicker`, `SolveOrderingView`, `StudySessionHeader`. The formula check is new.
- `TopicPageWindow.swift`: rename the "Practise it" links under a slide to "Asked in", because they open the question and don't start practice.

## Test
A real exercise sheet from upload to session end. Two good sessions make a topic solid, one never does. A miss takes it back. Quit mid-session and reopen. A map without exercises. An old library.
