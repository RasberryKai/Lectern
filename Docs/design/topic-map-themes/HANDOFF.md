# Topic map: themes, and explanations per topic

Large maps get themes: headings that group topics in the list, so 80 topics become 11 rows. Explanation, example and sources move from the single skill (`Part` in code) up to the topic. Skills become a plain list.

Follow the Lectern design system: https://claude.ai/artifact/Qy1QgQHqu5tUtF2ZxWPBsX; map colours, radii and type to Theme.swift tokens.

## Boards (`boards/`, stills in `screens/`)
- `TopicMap.html`: interactive, open it first. Add `?start=source`, `?start=ai&exam` or `?dark` for the other states. The renderer script at the bottom is only for this file.
- `TopicMap-themes`: 80 real topics in 11 themes, one theme open.
- `TopicMap-lecture-page`: click a lecture and see only the pages this topic uses.
- `TopicMap-exam-ask-ai`: Focus next, practice material, Ask AI renaming a theme and moving a topic. Sources move below the example when the pane is open.
- `TopicMap-dark`, and `screens/TopicMap-hover-dark.png` for the hover.

Topics, skills and pages are real. Explanations, exam and slide pictures are sample content.

## Decisions (Kai, Dec 23)
- Themes group topics.
- Explanation, example and sources per topic, never per skill.
- Skills are plain text: no subtitle, no chevron, no click.
- Hovering a row in the list turns its text green (`Theme.accentText`).
- An open theme has a vertical line on the left that connects its topics (`.kids`, 1 px `Theme.borderStrong`, centred under the chevron).

## Behaviour (proposed by Claude, not confirmed point by point by Kai)
**Themes**
- Heading in the list only, no page. A click opens or closes it, one open at a time. The number counts its visible topics.
- From 20 visible topics. Smaller maps keep the plain "All topics" list, with the same row style.
- Kai confirmed “Group in the second pass.” After lecture extraction and splitting, one text-only module review identifies true duplicates and assigns surviving visible topics to themes of about 4 to 10. Every visible topic is in exactly one. Never append another sorting call to this review or resend PDFs for it.
- Validate merges and placements independently. Keep a valid merge if sorting fails. A separate text-only sort is reserved for legacy maps or unplaced topics on updates without extraction or reconciliation.
- Uploads only place new topics, in a fitting theme or a new one. They never rename or move existing ones. A theme without topics disappears.
- If sorting fails, keep the map, show the plain list and try again at the next update.
- Maps made before this feature are sorted once, when next opened.
- Ask AI can rename a theme and move topics between themes. One change card and one Undo for the whole turn. Keep the card after Undo with Undone and Redo. A new change clears the prior Redo.

**Topic page**
- One AI call when a topic is first opened writes explanation and example from all its pages, then saves them. Show the text as it arrives, as today.
- Write it again on the next opening if the topic's skills, pages or practice questions changed.
- One tile per lecture, most pages first. The tile says "12 pages", or "Page 72" for a single one. Practice material below.
- The page window has a button per page, previous and next, **Open in Prepare**, and "This page is used for" with the skills. So keep the pages per skill in the data.

**Search**
- Finds topics, skills and lecture names. Matching themes open. If the match is a skill or lecture, it shows in small text under the topic.

**Stays as on dev, not on the boards:** update notice with Undo and Got it, "Asked, but not in your lectures" at the end of the list, the hidden parts link, the "…" menu, Ask AI chats.

## Animation
Only the theme chevron: `.thm svg` in `css/topic-map.css`, 0 to 90°, 0.15 s ease. Reduce Motion: none. Hover changes at once.

## Code (dev bea621c)
- `Library/TopicMapScreen.swift`: list, topic page, page window. The part accordion goes. `Library/TopicController.swift`: explain a topic instead of a part.
- `LecternCore/Domain/TopicMap.swift`: themes belong in `Contents`, so Undo covers them. Explanation on `Topic`. Make new fields optional like `savedChats`, so saved maps still open without a schema upgrade. Old `Part.detail` must still decode, but is no longer shown.
- `LecternCore/AI/TopicMapPrompt.swift` and `TopicMapRunner.swift`: theme sorting, topic explanation, theme edits in Ask AI. `Persistence/ModuleWorkspaceStore.swift`: `saveExplanation`.
- Update sections 1, 2, 4 and 5 of `Docs/design/module-topic-map/TOPIC-MAP-RULES.md`. This handoff wins where they differ.

`css/topic-map.css` = this screen, `lectern-map.css` = shared topic map styles, `lectern-ds.css` = design system components, `tokens.json` + `lectern-tokens.css` = tokens.
