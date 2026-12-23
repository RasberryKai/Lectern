# Topic map: how it works


The map grows with every upload and never undoes your own changes. Uploads and Ask AI change it through the same tool, so there is one set of rules and one Undo.

## 1. Themes, topics and skills

- **Themes** are collapsible headings for maps with at least 20 visible topics. They only organise the list. A topic keeps its identity, skills and sources when it moves.

- **Topic** = something you can do, like “Recognise revenue”. Not a lecture or a chapter. 3 to 8 parts.
- **Skill** (called a part in storage) = the smallest thing one exam question can test, like “Split the price of a bundle”.
- **Not a part:** company stories, examples, and definitions you only learn by heart. Those are flashcards.
- Every part points to at least one real page.

## 2. When you upload a lecture

1. The AI reads selected lectures and saves each reading for reuse. It sees the current topic count and tries existing topics first. Aim for about 25 topics per module and at most 2–3 new topics per lecture. Keep all testable material even if that means more topics. Existing maps are never reorganised just to hit the target.
2. It compares that list with the map and takes the first row that fits:

| What it finds | What happens |
| --- | --- |
| Already a part | The page is added as another source |
| New, fits a topic | New part in that topic |
| New, fits no topic | New topic |
| A topic now has more than 8 parts | The AI groups related parts and names the new topic for the whole group. The original keeps its name. If grouping fails, use the original name plus “ 2” |
| Not sure if it is the same | Stays separate, you can merge it in chat |

3. A text-only review checks for true duplicates across the module. One existing identity can absorb new equivalents and their citations. Independently testable operations stay separate, even with shared vocabulary. Invalid proposals leave the first pass intact.
4. In that same text-only review, sort surviving topics by name into themes of roughly 4–10. Place only unassigned topics. Leave established names and placements alone. Old large maps get sorted on first opening. If sorting fails, show the full flat list and retry on the next update.
5. The info box shows what changed, with one Undo.

- An upload never merges two published identities. It never splits or moves anything you changed yourself.
- Several files dropped together count as one update.
- **Generate topic map** opens a lecture picker. Pick at least one active lecture with slides. New uploads are included by default.
- **Choose lectures…** leaves lectures out without an AI call. The same rules as deleting a lecture apply to their pages. Undo restores ticks, readings and pages together. Ticking a lecture again can reuse its reading.
- **Delete topic map** removes the map, edits, explanations, chats and reading cache. Lectures, ticks, cards and practice material stay. Automatic updates pause until a new map is saved. Undo survives restart, Stop and failed generation. A fresh generation reads all selected lectures again and can reuse its own partial readings after Stop.
- If you delete a lecture, its pages go. A part with no page left goes too, unless an exam asks it or you edited it.

**With your lectures** (from the first 8 pages of FS 2 and FS 3; the exam row is made up):

| Upload | Map afterwards |
| --- | --- |
| FS 2 | 4 topics: Read an income statement · Recognise revenue · Turn costs into expenses · Judge profit |
| FS 3 | 2 new topics: Put an asset on the balance sheet · Write an asset down. “Match costs to revenue” from FS 2 gets FS 3, p. 5 as a second source |
| Old exam | No new topic. “Compare depreciation methods” is marked as asked, type Calculation |

## 3. When you upload extra material

It goes into **Practice material** on the module page. The AI proposes one of three types and you can correct it. Lectures remain the source of testable skills. Only the active file shows a moving bar. The batch counter reports actual completed and saved files.

| Type | What it does to the map |
| --- | --- |
| Exam (old or mock) | Marks parts as asked, sets their question type, moves their topics up |
| Exercises (tutorials, sheets) | Adds itself as a source and gives the example. Does not count as asked |
| Other (summaries, mind maps, student notes) | Page notes inform lecture extraction and the text-only review. Relevant pages appear under Other material and can clarify the topic explanation. They never count as exam questions or lectures. |

Each PDF is saved with its reading. Changing between questions and Other reads the stored PDF once if the required index is missing. Switching back reuses it. Removing or relabelling material drops obsolete links and invalidates affected explanations.

Exam questions that no lecture covers go into one list at the bottom, “Asked, but not in your lectures”. An old exam from another professor then can’t mess up your topics.

## 4. How it looks

- Search topics, skills and lecture names on the left. Search opens matching themes and shows matching skills or lectures below the title. Outside search, one theme opens at a time.
- Topics follow lecture order. **Focus next** appears once an exam is uploaded and shows the most asked topics.
- No progress squares until Practice exists, because nothing could fill them yet.
- Opening a topic streams one concise explanation and worked example from its pages, then saves them. Changes to skills, pages or linked practice questions invalidate the text. Legacy skill explanations stay in storage. Skills are plain text.
- Each lecture has one tile, most cited pages first. Step through just those pages, see the skills that use each and open it in Prepare. Practice material follows lectures. With Ask AI open, sources follow the example above the skills.

## 5. How Ask AI changes it

| Tool | Does | Status |
| --- | --- | --- |
| Read map | Themes, topics, parts and their sources | New |
| Search and read material | Finds the pages behind a part | Exists for lectures, add extra material |
| Change map | Rename a theme, move a topic between themes, add, rename, move, split, merge, hide, pin, question type | New, also used by uploads |

- One message = one change with one Undo. The same card offers Redo until a new action replaces it. No approve step.
- Before it adds or splits, the AI has to read the pages. The app refuses a part without a real page.
- It can hide, but not delete.

## 6. Test

Adding FS 1 to FS 6 one by one should give nearly the same map as adding them all at once.
