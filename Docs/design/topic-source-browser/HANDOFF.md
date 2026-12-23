# Topic map: browse a topic's sources

One window to go through every source of a topic: lecture slides, other material, exam questions and exercises. Arrow keys move between pages and sources. It replaces the current page window (`TopicPageWindow`).

Follow the Lectern design system: https://claude.ai/artifact/Qy1QgQHqu5tUtF2ZxWPBsX; map colours, radii and type to Theme.swift tokens.

## Boards (`boards/`, stills in `screens/`)
- `TopicMap.html`: interactive, open it first and try the arrow keys. `?start=source|question|exercise|choice` opens a state, `&dark` is dark mode. The renderer script is only for this file.
- `Topic-page`: source tiles, one per file.
- `Source-lecture`, `Source-lecture-dark`: a slide, with text below.
- `Source-exam-question`, `Source-exercise`, `Source-exercise-dark`, `Source-multiple-choice`: practice questions, no text below.

Topics, skills and lecture page numbers are real. Slide pictures, page sentences, summary, tutorials and exam are samples.

## Decisions (Kai, Dec 23)
- Step through a lecture's related slides and switch between lectures and practice material, with the arrow keys.
- No text under a practice question. Show only number, type and marks, in the header. The page gets the full height.

## Behaviour (proposed by Claude, seen by Kai in the design)
**Topic page**
- One tile per practice file instead of one per question: "Question 2", "Questions 2, 5" or "Questions 1–3". Lectures and other material stay as they are.
- A tile opens the window on that source's first page.

**Window**
- Top left: all sources, grouped as Lectures, Other material, Practice material, in the order of the tiles. Empty groups are hidden.
- Below: thumbnails of the open source, only pages this topic uses. Practice files get one thumbnail per question, even if two share a page.
- ← → go through the pages and run on into the next or previous source. The counter ("3 of 23") counts all sources. They stop at both ends, as do the ‹ › buttons.
- ↑ ↓ switch the source and return to the page last seen there. This memory lasts while the topic is open.
- Keep the selected thumbnail in view. Esc closes.
- Lectures have **Open in Prepare**. Other files have **Open PDF**, which shows the whole file as today, with the way back.

**Below a slide or a page of other material**
- **On this page**: one AI sentence on what the page adds.
- **Used for**: the skills that cite this page.
- **Practise it**: practice questions that share a skill with this page, grouped by file. A click opens the question. No AI. Hide it if there are none.

**Page sentences**
- Written in the same AI call as the topic explanation and saved with it. No extra call. Put them last in the answer, so the explanation still streams first.
- Explanations saved before this feature have none: hide "On this page" there. Don't rewrite them for this.
- If sentences are missing or name an unknown page, drop those and keep the explanation.

## Animation
None. Pages, sources and hover change at once. The theme chevron stays as built.

## Code (dev 24b0e04)
- `Library/TopicPageWindow.swift`: the window. `PagePreview` holds one source today and needs all of the topic's sources plus the selected page. `TopicPageButtons` goes.
- `Library/TopicMapScreen.swift`: `topicPage` (tiles), `practiceSource`, `show`, and the sheet size: 94% × 90% of the screen instead of 75% × 82%. `practiceSource` is also used by "Asked, but not in your lectures": that list keeps one tile per question and opens the window with only that question.
- `LecternCore/Domain/TopicMap.swift`: page sentences on `Explanation`, as an optional field so saved maps still open without a schema upgrade.
- `LecternCore/AI/TopicMapPrompt.swift` (`explain`, `explanation`) and `TopicMapRunner.swift` (`explainTopic`): attached PDF pages are renumbered, so map each sentence back to its file and page.
- `PDFView` takes arrow keys itself. The window must get them first, except while the full PDF is open.
- Load PDFs and thumbnails off the main thread and only when needed. A topic can have dozens of pages.

Where this differs from `Docs/design/topic-map-themes/`, this handoff wins.

`css/topic-map.css` = this screen (window from `.br` to `.det`), `lectern-map.css` = shared topic map styles, `lectern-ds.css` = design system components, `tokens.json` + `lectern-tokens.css` = tokens.
