# Ask AI: animation for reading the topic map

Ask AI has animations for reading slides, flashcards and the web, but none for the topic map. This adds one: a small outline where a theme opens and its topics appear line by line.

Follow the Lectern design system: https://claude.ai/artifact/Qy1QgQHqu5tUtF2ZxWPBsX; map colours, radii and type to Theme.swift tokens.

## Boards (`boards/`, each also as `-dark`)
- `Sidebar.html`: Ask AI, live. Reads the map, then the pages, then answers. The script at the bottom is only for the preview.
- `Spec.html`: the animation large and at real size, its timings, six still frames, and next to the existing animations.

## Animation (`css/lectern-map.css`: `.tm`, `.vl`, `.rw`, `vln`, `rwl`)
One loop is 2.4 s. Coordinates are on an 18 x 18 grid, drawn at 18 pt, all in `Theme.ai`. Lines are 1.4 wide with round caps.

| Part | Shape | Movement |
| --- | --- | --- |
| Theme | Square 4 x 4 at (1, 1), radius 1. Line y 3, x 7.5 to 16 | None, always visible |
| Vertical line | x 3, y 7 to 16, 50% opacity | Grows from the top 0 to 0.72 s, stays, shrinks back up 2.04 to 2.4 s, ease-in-out |
| Topics | Lines from x 6.5: y 8 to x 15, y 12 to x 12.5, y 16 to x 14 | Each grows from the left 0.19 to 0.72 s, stays, fades out 1.73 to 2.02 s, ease-out. Second line 0.22 s later, third 0.44 s later |

Reduce Motion: the complete outline, no movement.

## Text
1. While it reads the map: "Reading your topic map". Quiet line below: "80 topics in 12 themes", real counts of visible topics and themes. Without themes: "12 topics".
2. While it reads pages: "Reading 6 pages" with the slide animation, as today. The finished step says "Read your topic map".

## Decisions (Kai, Dec 24)
- The outline animation.

The texts and the count line are Claude's proposal. Kai has seen them on the boards but not confirmed them one by one.

## Code
- `Lecture/ChatWorkingIndicator.swift`: new case in `ChatWorkHint.Glyph`, drawn in `ActivityGlyph`. Its content sits in a 16 x 16 frame, this glyph needs the full 18 x 18.
- `Library/TopicAskPanel.swift`, `hint`: `.searching` shows "Searching your lectures" with the slide glyph today, and `.answering` shows "Searched your lectures" as done. Replace both.
- `.searching` is one AI call that reads the map and picks the pages, so it stays one step.
- Only Ask AI on the topic map screen reads the map. The chat in a lecture has no access to it, so nothing changes there.
- Nothing under `Design/` changes.
