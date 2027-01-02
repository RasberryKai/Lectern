# Practice skill evidence

## Reviewing work

Open **Practice module**, **Practice topic**, a theme or a generated exercise. Known structured answers are checked locally. For other answers, use the configured AI provider. Opening an exercise without a reference starts one background solution request for its visible parts. This request contains no learner work. Switching parts shares that request. An early **Check** waits for the model solution before grading. **Check** sends the task, reference, candidate rubrics, module instructions, response and relevant earlier steps. When needed, both requests include a PDF excerpt for the question and its figures. Reference answers and overall feedback stay in this session. A confirmed skill keeps one short observation per assessed step. Changing a verdict drops the conflicting observation before assessment.

Each answer receives a result even when no skill applies. Confirm one proposed skill by pressing Return or choosing **Got it** or **Missed**. For several skills, review the pairs before **Continue**. **Try again** keeps the answer. Success after a retry does not increase the level. An uncertain result or timeout allows continuing without a grade. Use the letter buttons to move between parts in either direction. Each part keeps its draft and finishes checking in the background. You can type or check another part while you wait. Return to the original part to review its feedback. Skip and End cancel unfinished checks. Completed checks stay visible when you return. The progress bar and **Skills this run** use confirmed work. A confirmed answer remains in effect until a replacement is confirmed.

**Skip question** advances to the next exercise. It saves the confirmed parts together once, including a confirmed part you are revisiting. **End session** keeps the same results. Drafts and unconfirmed checks add no grades. **Continue without a grade** moves past just the current part.

For example, with a price of 20, variable cost 12 and fixed costs 120, a learner might write “20 − 12 = 6” and then “120 / 6 = 20”. The margin is wrong. The break-even method is correct for that margin. A final “20” alone cannot establish either of those diagnoses.

## Practice topic

The round starts with linked worksheets. A confirmed, independent Got it covers that skill for this round. A later miss puts it back in focus. An unassessed row gives no credit and leaves existing evidence alone. A mixed exercise can count for several skills, each from its own confirmed row. Skills already Solid start covered. Practice more can start another round on an already Solid topic.

Generated exercises can have a shared setup and separate questions. Each part carries its own worked solution, private key and rubric rows. A prerequisite can receive answer feedback without changing any skill. The practice scope still determines which questions are selected. The grader can credit visible skills in any topic of this module using their existing IDs. Primary identifies the direct focus. Embedded identifies a supporting step. Ambiguous and unreached steps receive no grade. Older questions keep their original presentation unless their lettered prompts, solutions and rubric steps match unambiguously.

After the worksheets, Lectern prefers compatible saved exercises for the remaining skills. It holds at most one upcoming exercise. While a generated question is open, it can prepare another skill. If only that question’s target remains, it waits for the result before generating another exercise. There is no lifetime limit on topic follow-ups.

An invalid draft gets one replacement attempt. The preparation limit is 60 seconds. If the source is missing, the provider fails, preparation times out or the replacement fails validation, use **Retry** or **Finish here**. Completed answers stay saved. Completing a round does not by itself make a skill Solid.

## Ratings and scheduling

Practice stores one assessment per skill per exercise attempt. A session ID and exercise ID together identify a saved attempt. After confirmation a separate model request considers prior scores, recent observations, the exercise and the confirmed steps. The grader sees no historical scores. Active module notes govern scope, format, allowed aids, methods and rounding. Editing notes never updates a score.

The pilot maps 0–34 to Not yet, 35–74 to Shaky and 75–100 to Solid. Untested skills have no estimate. The percentages stay private. The map's existing topic percentage averages visible circle fills. A promotion to Solid requires both an independent application identified in grading and a mastery assessment confirming recognition in an unfamiliar multi-step problem. Drills and named methods can demonstrate execution. A successful retry, revealing hint, skipped or inconclusive work cannot raise the score. A permitted formula sheet counts as independent. There is no decay. An unavailable or malformed assessment leaves the last valid score in place and the work is saved. Old records replay their original levels until fresh estimates arrive.

Generation uses up to two recent confirmed attempts per relevant skill. An attempt selected through multiple skills appears once with all relevant verdicts. Target attempts come first, then the newest others, up to five. The 32,000-byte context reserves space for the source prompts, rules and target. Optional supporting skills, observations and previous examples are added as whole JSON values while space remains. The generator receives no submission text, worked solutions or chat history. It can start with one step, isolate a recurring error, ask for a revealing intermediate result, or move to combined and unfamiliar applications before Solid. No stage is displayed.

