# Practice question types

Practice shows every answer as a text box today. This gives each kind of question its own input: options, number fields, tables, journal entries, matching, ordering. Only the answer area between the prompt and the result changes. The card, grading buttons, skill row and recap on dev stay as they are.

Follow the Lectern design system: https://claude.ai/artifact/Qy1QgQHqu5tUtF2ZxWPBsX; map colours, radii and type to Theme.swift tokens.

## Boards (`boards/`, stills in `screens/`)
`Questions.html` is interactive, open it first: `?type=several`, `&start=checked`, `&light`. Its script and sample questions are not for the app. Every type also has `<name>`, `<name>-checked` and `<name>-checked-light`.

| Board | Input | Existing model | Checked by |
|---|---|---|---|
| `1-written-answer` | text box, as today | `.written` | AI |
| `1-calculation` | text box + formula preview, as today | `.written` | AI |
| `1-true-false-reason` | True / False + text box | new | AI |
| `2-choice-one` | radio rows | `SolveChoice` | Lectern |
| `2-choice-several` | checkbox rows, "None of these" clears the rest | `SolveChoice`, `multiple`, `noneReason` | Lectern |
| `2-true-false` | one True / False pair per statement | `.matching`, columns True, False | Lectern |
| `3-numbers` | one field per value, unit in the label | `SolveInput` number | Lectern |
| `3-blanks` | fields inside the sentence | `SolveInput` term | Lectern |
| `3-table` | number grid with row labels | `SolveGrid` | Lectern |
| `3-journal-entry` | account, debit, credit; lines in any order | `SolveGrid`, `rowOrderMatters` false | Lectern |
| `4-matching` | one menu per item, answers reusable | `SolveGrid` with `options` | Lectern |
| `4-order` | drag or arrows | `SolveOrder`, `SolveOrderingView` | Lectern |
| `4-case` | case panel, any type per part | several parts, as today | per part |

## Behaviour
- **Check** is off while nothing is entered. "Checked by Lectern" is instant and makes no AI call, so hide the "Check sends…" line there.
- **Marks**: right = green outline, wrong = red outline. The right value stands next to a wrong field, or under a table cell. Choices: a wrong pick says Wrong, a right one you left out is dashed and says Missed, both with their reason. Order: "Belongs at 4".
- **Result**: all right = Correct, some = Partly correct, none = Incorrect. Then how many are right and the explanation that came with the question. Several answers: at least one right pick = Partly correct.
- **Grading** stays Got it / Missed. Correct suggests Got it, Partly correct and Incorrect suggest Missed. Dev suggests nothing for a partly right key today (`picks`).
- **Forgiving**: €, spaces and thousands separators are ignored in numbers. One typo is fine in a blank. Empty debit and credit cells are neutral.
- Values keep their place after Check. Long content scrolls inside the card.

## Animation
None on these boards; states change at once. Dragging in Put in order keeps the 0.18 s ease-out of `SolveOrderingView`.

## Code (dev 6924e7c, read, not run)
- `PracticeVariantRunner.swift`: `VariantAnswer.Kind` is only number, date, written, and the prompt puts options into the question text. The AI must return the input and its key as data, per part. Validate with `SolveCaseContent.checkedContent`. The module's exam rules still choose the format.
- `PracticeVariant.swift`: `task` always sets `.written`. Store the input as a new optional property; a new `Kind` case would stop older builds from reading the library.
- `PracticeSession.swift`: `generated` skips the local check (`marks: []`), so use `Feedback.deterministic`. That sends terms to manual review and rejects empty cells, and gives choices and order one mark in total. Partly correct needs marks per option and position. `blank` returns `order.items` unshuffled.
- `PracticeEvidence.swift`: `valid(for:)` refuses skill rows on any field except `.written`, so a generated choice question would fail to save. Allow them, and fill the rows from the local result.
- `PracticeGrading.swift`: `PracticeSubmission` drops `.choice` and `.order`. True or false with a reason must send the pick.
- `SolveCard.swift`: `SolveTermCloze` allows one blank, the board has two. `SolveInput.isValid` refuses an empty key, which debit and credit need.
- `PracticeFields.swift`: restyle to the boards; don't embed `SolveExerciseView`, it brings its own prompt, buttons and result. `PracticeReview.swift`: show the question's own explanation instead of "matches the key".

## Build order (suggested)
1. AI-written: multiple choice, true or false, numbers. 2. Table, journal entry. 3. Blanks, matching, order, true or false with a reason. 4. Uploaded exercises.

## Defaults, not decided by Kai (mention them when you hand over)
1. A question with an invalid key is written again, never shown as a text box without saying so.
2. Uploaded exercises stay text boxes until step 4. Their key comes from the sheet's solution. Without one, the AI checks as today.
3. Accepted synonyms for blanks and account names are part of the key.
4. Drawing graphs is left out.
5. A partly right answer suggests Missed; the student can change it.

## Test
Each type right, partly right, wrong and empty; Try again; light and dark; narrow window; keyboard only. A case mixing types. Live provider: a module whose exam rules say multiple choice only. Save, reopen, and open a library saved by the current dev build.
