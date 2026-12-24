# Practice skill evidence

## Reviewing work

Open **Practice module**, **Practice topic**, a theme or a generated exercise, enter your steps and choose **Check**. A reliable local key takes priority. For an eligible written answer, Check sends the exercise, candidate rubrics, module instructions, current response and earlier unassisted work on this question to the displayed provider. Blank or assisted responses and questions that require the original page stay local. For a generated question the grader also receives the AI-generated solution and must verify it. Local answer keys, other attempts and PDFs are excluded. The separate worked-answer action still sends only the question and its stem.

The answer receives its own assessment and explanation even when no candidate skill applies. An uncertain answer is marked **Unable to assess**. Answer feedback lasts for this session. Only confirmed skill observations affect the ratings. Cancel a pending check or retry a failed one from the review area.

Review each proposed verdict and its quote. Leave a skill unassessed if the method or cause is unclear. **Confirm** accepts the reviewed skill rows. **Continue** advances after a manual review. Only finishing the last outstanding part saves the question. **Skip** discards every part of the current question. Revisions after viewing feedback and answers after a hint are assisted. Neither earns independent credit.

For example, with a price of 20, variable cost 12 and fixed costs 120, a learner might write “20 − 12 = 6” and then “120 / 6 = 20”. The margin is wrong. The break-even method is correct for that margin. A final “20” alone cannot establish either of those diagnoses.

## Ratings and scheduling

For each skill, use its latest session with confirmed, independent evidence. **Got it** fills the circle. Partial or mixed results fill half. A miss or no evidence leaves the circle empty. Hover or use VoiceOver to distinguish a miss from an untested skill. Unassessed, assisted, blank and skipped responses leave the last meaningful result in place.

The topic percentage averages the visible circles. For example, two full circles, one half and one empty give (1 + 1 + 0.5 + 0) ÷ 4 = 62.5%. A solid topic has every visible circle full. The theme bar counts solid and shaky topics, giving each topic equal width.

Review dates are separate. Scheduling keeps its existing session history and uses the worst independent result in each session. A miss is due immediately, a partial result after one day, and a success after three or fourteen days depending on prior practice.

A worksheet’s original owner and stable ID are preserved. Each written part has a separate rubric ID per candidate skill in its topic. A single legacy link does not prevent the learner from identifying a second demonstrated skill. Only explicit links and reviewed observations associate the worksheet with skills for future scheduling. A shared worksheet enters the queue once, at the earliest applicable due date.

## Prompts and compatibility

**Settings → Prompts** retains Card rules and has independent Question generation and Skill grading editors. Save a valid template or reset it to the built-in version. Both require `{{context}}` exactly once. Grading also requires `{{work}}`. Interpolation is single-pass. Module preferences, source restrictions, JSON contracts and validation remain in code.

From a Practice module recap, choose **Generate a practice question** for a separate follow-up. A pending question is resumable. The module queue itself stays local. The follow-up starts a new module session with a saved owning topic.

Topic practice, the skill action and the module recap each use one request per new exercise, including the worked solution, key and rubrics. A template change applies to future requests. It preserves existing questions and the three-per-inventory limit. The prompt encourages variety. Repeated questions and methods are accepted. Each rubric must cite a selected source and quote a distinct question step. The target skill must be included. The generated answer is not independently verified.

The workspace change is additive Codable data. No database migration or library rewrite is needed. Earlier attempts replay their original manual verdict for their original skill when unassisted work was present. Existing generated questions without rubric data use the original skill and question at runtime. Older versions can decode the original answer fields but cannot represent a split verdict. Use this build to interpret the new per-skill history.

## Testing in isolation

Run `swift test --filter 'Practice|TopicRound'`. To seed a newly acquired, empty [QA slot](QA-slots.md), set `LECTERN_EVIDENCE_QA_FIXTURE` to the slot’s private fixture path for `swift test --filter PracticeEvidenceTests/moduleEvidence`. Enter `20 - 12 = 6` and `120 / 6 = 20` on separate lines in the cost accounting worksheet. The offline provider can also generate a two-skill follow-up.

Use `./scripts/package-app.sh --skills-preview` for the isolated release bundle. It has its own preferences, Keychain service and storage at `~/Library/Application Support/Lectern Skills Preview/`. It skips legacy imports and omits the MCP helper. The regular package still uses the normal Lectern library. Do not use the regular package for isolated preview testing.
