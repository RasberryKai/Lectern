# Topic map: delete it, leave lectures out, make better ones

The student can throw a topic map away and generate a new one, and choose which lectures go into it. Two fixes to generation belong in the same PR, because a regenerated map would otherwise be as bad as the old one.

Follow the Lectern design system: https://claude.ai/artifact/Qy1QgQHqu5tUtF2ZxWPBsX; map colours, radii and type to Theme.swift tokens.

Clickable version: https://claude.ai/artifact/VEu4NULYFLC9ducm5EHNgE. `boards/*.html` are its states, static; `screens/*.png` are stills. Topic names come from a real map. Other lecture names, slide counts and topics per lecture are sample data. "Psych Mythbusters" stands for any lecture left out.

## Boards (dark; 1, 2, 3 and 7 also `-light`)
- `1-options`: new "…" button left of Ask AI, with **Choose lectures…** and **Delete topic map**.
- `2-deleted`: back on the module page, "You deleted the topic map. Undo".
- `3-generate`: **Generate topic map** opens the lecture list first. The button counts the ticked lectures.
- `4-generating`: as today, but only ticked lectures are read and counted.
- `5-ready`: "from 12 of 13 lectures" when some are left out.
- `6-choose`: same list on an existing map. The line bottom left says what will happen. Update is off until something changes.
- `7-left-out`: the green info box with Undo and Got it.
- `8-reading`: a lecture was ticked again and is being read. The map stays usable.

## Behaviour
- **Delete** has no confirmation. It takes the topics, the student's edits, explanations and map chats. Lectures, cards, practice material and ticks stay.
- **Undo delete** restores all of it, also after a restart, after Stop and after a failed generation. It ends when the new map is saved.
- Delete also clears the saved readings (`ModuleWorkspace.cache`), so the new map reads every ticked lecture again. Stopping and generating again may reuse what the new run has already read.
- **Leaving a lecture out** needs no AI. Treat it like a removed lecture (`removeLecture`, then `prune`): edited parts and parts an exam asks stay. Ticking it again may use its saved reading.
- **Undo** there restores ticks, topics and pages together. `acknowledgeMap` drops pages whose reading is gone, so the readings have to come back too.
- All lectures are ticked at first and new uploads are ticked. At least one must stay ticked. Archived lectures and lectures without slides are not listed.
- Automatic updates never read a lecture that is left out, and never create a map after a delete.
- Save ticks and the deleted map as optional fields, so existing libraries still open.

## Better maps
- **Fewer topics.** A real module got about 113. Aim for about 25 per module: tell the AI the target and how many topics exist, add at most 2 to 3 per lecture, and use existing topics first. It is a target: never drop content or fail because of it.
- **Names that fit.** When a topic passes 8 parts, `TopicMap.perform` moves the last 3 and names the new topic after the newest part. Instead, let the AI choose which parts belong together and name the new topic after all of them. The old topic keeps its name, and topics the student edited are not split. If that request fails, use the old title plus " 2".
- Existing maps stay as they are until regenerated. Update `Docs/design/module-topic-map/TOPIC-MAP-RULES.md` to match.

## Animations
None new. The progress fill keeps its 0.15 s ease-out (Reduce Motion: none).

## Code
`TopicMapScreen` ("…" menu, info box), `TopicMapLine` and `TopicController` (deleted state, list before generating), a new lecture list sheet, `ModuleWorkspace`, `ModuleWorkspaceStore`, `TopicMapRunner`, `TopicMapPrompt`, `TopicMap`. Checkbox: same look as the ones in Flashcards and Sources.

## Test
Delete, undo and restart. Leave out and undo with an edited part. A split topic's name fits its parts. Then regenerate a real module and report the number of topics.
