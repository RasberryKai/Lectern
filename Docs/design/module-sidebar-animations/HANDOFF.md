# Module sidebar: animations for what the AI is doing

Ask AI on the module page always shows "Checking your module", whatever the AI does. It should show the real step, in the same block as the other Ask AI sidebars.

Follow the Lectern design system: https://claude.ai/artifact/Qy1QgQHqu5tUtF2ZxWPBsX; map colours, radii and type to Theme.swift tokens.

## Boards (`boards/`, each also as `-dark`)
- `Spec.html`: the four steps large and at real size, the three cases of step 3, still frames of the two new animations.
- `Sidebar.html`: the sidebar live, one step after the other. The order and the times are only for the preview.

## The four steps
| # | Title, then finished text | Animation | Line below or chips | Shown when the AI calls |
| --- | --- | --- | --- | --- |
| 1 | Reading your module overview, Read your module overview | **New**, `.mo` | "9 of 12 lectures added". Without a planned number: "9 lectures added" | `list_lectures`, `get_module_settings` |
| 2 | Searching your sources, Searched your sources | **New**, `.se` | The ideas it searches for, in quotes: `idea` in the call. One line, cut off with … | `search_sources` |
| 3 | Reading your lectures and flashcards, Read … | **Existing** `.slides` and `.deck`, taking turns, `.both` | Chips with the lecture, "L3", newest last and blue, at most 4 | `read_lecture`, `read_source` |
| 4 | Reading your topic map, Read your topic map | **Existing** `.topicMap`, unchanged | "80 topics in 12 themes", as today | `list_themes`, `list_topics`, `list_skills` |

Step 3 only names what is really read. Only slides: "Reading your lectures" with `.slides`. Only cards: "Reading your flashcards" with `.deck`. `content` in `read_lecture` says which; in `read_source` the refs do ("L3 S4" is a slide, "L3 C12" a card).

## New animations (`css/lectern-module.css`)
18 x 18 grid, drawn at 18 pt, only `Theme.ai`. Lines 1.4 wide, round caps.
- **Module overview**, `slot`, 2.4 s: nine 4 x 4 squares, radius 1, at 1, 7 and 13. From 25% to full opacity in 0.24 s, full until 1.32 s, back to 25% by 1.68 s, ease-out. Each square starts 0.12 s after the one before, row by row.
- **Searching**, `lens` and `back`, 2.8 s, ease-in-out: four lines from x 1, at y 2, 6, 10, 14, to x 17, 12, 16, 10, at 35% opacity. A lens (radius 3.8, handle from 2.9 to 4.9 diagonally) is filled with the background and shows the lines inside at full opacity. Its centre goes (5, 4), (12, 4), (5, 12), (12, 12) and back: 0 to 0.22 s rest, there at 1.06, 1.51, 2.35 s, rest until 2.58 s.
- **Taking turns** in step 3, 5.8 s: one slide scan (2.6 s), then two card fans (1.6 s each), 0.2 s crossfade. Each starts at rest.
- Every animation starts from its beginning when its step appears, like `TopicMapGlyph`. Reduce Motion: all squares full; lens still at (12, 12); step 3 shows the slide.

## Rules
- A step appears only when the AI really makes the call, never by a timer. Any order, any number, some may never come.
- A step stays until the next one starts. The same step again doesn't restart the animation, it only updates the line or chips.
- Before the first call: "Thinking about your question" with the logo. When the answer starts: "Writing the answer". Both exist. "Checking your module" goes.
- `propose_…` calls change nothing on screen. Without a topic map, step 4 never shows.

## Decisions
Kai named the four steps. The new animations, exact texts, lines and chips are Claude's proposal.

## Code
- The steps don't reach the sidebar yet. `moduleRequest` (`AI/ModuleIntelligence.swift`) drops every event except live text, and `askMap` (`AI/TopicMapRunner.swift`) only reports `.searching` for the module. Pass the activity on through `progress`.
- Map and module tools report nothing in any provider: `ChatSourceProgressTracker` (Claude) skips them, and `CodexCLIProvider` and `MessagesAPIProvider` answer them before the `stage` call. `search_sources`, `read_lecture` and `read_source` do report, but without the idea, lecture or content.
- `Library/TopicAskPanel.swift`, `hint`: replace the fixed text for `overview`. The topic map screen stays as it is.
- `Lecture/ChatWorkingIndicator.swift`: new cases in `ChatWorkHint.Glyph`, drawn at the full 18 x 18 like `.topicMap`.
- The lecture chat shows the slide animation while it searches sources. Use the new search animation there too, so searching looks the same everywhere; its texts stay.
- Nothing under `Design/` changes.
