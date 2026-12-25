# AI chats in the background

Closing the AI sidebar or starting a new chat never stopped a running answer, but nothing showed that. Now a small "1 working" button in the top bar does. Cards that a background chat changed get a blue dot.

Follow the Lectern design system: https://claude.ai/artifact/Qy1QgQHqu5tUtF2ZxWPBsX; map colours, radii and type to Theme.swift tokens.

## Board (`boards/BackgroundChats.html`, interactive; stills in `screens/`)
Add `&dark` for dark. Its script, sample cards and 9-second answers are not for the app.
- `1-answer-running` (no parameter): answer on screen, nothing new to see.
- `2-new-chat` (`?scene=new`): "1 working" next to the pane buttons.
- `3-sidebar-closed` (`?scene=closed`): the same with the sidebar closed.
- `4-done` (`?scene=done`, also dark): button gone, dots on cards 31 and 34.
- `5-two-working` (`?scene=two`): "2 working" with its list open.
- `6-study-dark` (`?scene=study&dark`): Study, dot on the card.

## Decisions by Kai
- The top bar shows only what is working in the background. No "cards updated" and nothing for finished answers.
- No New chat or Close buttons and no "keeps going" text in the chat.
- No "Updated by AI" row on cards, only the blue dot. In the card list it replaces the card number.

## Behaviour
- **Button**: counts running answers whose chat isn't on screen. Zero means no button. One: a click opens that chat. Two or more: a click opens the list (title, current step, time), and a row opens its chat.
- **Dot in the list**: 7 pt, `Theme.ai`, centred in the number's space so titles don't move. Opening the card clears it and the number is back. The Good/Bad dot on the right works as today.
- **Who gets a dot**: cards whose text a chat changed while that chat wasn't on screen. Not the card open in Review, not new cards (they have "Just added"), not suggestions still waiting for approval. Undo clears it.
- **Study**: no number there, so the dot sits in the card's top right corner, 14 pt in. It is gone when the card comes up next time.
- **Accessibility**: button "1 working in the background", dot "Updated by AI", also as tooltip.

## Animation (`css/background-chats.css`)
- `draw` (`.gl path`): the Lectern mark draws itself in 60% of 1.6 s, then holds, ease-in-out, repeats. In the button and list at 14 pt.
- `pop` (`.bl.pop`): dot scales 0 to 1.5 to 1, 0.3 s, ease-out.
- `fin` (`.menu`): list fades in and moves down 4 pt, 0.15 s, ease-out.
- Reduce Motion: no movement, mark fully drawn.

## Code (dev 26e4d6c)
- `Lecture/CardRunBlock.swift`: `hiddenRuns` and `openRun` already do this for card creation only; widen the idea to every chat answer. In Prepare, `MakeCardsControl` keeps "Writing cards", so don't count those runs twice there.
- `CardRunBlock` footer says "Runs on if you leave · Stop with … esc". Drop the first half and change esc to ⌘.
- `Lecture/LectureWindow.swift` `LectureTopBar`, `Study/StudySessionHeader.swift`: the button, left of the pane buttons. Coverage has no chat, so opening one from there goes to Review.
- `Review/ReviewView.swift` `CardRow`: the dot. `Study/StudySessionView.swift`: the dot on the card.
- `Lecture/AskPanel.swift` `menuKey`: Esc calls `stop()` today.
- `Study/StudySessionModel.swift` can drop `chatModel` while an answer runs, so don't count from it.

## Defaults, not decided by Kai (mention them when you hand over)
1. Esc in the chat box closes the sidebar and the answer goes on. Open menus and previews close first, as today. The Stop button and ⌘. stop it.
2. Dots are kept in memory, shared by Review and Study, and are gone after quitting. No change to the library format.
3. An answer that changes no cards ends without a signal. It is in the chat history.
4. Ask AI on the topic map stays as it is, including Esc.

## Test
New chat during an answer, close the sidebar, two at once, a failed answer (the button must go), open from Review, Prepare, Coverage and Study. Edit cards 31 and 34 in the background, open one, undo the other. Light, dark, Reduce Motion, narrow window.
