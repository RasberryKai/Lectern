# Custom study settings

Kai approved this on 22 Dec 2026. It replaces the "This session" popover on the Flashcards page. Live design: https://claude.ai/artifact/HPFofuSaL6YRLzveMXgjNZ. `Main.dc.html` holds the markup and logic, `screens/` the rendered boards. Card counts in the boards are sample data.

## Problem

The popover copies the app defaults every time it opens, and only its own Start button uses the choices. Study all and the module Study buttons ignore them.

## Behaviour

- One custom set for all modules. It lasts until reset, across app restarts.
- Store only options that differ from the app default. Setting an option back to its default removes it. If the app default later becomes equal to a custom value, that option no longer counts as custom.
- Per option: custom, then module override, then app default.
- Applies to every way to start studying: Study all, module Study, lecture selection, and Next module on the end screen. "Learn more new cards" keeps its own no-limit rule.
- A running session keeps the options it started with. Changes and resets apply from the next session.
- Changes save at once. Failed saves show an error and must not look saved.

## Screens

1. **Flashcards header.** Nothing custom: the icon button as today. Custom: the same button with accent text, good wash and accent border at 25 %, labelled "Custom: 25 cards · Mixed", with a quiet link "Reset" to its left. The button always sits directly beside Study all and grows to the left, so the popover arrow can point at the icon-only button's centre and the popover never moves. (`Main.dc.html` and the boards still show Reset on the right.) More than two changes: "3 custom settings". Short names: "25 cards", "15 min", "Mixed", "Shuffled", "Not spaced". For values changed the other way (the default itself is mixed, shuffled, unspaced or limited): "Due first", "Sequential", "Spaced", "Whole queue". Distinguish the two shuffles in the accessibility label.
2. **Popover "Study settings".** Line below the title: "Used by every Study button until you reset them." Changed rows show "Default: …" under their name. Rows keep their height, so nothing jumps. Solid `Theme.surface` background, not the system popover material. No Start button. Footer: the existing "due cards stay for later" line, and "Reset to defaults", disabled when nothing is custom. Study counts on the page update live.
3. **During a session.** A good-tone pill `Tag` left of the pane button with the options this session started with. It isn't clickable. With a card limit, progress counts to that limit instead of the whole queue, and to the whole queue again after Keep going. The done count never goes down, except through Undo: with one missed card, "4 of 4" becomes "4 of 58" in a queue of 57, because the retry is extra work.
4. **End of a limited session.** Under a divider: "Your next session also uses a limit of 25 cards and mixed order." and "Reset to defaults". After reset: "Your next session uses your defaults."

Use `Theme` tokens and shared components only. Nothing new is needed in `Design/`.

## MCP (separate commit)

Clients can read, change and reset the custom set. Module settings responses should also make clear when a custom option currently wins over the module's value. Changes need the existing edit permission and the same read-before-write protection as module settings.
