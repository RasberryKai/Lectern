# Practice skill evidence

## Reviewing work

Open **Practice module**, **Practice topic**, a theme or a generated exercise. Known structured answers are checked locally. For other answers, use the configured AI provider. Opening an exercise without a reference starts one background solution request for its visible parts. This request contains no learner work. Switching parts shares that request. An early **Check** waits for the model solution before grading. **Check** sends the task, reference, candidate rubrics, module instructions, response and relevant earlier steps. When needed, both requests include a PDF excerpt for the question and its figures. Reference answers and feedback stay in this session.

Each answer receives a result even when no skill applies. Confirm one proposed skill by pressing Return or choosing **Got it** or **Missed**. For several skills, review the pairs before **Continue**. **Try again** keeps the answer. Success after a retry does not increase the level. An uncertain result or timeout allows continuing without a grade. Use the letter buttons to move between parts in either direction. A switch cancels an unfinished check and keeps the draft. Completed checks stay visible when you return. The progress bar and **Skills this run** use confirmed work. A confirmed answer remains in effect until a replacement is confirmed.

**Skip question** advances to the next exercise. It saves the confirmed parts together once, including a confirmed part you are revisiting. **End session** keeps the same results. Drafts and unconfirmed checks add no grades. **Continue without a grade** moves past just the current part.

For example, with a price of 20, variable cost 12 and fixed costs 120, a learner might write “20 − 12 = 6” and then “120 / 6 = 20”. The margin is wrong. The break-even method is correct for that margin. A final “20” alone cannot establish either of those diagnoses.

## Ratings and scheduling

Each independent session changes a skill by at most one level, from Not yet to Shaky to Solid. A miss prevails across the session and moves the level down. A partial result or a successful retry leaves the level unchanged. Two good sessions are required for Solid. Unassessed, assisted, blank and skipped responses add no evidence. The map percentage averages the visible circle fills. The recap counts fully solid skills and shows the change from the beginning of this run. Review dates follow the existing scheduling rules.

A worksheet’s original owner and stable ID are preserved. Each written part has a separate rubric ID per candidate skill in its topic. A single legacy link does not prevent the learner from identifying a second demonstrated skill. Only explicit links and reviewed observations associate the worksheet with skills for future scheduling. A shared worksheet enters the queue once, at the earliest applicable due date.

## Prompts and compatibility

**Settings → Prompts** retains Card rules and has independent Question generation and Skill grading editors. Save a valid template or reset it to the built-in version. Both require `{{context}}` exactly once. Grading also requires `{{work}}`. Interpolation is single-pass. Module preferences, source restrictions, JSON contracts and validation remain in code.

From a Practice module recap, choose **Practice more** for another local set or, once all worksheets have been attempted, a separate AI follow-up. A pending question is resumable. The module queue itself stays local. The follow-up starts a new module session with a saved owning topic.

Topic practice, the skill action and the module recap each use one request per new exercise, including the worked solution, key and rubrics. A template change applies to future requests. It preserves existing questions and the three-per-inventory limit. The prompt encourages variety. Repeated questions and methods are accepted. Each rubric must cite a selected source and quote a distinct question step. The target skill must be included. The generated answer is not independently verified.

The workspace change is additive Codable data. No database migration or library rewrite is needed. Earlier attempts replay their original manual verdict for their original skill when unassisted work was present. Existing generated questions without rubric data use the original skill and question at runtime. Older versions can decode the original answer fields but cannot represent a split verdict. Use this build to interpret the new per-skill history.

## Testing in isolation

Run `swift test --filter 'Practice|TopicRound'`. To seed a newly acquired, empty [QA slot](QA-slots.md), set `LECTERN_EVIDENCE_QA_FIXTURE` to the slot’s private fixture path for `swift test --filter PracticeEvidenceTests/moduleEvidence`. Enter `20 - 12 = 6` and `120 / 6 = 20` on separate lines in the cost accounting worksheet. The offline provider can also generate a two-skill follow-up.

Use `./scripts/package-app.sh --practice-preview` for the isolated practice screen bundle. It has its own preferences, Keychain service and storage at `~/Library/Application Support/Lectern Practice Screen Preview/`. It skips legacy imports and omits the MCP helper. The regular package still uses the normal Lectern library. Do not use the regular package for isolated preview testing.