A worksheet’s original owner and stable ID are preserved. Each written part has a separate rubric ID per candidate skill in its topic. A single legacy link does not prevent the learner from identifying a second demonstrated skill. A shared worksheet enters the queue once.

Task scheduling is dormant while `PracticeScheduling.current` is disabled. Practice module rotates up to ten remaining questions across skills. Completed questions stay out of automatic queues across scopes and restarts. A skip without work leaves the question eligible. Partially completed questions resume at the first unfinished part. Earlier answers remain available as context without adding another grade. Practice topic can continue with saved or new follow-ups after the worksheets. Saved attempts and settings remain available. Review intervals, shuffle and custom session limits do not affect this queue. Topic follow-ups still respond to misses immediately. Flashcard scheduling is independent.

## Prompts and compatibility

**Settings → Prompts** retains Card rules and has independent Question generation and Skill grading editors. Save a valid template or reset it to the built-in version. Both require `{{context}}` exactly once. Grading also requires `{{work}}`. Interpolation is single-pass. Module preferences, source restrictions, JSON contracts and validation remain in code.

From a Practice module recap, choose **Practice more** for another local set or, once all worksheets have been attempted, a separate AI follow-up. A pending question is resumable. The module queue itself stays local. The follow-up starts a new module session with a saved owning topic.

Topic practice, the skill action and the module recap each use one request per new exercise, including the worked solution, key and rubrics. A template change applies to future requests. Existing questions remain available. The separate skill action and module recap retain their three-per-inventory limit. The prompt encourages variety. Repeated questions and methods are accepted. Each rubric must cite a selected source and quote a distinct question step. The target skill must be included. The generated answer is not independently verified.

The workspace change is additive Codable data. No database migration or library rewrite is needed. Earlier attempts replay their original manual verdict for their original skill when unassisted work was present. Existing generated questions without rubric data use the original skill and question at runtime. Older versions can decode the original answer fields but cannot represent a split verdict. Use this build to interpret the new per-skill history.

## Testing in isolation

Run `swift test --filter 'Practice|TopicRound'`. To seed a newly acquired, empty [QA slot](QA-slots.md), set `LECTERN_EVIDENCE_QA_FIXTURE` to the slot’s private fixture path for `swift test --filter PracticeEvidenceTests/moduleEvidence`. Enter `20 - 12 = 6` and `120 / 6 = 20` on separate lines in the cost accounting worksheet. The offline provider can also generate a two-skill follow-up.

For a cross-topic example, set `LECTERN_MASTERY_QA=1` when seeding. Break-even volume then belongs to Sales planning. For a multipart example, set `LECTERN_MULTIPART_QA=1` when seeding. To add a worksheet with previously confirmed A and C and a restored B, run `PracticePartEditTests/restoredPartUsesConfirmedSourceIndices` with `LECTERN_RESTORE_QA_FIXTURE` pointing to that same synthetic slot. On reopening, B needs work. A and C stay available for review without earning another rating. Restoring an already confirmed part keeps the worksheet complete.

The regular `./scripts/package-app.sh` build uses the normal Lectern library. Use the QA slot build for synthetic grading responses and isolated storage.

## Pilot validation

Run `python3 scripts/practice-pilot.py smoke` for arithmetic and blinding checks on invented records. The native fixtures test evidence handling and request contents. Neither exercise validates teaching efficacy.

For a prospective comparison, freeze both methods' predictions before the same next unseen unaided problem. Preassign a held-out problem independently of adaptive practice. Record one pseudonymous student-skill pair per row. Use JSON arrays and consistent numeric timestamps. A prediction row has `pair`, `item`, `frozen`, `legacy` and `pilot` (the two level labels). An outcome row has `pair`, `item`, `time`, `seen`, `assisted`, `retry` and `passed` (boolean or null). Run `python3 scripts/practice-pilot.py score predictions.json outcomes.json`. Compare pass rates among Solid predictions alongside Solid coverage on the same eligible pairs. Report exclusions and uncertainty. Investigate differences in coverage before drawing conclusions.

For blinded review, generate paired follow-ups with identical course sources, rules, target, score and model settings, changing only the inclusion of observations. Supply a JSON array with `target`, `gap`, `with` and `without` for each pair. Run `python3 scripts/practice-pilot.py blind pairs.json review.json key.json`. Give reviewers only `review.json`. Ask them to choose A, B or tie for relevance and flag answer or method leakage separately on each side. Lock judgments before joining the private key. Real student outcomes and blinded reviewer judgments still need to be collected.
