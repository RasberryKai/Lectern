# The AI asks a question

In every Ask AI sidebar (lecture, Review, Study, module, topic map) the AI can ask one question with 2 to 4 answers to click, plus **Other** for your own words. While it is open, the question takes the place of the message box.

Follow the Lectern design system: https://claude.ai/artifact/Qy1QgQHqu5tUtF2ZxWPBsX; map colours, radii and type to Theme.swift tokens.

**Build this before `design/simple-lectern`, once.** That handoff has a section "The AI asks a question" about this same prompt. It then reuses this one and only adds its own case, two sources that disagree. If `ask_question` is already on `dev`, don't build it again.

## Boards (open in a browser, each also as `*Dark`)
- `Ask`: the AI asks. Clickable: pick, Other, Skip, keys 1 to 4. The send button in the message box starts it again.
- `Other`: Other was picked and is now a text field.
- `Answered`: the message box is back, question and answer are normal messages.
- `Skipped`: a quiet "Skipped", then the AI says what it assumed.
- `InWindow`: the prompt in the whole window. For its place and size only. The page and the "Read Exam 2024" block behind it belong to `design/simple-lectern`; don't build them here.
- `AnimAsk` (no dark version): the animation, on repeat.

Exact CSS: `.qst` to `.pick.own` in `lectern-simple.css`. The rest of that file is the surrounding app. Behaviour: `ask.js`.

## Behaviour
- **Tool** `ask_question`: `question`, `options` (2 to 4, each `label` and optional `detail`). The app adds Other; the AI never sends it. One question at a time.
- Calling it ends the AI's turn. The answer is the next message in the same chat, so no process waits and an open question is still there after reopening the app.
- **When the AI may ask:** only if two readings lead to different results. Never to collect information before it starts.
- **One click answers**, no confirm button. An answer goes out like a normal message.
- **Other** is always last and turns into a text field in place, with the cursor in it. Return sends, Shift-Return makes a new line, Esc goes back. Send is off while it is empty. The other answers stay clickable.
- **Skip:** the AI goes on with its best guess and says which one.
- **Keys** 1 to 5 pick an answer (the last number is Other), but only when the question has the focus. It takes the focus only if the message box had it. In Review and Study the numbers keep rating the card.
- A draft in the message box, with its attachments and sources, is kept and comes back.
- Starting a new chat or opening an earlier one shows that chat's own state. The question belongs to its chat.

## Animation
- The question appears: `.qst[data-fresh]`, keyframes `qup` in `lectern-simple.css`, slides up 16 px and fades in, 0.28 s, `cubic-bezier(.2,.8,.2,1)`, once. In SwiftUI use `.snappy(duration: 0.28)`, as `AskPanel` already does. With Reduce Motion, no movement.
- After the answer the message box comes back at once, and the usual thinking animation runs.

## Decisions
- Kai: clickable answers plus Other with own text; the message box can't be used meanwhile.
- Added by Claude, shown to Kai: the question replaces the box instead of greying it out, Skip, the number keys.

## Code it touches
- Both message boxes use `ChatDraftComposer`: `Lecture/AskPanel.swift` (lecture, Review, Study) and `Library/TopicAskPanel.swift` (module, topic map). Make one shared question view for both. The small command box in `Practice/PracticePartsPanel.swift` stays as it is.
- Tools: `AI/ChatSourceToolContract.swift` and `MapLookup.scopedTools`, passed on in `ClaudeCLIProvider`, `CodexCLIProvider`, `MessagesAPIProvider` and `LecternTool/SourceMCPServer.swift`. Today the source tools are only sent when a chat has sources; `ask_question` must always be there.
