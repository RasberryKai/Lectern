# Practice foundation

The topic map reads prepared tasks and completed attempts from the optional `ModuleWorkspace.practice` value. A library without this key opens with plain topic counts. Opening the map does not convert uploads or write progress. Practice topic opens indexed Exercises linked to the selected topic.

## Try it in a QA slot

Follow [the slot protocol](../../QA-slots.md) from this worktree. After acquiring an empty fixture and before launching, seed it once. Substitute its absolute fixture path.

```sh
LECTERN_PRACTICE_QA_FIXTURE="/path/to/fixtures/TOKEN" swift test --filter PracticeTests.syntheticLibrary
```

Build and run that lease with `scripts/qa-slot.py`. Open **Psychology & OB → Topic map**.

- In **Motivation and rewards**, open the motivation topic. Enter 2.16 and 3, then Check. Expect Partly right with no verdict selected and Continue disabled. Revise, change 3 to 2.1 and check again. Expect Right with no verdict selected. Choose Missed with 2 and Continue to the matching table. Choose Instrumentality for Mia and Expectancy for Jon. Check, choose Got it with 1, Continue and end early. Only the completed task should appear.
- Open **Practice theme**. The first task is written. Compare it with the solution, select a verdict and continue. Quitting discards the next unfinished task. Relaunch the same lease to check the saved result.
- **Applications** contains linked derivatives and extrema, ordering and a booking grid. Use a freshly seeded fixture. In **Study a function**, verify the stacked fraction in the facts, both derivative labels and denominators, Hint, the worked answer and the provided derivative on the next part. Try light and dark appearances. Formulas always use manual comparison, including the listed examples.
- **Further reading** has no tasks. Search for a topic to check hit counts.

## Deterministic feedback

Check uses SolveChecker for validated choices, order, typed numbers, dates and supported grids. Matching uses a complete column index key. Written responses, terms, formulas, variance, incomplete grids, invalid inputs and unusable keys leave the entire part for self-comparison. No verdict is preselected, even after hints or revision. Use 1, 2 or 3 before Continue.

Run `swift test --filter PracticeSessionTests` to exercise the same session factory behind the slot guard using an in-memory topic and prepared tasks.

## Boundaries for the logic pass

A prepared task carries facts, optional table data and parts associated with stable skill IDs. Pass an ordered collection and an asynchronous checker to `PracticeSession`. The QA factory uses only the test library and is gated by the slot bundle. The separate sheet entry point loads only the selected local key and rechecks the workspace and PDF. The checker returns per-field feedback or an empty list for self-comparison.

Only the final Continue of a task appends an attempt through a revision-checked workspace write. The session keeps partial responses in memory. An unsuccessful save leaves the answer and verdict available. The map projects history through current visible skill IDs, so undo, deletion and restoration never rewrite attempts. Replaying all completed tasks per session lets a later miss supersede an earlier success for the same skill.

Before expanding beyond the pilot, decide source eligibility and provenance, imports and backfill, task selection and ordering, scheduling, formula equivalence, and how to evolve the draft workspace payload. Review the handoff defaults for missing solutions, drawing, hints and regression on a miss. No generation or backfill runs here.

## Practice topic

Press **Practice topic** to start immediately. Questions follow the order of files in Practice material and then the index order within each PDF. Multiple links to a single question count once, against the first visible linked skill in map order. Exams, other material and questions from unrelated topics are excluded. No new indexing or generation runs. Use Check to review your own work and choose Got it or Missed. Skip leaves no attempt.

## Optional local answer key

In Topic map, open a topic with linked Exercises. Choose **… → Save pilot template → [sheet]**. Keep the JSON outside repositories and shared folders. It contains identifiers, hashes and page references. Opening the unchanged file with **… → Open local answer key…** starts manual review. Select it again after relaunch. No selection is stored in preferences. Opening or skipping never adds an attempt.

The template preserves one entry per linked question in index order. Match each one against its original PDF page and the official solution. Leave identifiers, hashes, ordering and page numbers unchanged. Only set `verified` to true after verifying that specific question. Provide a `solution` string or add a one-based `solutionPage` from the same PDF. Keep the local file private. The app trusts this attestation and cannot independently establish whether a key is official.

For a completely numerical answer, replace `numbers` with an array like `[{"label":"Result","answer":"5"}]`. Use decimal values for the key. Answers can use fractions or a decimal separator. For binary questions leave `numbers` empty and add `"yesNo":[{"label":"Is the result odd?","answer":true}]`. Use at most eight fields of one kind. For mixed, open or uncertain work leave both arrays empty. Use **Open original page** to inspect diagrams. The solution link appears after Check when a verified page is provided.

Only a final **Got it** or **Missed** followed by Continue saves an attempt. A check never selects a verdict. Skip discards all work for the current question. Reopening offers the full sheet again. Completed attempts retain their skill IDs if the source disappears. The pilot key and generated task descriptions stay out of the workspace.

## Pilot QA

Acquire an empty disposable slot using [the QA protocol](../../QA-slots.md). Seed it with the synthetic library and a sibling Pilot.json.

```sh
LECTERN_PILOT_QA_FIXTURE="/absolute/path/to/fixtures/TOKEN" swift test --filter PracticePilotTests.sheetLifecycle
```

