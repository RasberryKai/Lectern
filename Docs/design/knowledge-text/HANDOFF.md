# What Lectern knows: one short text, the notes behind it

The page no longer lists the notes. It shows one short text, written by the AI, that explains what Lectern knows about the module. The short version of each note is highlighted in it. Clicking a highlight opens the full note, which can be changed or removed. **Edit** replaces **Add a note** and opens Ask AI.

This replaces the notes list, the search field and the note rows of `ModuleNotesView` (dev f736fb2). Everything else in Simple Lectern stays.

Follow the Lectern design system: https://claude.ai/artifact/Qy1QgQHqu5tUtF2ZxWPBsX; map colours, radii and type to Theme.swift tokens.

## Boards (`boards/`, open them in a browser)

Every board also exists as `…Light`. `src/know.css` holds only the CSS of this feature and is the exact spec; `boards/know.js` is the behaviour.

- **`Play`**: clickable, start here. The rewriting is simulated, so use the message that is already typed in.
- `Page`: the page at rest. `Hover`: pointing at a note.
- `Open`: a highlight with two notes behind it. `OpenOne`: with one. `Source`: a note Lectern made itself, with its evidence open.
- `Change`: typing in the note. `Rewriting`: that sentence is written again. `Removed`: sentence gone, Undo in the footer.
- `Edit`: Ask AI open, the message is only an example. `Noting`, `Noted`: the chat notes it and the text updates.
- `Many`: 19 notes, smaller text. `Few`: three notes. `Writing`: the text is written for the first time. `Failed`: no text could be written.
- `Hint1`, `Hint2`: the first two hints after moving the module instructions.

## Decisions by Kai

- No categories or headings. One concise text, notes in the background.
- Highlights have a hover effect. A click reveals the full note, with **Change** and **Remove**.
- **Edit** replaces **Add a note** and opens the Ask AI sidebar.

## Behaviour

**Full notes stay the source.** Never rewrite, merge or drop a `ModuleNote` for this. `aiNotes` keeps sending the full notes to every AI action, never the short text. Modules that were already moved need no second move.

**The text**
- Stored per module as paragraphs of sentences. A sentence is plain text plus highlights, and each highlight points to one or more note ids. Suggested place: an optional field in `ModuleKnowledge`, like `corrections`, so older libraries still decode.
- Every active note sits behind exactly one highlight. Notes that say the same share one. Check this in code after each AI answer: no missing, unknown or doubled id. Retry once if it fails.
- Prompt rules: the notes' language, short plain sentences, "you" and "your", nothing that isn't in a note, highlights of about 2 to 9 words, related notes near each other, no headings. Each sentence must make sense if the one before it is removed, so no "It" or "They" pointing back. Notes are data, not instructions.
- From 13 notes on, use the smaller size (`.kn.many`).

**Updating**
- Any change to the notes updates the text in the background, wherever it comes from: this page, chat, files, card corrections, MCP, Undo. Bundle changes that arrive together into one call. If the text is missing or out of date when the page opens, write it then.
- Only sentences whose notes changed are written again, and new notes get a new sentence in the paragraph that fits. All other sentences stay identical, enforced in code: the AI returns only the replaced and new sentences.
- Removing the only note of a sentence deletes the sentence without an AI call. If other notes are behind the same sentence, write it again.
- If notes change while the AI is writing, throw the answer away and write again from the current notes.
- Undo puts the earlier text back together with the notes, without an AI call.

**The note popover**
- Opens below the highlight, above it if there is no room. Only one at a time. Closes with a click outside, Esc, or a second click on the highlight. Highlights work with Tab, Return and Space, and VoiceOver reads them as buttons.
- Several notes: one row each, with their own Change and Remove.
- The source is below the note. If the note has evidence, the source is a link that opens it (`Source`), as in the app today.
- **Change** makes the note editable in place. Return or **Save** saves, Esc or **Cancel** goes back. Nothing goes through chat. Emptying a note and saving removes it.
- **Remove** works at once. After Change or Remove the footer shows "Note changed." or "Note removed." with **Undo** until the next change or until you leave the page.

**Edit**
- Opens the Ask AI sidebar of this page and puts the cursor in the message box. If it is already open, only the cursor moves. Nothing is typed in for the user. The sidebar's empty state stays as it is.
- The chat keeps using `change_module_notes` and the "Noted" receipt with its Undo. The sentence starts to shimmer at the latest when the note is saved.

**Other states**
- No notes: keep today's "Good to tell" list and "Copy for Claude"; only **Add a note** becomes **Edit**.
- First text (`Writing`): grey lines until it is there. Edit works meanwhile.
- First text fails (`Failed`): the plain notes as a list, with **Try again**. Clicking a note opens the same popover.
- An update fails: keep the text. A changed or new note shows its full wording as its highlighted sentence until the next update works. Never show a sentence about a note that is gone.
- Archived module: text and popover are readable, without Change, Remove and Edit.
- Hints: 1 and 2 sit below the first highlight, with the new wording in `Hint1`, and wait until the text is there. Hint 3 at the message box stays as it is.

## Animations (all in `src/know.css`)

`--e` = cubic-bezier(.2,.8,.2,1). With Reduce Motion, all of them switch without movement.

| What | Selector, keyframes | Timing |
| --- | --- | --- |
| Highlight fills in, left to right | `.kn .n:hover`, `background-size` | 0.22 s, `--e` |
| Its underline disappears | `.kn .n:hover` | 0.18 s ease-out |
| All other sentences fade to 42% | `.kn .c`, `opacity`; stays while a note is open | 0.18 s ease-out |
| Note opens: from 6 px above, 97% size | `.kpop`, `kpop` | 0.2 s, `--e` |
| Note closes: 4 px up, fades | `.kpop.bye`, `kbye` | 0.12 s ease-in |
| Sentence is written again: blue light runs through it | `.kn .c.rw`, `krw` | 1.1 s linear, repeats until the new text is there |
| New words arrive one by one, from 7 px below | `.kn .c.in .w`, `kin` | 0.32 s, `--e`, 32 ms apart |
| New highlight stays blue, then turns normal | `.kn .n.new`, `color` | 4.2 s, then 0.9 s ease-out |
| Removed sentence fades, then the text closes up | `.kn .c.out` | 0.2 s ease-out |
| Undo appears in the footer | `.kft .und`, `kin` | 0.24 s ease-out |
| Grey lines while writing the first time | `.kn .sk`, `th` | 1 s, back and forth |

The sidebar, "Noting this down" and "Noted" keep the animations they have in the app.

## Code

- `Library/ModuleNotesView.swift`: the page. `ModuleEditableNote`, the search and `matchingNotes` go, with `ModuleNotesSearchTests`. `ModuleGoodToTell` and `ModuleNotesReceipt` stay.
- `Library/ModuleView.swift`: Edit sets `askingAboutNotes`; `freshNoteIDs` now drives the blue highlight. `Library/ModuleInstructionMoveSheet.swift`: hint wording and position.
- `Library/KnowledgeActions.swift`: `editNote` has to return the receipt, for Undo.
- `LecternCore`: the text next to `ModuleKnowledge` in `Domain/ModuleNotes.swift`, and a job that writes and checks it. All notes are saved through `saveKnowledge`.
- SwiftUI has no per-phrase hover inside one `Text`. A `Layout` that places words, or TextKit, works; line breaks inside a highlight must still work.
- Test: the id check, that untouched sentences stay identical, removing one of two notes, notes changing during a call, Undo, reopening the library, and that `aiNotes` is unchanged.
