# Topic map: loading animations

Two waiting animations. While the topic map is generated, a small viewer in the module page's "Topic map" row scans slides, then sorts topics into themes. While a topic's explanation is written, a beam scans the pages it is based on, replacing the plain "Reading…".

Follow the Lectern design system: https://claude.ai/artifact/Qy1QgQHqu5tUtF2ZxWPBsX; map colours, radii and type to Theme.swift tokens.

## Boards (`boards/`, stills in `screens/`)
- `Generating-topic-map.html`: module page, from the first lecture to "Open topic map".
- `Topic-explanation.html`: topic page, from scanning to the finished text.

Both play in a loop. Add `?dark` for dark mode, `?t=5` to freeze at 5 seconds. Reduce Motion in the system settings shows the still states.

**The motion is not in CSS keyframes.** In each board, `frame(t)` returns every position, opacity and colour at `t` seconds. Port that to `TimelineView(.animation)` with `Canvas` or plain views. `cl` = clamp 0 to 1, `io` = smoothstep, `out` = ease-out cubic.

## 1. Generating the map (`Generating-topic-map.html`)
Viewer: 96 × 60 slide with two sheets behind it, 36 px left of the text. `Theme.ai` beam, 2 px.

| Step | Timing |
|---|---|
| Beam crosses one slide | 0.91 s, linear, fades in and out over the first and last 6 % |
| Next slide: old one moves 16 px left and fades, next one comes up from the stack | 0.33 s, smoothstep, 1.27 s per slide in total |
| All lectures read: slide fades into 8 topic lines | 0.3 s |
| Lines swap places, moving ones in `Theme.ai` | every 0.85 s, 0.5 s per swap, smoothstep |
| Lines settle into two themes with a vertical line each | 0.6 s, smoothstep |
| Done: viewer fades and folds away, button appears | fade 0.2 s, width 0.3 s, smoothstep |

- The board squeezes a lecture into 1.9 s. In the app, keep scanning the current lecture's slides until it is read, and keep swapping lines until the map is ready. Then settle and fold away.
- Text while reading: "Reading Psych 3. 13 topics so far. You can keep working." While sorting: "Merging duplicates and sorting 80 topics into themes. You can keep working."
- Progress bar and Stop stay as they are.

## 2. Writing the explanation (`Topic-explanation.html`)
Up to 6 pages per row, 113 px wide, 8.4 px apart, in the 720 px text column.

| Step | Timing |
|---|---|
| Pages slide in from 14 px right | 0.35 s, ease-out cubic, 0.025 s apart |
| Beam crosses the row | starts at 0.4 s, 2.2 s, linear |
| Page under the beam rises 3 px, border and content turn `Theme.ai` | follows the beam's distance, no own timer |
| Row leaves 6 px upwards, next 6 pages follow | 0.22 s, smoothstep, 0.02 s apart, 3.2 s per row in total |
| First text arrives: pages and status line fade out | 0.2 s |
| Text streams in with a `Theme.ai` caret, 7 × 14 px | caret pulses once per second, opacity 1 to 0.25 |

- Repeat the rows until the first text arrives, whenever that is. The board's 9.6 s wait and its typing speed are samples.
- Status line: "Reading 16 pages from OB 2, OB 3 and OB 4".
- The caret goes when the text is complete. A saved explanation shows at once, without animation.

## Decisions (Kai, Dec 23)
- Map: the small viewer in the row, with scanning and then sorting.
- Explanation: only the slide scan. The lecture tiles on the right are never highlighted, and no text comes out of the slides.

## Reduce Motion
No beam and no movement. Map: one still slide per lecture, then the finished theme lines. Explanation: still pages, then the text. See `stills()` and the `still` branches.

## Code
- `Library/TopicController.swift`, `TopicMapLine`: viewer and texts.
- `Library/TopicMapScreen.swift`, `TopicExplanation`: replaces `Text("Reading…")`, adds the caret. Error state stays.
- `LecternCore/AI/TopicMapRunner.swift`, `generateMap`: progress only sends name, done and total. It also needs the current lecture's ID (for its slides) and the number of topics so far. The call with an empty name marks the start of sorting.
- Use real slide thumbnails (`PDF/SlideImages.swift` already renders them), loaded off the main thread. The drawn slides in the boards are placeholders. For the lit page, tint only the border and leave the thumbnail's own colours.
- Stop the timeline when the view is hidden or the work ends.