Build and run that lease. Open **Math Pilot → Topic map → Arithmetic → Practice topic**. Verify A, B, C, D in order across two PDFs. Check that A appears once, D opens More.pdf, and Reading shows the empty state. Finish A, skip a partial B, finish C and D. Reopen and check B is blank. Skip everything and confirm zero completions. Verify both appearances.

Then open **Arithmetic → … → Open local answer key…** and choose Pilot.json in the fixture for the optional keyed path.

1. Open A's original page, answer 5, Check and open solution page 3. Expect Right with Continue disabled. Choose Missed and Continue.
2. Partially answer B, Check, then Skip. Enter 9 for C. Expect Not right. Choose Got it and Continue. The summary should list only questions 1 and 4, with the chosen verdicts.
3. Quit and relaunch the same lease. Reopen Pilot.json, skip A and confirm B is available with a blank response. Skip B and C. Expect zero completed tasks and no change to progress.
4. Complete A and skip through the last question. Check that the summary shows A alone. Try saving a fresh template inside the fixture and opening it for manual comparison. Release the slot on exit.

## Indexed multipart exercises

Use the same synthetic fixture. Open Math Pilot → Topic map → Growth models → Practice topic. Verify the shared stem, four lettered rows and one source question. Check that powers render as superscripts, the logarithm uses upright type and the stem shows both scripts. Switch parts, return to a draft, and finish out of order. Continue on the last unfinished part saves one attempt in source order. Skip question discards all work on that question. Check in both appearances.

Only clear consecutive parenthesized letters after a shared stem are split. Ambiguous text and whole-question verified keys stay together. The display projection never rewrites stored indexes or citation text.

## Worked answers

Check first shows any verified text or solution-page link on the loaded sheet. A matching loaded key is reused on direct launch while it remains active in this map. Separate solution PDFs have no question-level association. To link a supplied answer, enter its verified text in the matching local template entry and open that key. Page numbers refer only to the original PDF.

Without a supplied solution, **Get AI worked answer** explicitly sends the question text and any shared stem to the configured provider. The request excludes the learner response, PDF, file name, other indexed questions and sibling parts. No request runs on Check alone. AI answers are for comparison and remain in this session. They never become a grade or answer key. Moving away cancels an in-flight request. You can always choose a verdict yourself.

For native QA, the synthetic Pilot fixture opts into a local mock provider inside the QA slot. Check Arithmetic A, request the worked answer, cancel, then retry. Expect rendered math and no verdict selected. Arithmetic B lacks context. C fails once and supports retry. In Growth models request part A, switch to B while loading and verify the result cannot cross parts. Return to A, request again and verify that the successful answer survives changing parts. With Pilot.json loaded, A and C use their verified solutions without an AI button.

## Module practice and spacing

On **Topic map**, choose **Practice module** above the topic search field. The adjacent sliders open **Practice settings**. Save a session length from 1 to 30 questions and optionally shuffle within priorities. The default is 10 in stable order. A 30-question ceiling keeps each round bounded even on large maps. The settings apply only to module practice in this module. **Reset to defaults** stages the defaults until Save. Cancel leaves the stored values alone.

**Practice more** on the recap builds a new round from saved attempts. Topic and theme sessions still follow their existing sequential order. The flashcard planner, settings and queue are separate. No provider call, sheet review, migration or schedule write is needed for selection.

- Use indexed Exercises with visible question-to-skill links. The first visible topic in displayed order owns a duplicate. Its original file, question index, skill and matching local key stay together. File and question order break ties.
- Continue on the last part saves the question. Every linked skill receives at most one step per session, using its worst result across completed responses. Missed subtracts one, Got it adds one, and Partly leaves the score unchanged. Scores stay between zero and two. Two is solid. Skip, partial drafts and Check alone never change progress or due dates.
- Due time starts at the last saved answer for that skill in the session. A miss is due immediately on the next launch. Partly waits 24 hours, Got it waits 72 hours, and Got it at two wins waits 14 days. These are elapsed intervals. There is no daily limit or exam-date adjustment.
- Take one review per due skill, earliest due first within each group by default. Prefer an unseen question, then a different file, then a different question, then the least recently attempted item. Compare alternatives with the last question that received the session's worst verdict. Reserve each review before picking new questions. Cycle through review, new, review, new and solid retention. Other available groups fill gaps. Spread unseen questions across linked skills. Shuffle randomizes order inside each group while preserving the slot pattern and the chosen review example.
- Stop at the selected length or when useful work runs out. When nothing is new or due, the caption says **Nothing due**. Starting another session explicitly repeats the least recently attempted questions up to the limit, optionally shuffling that selection. With no eligible exercises the action is disabled.
- Module attempts store the owning topic and an optional module-session flag. The settings use optional workspace metadata. Older workspaces require no conversion. Older builds can read completed module questions as topic attempts but may drop the new metadata on save.

For isolated QA, seed an empty slot using the following command. Build and run that lease.

    LECTERN_MODULE_QA=1 LECTERN_PILOT_QA_FIXTURE="/path/to/fixtures/TOKEN" swift test --filter PracticePilotTests.sheetLifecycle

Open **Math Pilot → Topic map → Practice module**. Expect three questions. Mark the addition question Missed, then skip the graph and the other addition question. **Practice more** should lead with the alternate addition on More.pdf. After completing that and the graph with Got it, try another round from **Nothing due**. Check that a skip-only round changes no attempts.
