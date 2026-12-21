# Card creation: one chat makes cards (option A)

Generate and the Ask AI chat become one way to make cards. Card sets are removed. The chat is the only AI surface: it hands every card ask to the Generate pipeline, and new cards are appended to the lecture (they never replace existing ones). One sketch-card animation shows every card job, at three sizes. Lectures can exist without slides.

Follow the Lectern design system: https://claude.ai/artifact/Qy1QgQHqu5tUtF2ZxWPBsX; map colours, radii and type to Theme.swift tokens.

Open `boards/*.html` in a browser (static, 1280×800). `screens/*.png` are the same boards as stills. Orange dashed outline = new or changed UI. Orange numbers are markers for this doc, not UI.

## Boards
- `Main` – Module view. An empty slot (07) opens an empty lecture page instead of the file picker. Empty rows get **Open** next to Import. Row 05 shows the small sketch card + "Writing cards" while a run is going.
- `A-Review` – Review. **+ New card** (blank card, no AI) next to Search cards. A **Just added** group at the top of the card list. The chat receipt "Added 2 cards" has card tags and **Undo**.
- `A-Empty` – A lecture with no slides. The stage shows Add PDF / New card / drop zone. Prepare and Coverage are greyed out. The chat has an empty state.
- `O1-Sizes` – The sketch card at all sizes and states. Chat block (reading, writing, done → receipt), the top-bar status button, the module row, Just added rows, and the big version on an empty lecture's stage.
- `O1-Review` – Review with the sidebar open. The job runs as a block in the chat, and nothing covers Review. The composer shows **Stop** where Send was.
- `O1-ReviewClosed` – Review with the sidebar closed. A "Writing your cards" row sits inside Just added and animates in.
- `O1-Prepare` – Prepare with the sidebar closed. **Make cards** turns into a status button (glyph, time, sidebar icon). Clicking it opens the sidebar on the block.
- `O1-PrepareOpen` – Prepare with the sidebar open. The same chat block as in Review.
- `O1-Runs` – Several runs. Just added holds every run, newest first, each with a caption (chat, count, time).
- `O1-Multi` – Close-ups: the button with 2 runs and its popover listing them, chat history marking busy chats, Stop, the "Stopped while writing" banner, the module row count.
- `O1-Motion` – How the row and button come and go. Looping demo plus timing notes.

## Behaviour
1. Every card job (Make cards, a chat ask, a lecture without slides) is one block in the chat that asked for it. It has no buttons.
2. Removed: the full-screen Review overlay (GenerationOverlay as an overlay), the Prepare job bar, the landing banner, the module row bar.
3. Chat not visible: Make cards turns into the status button. In Review with the sidebar closed, the row appears inside Just added. The row and the button never show while the chat with that run is on screen.
4. Done: the block folds into the Added receipt (Banner good + tags + Review them / Undo / Why skipped?). Cards land at the top under Just added with the existing blue highlight. If the sidebar is closed, the button reads "Added N cards" for 3 s.
5. Stop: the composer's Stop button (where Send was) or Esc. A stopped run adds nothing and shows a neutral "Stopped while writing" banner.
6. Several runs: one per chat. A busy chat can't start a second run, so Make cards opens a new chat. Today `JobRunner` (one job per scope) and `LectureChatRunner` (one answer per lecture) block this. Both need to change to one per chat.
7. Progress is a 3-step AI (blue) ProgressBar fed by the existing job stages (read, write, check). It has no labels and must not look clickable.

## Animations
- **Sketch card** (`.sk`, keyframes `gl0–gl4`, `grule`, `gmark`, `glive`, `gp0–gp2`): today's GenerationOverlay scene (card written, stamped, dealt), 3.2 s linear loop. These are sampled straight from `GenerationOverlay.swift` (`period = 3.2`), so reuse that view at 3 sizes: small (button/row, glyph `.s1` with `s1w/s1w2/s1w3/s1deal`), medium (chat block), big (empty stage).
- **Row in** (`.enter`, `enterRow`): max-height 0→70, opacity 0→1, translateY −6→0. 0.15 s ease-out.
- **Button swap** (`.enterb`, `enterBtn`): opacity 0→1, translateY 5→0. 0.15 s ease-out. Make cards slides up and out while the status slides in.
- **Done**: the row folds away (reverse of row in) and the new cards fade in under Just added.
- **Out** (sidebar opens): the reverse, 0.15 s. The chat block takes over.
- `O1-Motion`: `mo1–mo3`, `moRow`, `moCards`, `moJh`, `moSide`, `moClock` form a 6 s demo loop of the sequence above. It is illustration only.
- Reduce Motion: fades only, and the sketch card freezes on a finished card.
- Slide-reading pulse on Prepare thumbnails stays as it is today.

## Decisions
- Final: option A (chat is the only AI surface). Animation: the sketch card. Status never looks clickable. Several runs are supported, all land in Just added. Stop only through the chat.
- Final (Kai, Dec 21):
  - Remove the Review overlay, the Prepare job bar, the landing banner and the module row bar in favour of the one chat block.
  - Chat cards land straight in Review as To review, with Undo in the chat.
  - Add + New card (no AI) next to Search cards.
  - A card leaves Just added once it gets Good or Bad.
  - A later run on the same slides drops duplicates of cards that landed in the meantime.
- **Sets are removed completely** (Kai, Dec 21): the whole set concept goes, data model and logic included. No set picker in the Review top bar, no batch labels, no set filter, no per-set selection. A lecture just has its cards; Practice and Anki take all approved cards. Remove `ReviewCardScope.generation`, `selectedReviewCardScope` and every code path that reads them.
- **Migration:** on upgrade, every non-selected set is deleted together with all of its flashcards. The selected set's cards become the lecture's cards. Lectures with one set keep their cards. No backup step (Kai already has one).
- Not in the design system yet (drawn with its tokens): the composer + Send/Stop, the sketch-card scene, slide thumbnails + the note field, the popover, and the card face type sizes (24/19).

## SwiftUI views touched
`Review/GenerationOverlay.swift` (scene reused, overlay removed), `Review/ReviewView.swift` (Just added, + New card, row, set menu removed), `Lecture/AskPanel.swift` + `ChatMessageView.swift` (job block, receipt, Stop), `Lecture/JobBar.swift` (removed), `Lecture/GenerateCardsPane.swift` / `GenerationComposer.swift` (Generate pane folds into the chat), `Lecture/PrepareView.swift` + `LectureWindow.swift` (status button), `Library/ModuleView.swift` (empty slot Open, row status), `LecternCore/AI/JobRunner.swift` + `LectureChatRunner.swift` (one run per chat), LecternCore store + Practice/Anki export (sets removed, migration).

`css/app.css` = board layout + token variables. `css/lectern-ds.css` = the design system's component CSS. `css/tokens.json` = the system's tokens.
