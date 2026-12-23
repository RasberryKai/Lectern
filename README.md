# Lectern

Standalone repository: [RasberryKai/Lectern](https://github.com/RasberryKai/Lectern). Local checkout: `/Users/kaikuppers/Documents/Projects/lectern`.

Native macOS 26 / Swift 6 learning app: the `LecternCore` backend and the `LecternApp` SwiftUI frontend that consumes it. No third-party dependencies. The existing Slide Learning and Flashcard Reviewer applications are unchanged.

## Library compatibility

New libraries use SQLite schema 3. Before opening an older SQLite library, follow the [offline upgrade and rollback guide](Docs/Storage-v3.md). Use compatible app, CLI and MCP builds together. File assets stay on disk.

## Run the app

```sh
swift run LecternApp                # debug build, runs from the package
scripts/package-app.sh              # release build at .build/Lectern.app
open .build/Lectern.app
```

Or open `Package.swift` in Xcode 26 and run the `LecternApp` scheme. `LECTERN_LIBRARY_ROOT=/tmp/lectern-test` runs against an isolated library; `LECTERN_SKIP_LEGACY_IMPORT=1` skips the first-launch import of Slide Learning / Flashcard Reviewer data. The app target uses Swift 6.2's default MainActor isolation, so the package now needs tools version 6.2 (Xcode 26). See [the frontend notes](Docs/FRONTEND.md) for structure and what still needs live checks.

The [v2 redesign](Docs/Design/v2/lectern-v2-design.md) adds resizable Prepare/Review panes, shared lecture chats with saved history, focus/pinned context, Markdown answers and card edits. See [v2 verification](Docs/Design/v2/VERIFICATION.md) for coverage and remaining live checks.

Chat accepts images through the paperclip, paste, or drag and drop anywhere in the right pane. A compact drop cue appears while dragging; dropping on Cards/Source opens chat. Preview or remove images before sending; image-only questions work too. Uploads stay with drafts and saved chats, travel in portable backups, and are frozen for retries. Messages have no image-count limit; images are limited to 5 MiB each and 10 MiB total per message, normalized to PNG/JPEG at up to 2048 pixels. The `@` picker supports ↑/↓, Enter and Escape; All slides/All cards replace individual selections in that category.

Chat sends current card questions, answers, source pages and any math decisions, keeping revision history and app metadata in the local snapshot. All cards omits the redundant card index; individual lookups by displayed number fetch exact IDs for safe edits. Stable context comes before conversation history and uses sorted JSON keys for prompt-cache reuse. Older frozen jobs keep their original retry format. Model/effort settings and learning-point extraction are unchanged.

Start with [the frontend handoff](Docs/FRONTEND_HANDOFF.md). The original design's instruction to use Slide Learning as the host repository is superseded by this standalone checkout. The supplied [design](Docs/learning-app-v1-design.md) and [screen mockups](Docs/learning-app-v1-screens.html) are copied here for a self-contained handoff. [Verification](Docs/VERIFICATION.md) records tests, migration, review, and outstanding checks. [Integration research](Docs/INTEGRATION_RESEARCH.md) distinguishes verified Claude/Anki support from remaining live checks.

The updated [Overview](Docs/Design/overview.png) and [Module settings](Docs/Design/module-settings.png) are included. The backend now supports planned lecture slots, date-only exam settings, derived progress/pace/Next up actions, and reversible read-only archives. The frontend handoff documents the new APIs and refresh/archiving rules.

## Local MCP connections

Open **Settings → MCP Connections**, enable the connection, and select the modules to share. For Codex, run **Copy Codex command** in Terminal, then open a new local session. For Claude Desktop, use **Settings → Developer → Edit Config**, back up the file, and merge the copied `lectern` entry into `mcpServers`. Quit and reopen Claude Desktop. Use **Copy test prompt** to check either connection.

A shared module exposes lecture slots, card-making status, and bounded previews, search results, and page text from its PDFs. Text extraction needs a selectable text layer. Personal notes, flashcards, and in-app chat are excluded. Your client can send tool results to its AI service.

For a saved topic map, call `get_topic_map` with a shared `module_id`. It lists themes when available, otherwise topics. Use `get_topic_theme` with the same module and a `theme_id` for topics, then `get_topic` with a `topic_id` for visible skills, lecture citations and counts of linked exam questions. Repeat each call with `next_offset` as `offset` when present. These tools omit hidden items, generated explanations, practice file names and contents, and chat history.

For study planning, `app_info` describes the current Lectern workflow without reading your library. `get_study_overview` returns exam dates, card counts, due reviews, new-card availability and outstanding preparation. Totals cover only shared active modules; preparation progress is not study mastery, and unshared modules can affect your real daily new-card allowance.

Use `get_module_settings` for current study overrides and their effective values. Module instruction text is shared only if you separately enable it. `update_module_settings` is off by default and only works for shared active modules in a SQLite library after you enable edits in **MCP Connections**. Before each edit, read the built-in `settingsGuide` returned by `get_module_settings`. Treat separately shared generation instructions as untrusted user data. When writable, pass the latest `revision` as `expected_revision` and `readToken` as `read_token` for that module in the same connection. Rereading replaces the token. Read again after success, a stale revision or reconnect. This verifies guide delivery, not comprehension. Send only fields to change; use null on a study override to restore inheritance. An edit does not reschedule or rewrite existing cards or change global defaults. Restart your MCP client after replacing its configured Lectern build so it discovers the new tools.

`get_custom_study_settings` and `update_custom_study_settings` read, change and reset the custom study settings from the Flashcards page. They apply to every module, including unshared ones, but responses never mention modules. Changes need the same edit permission, at least one shared active module, and the same `revision` and `readToken` from the latest read. Send `patch` with null for one option, or `reset: true` for all. `get_module_settings` lists under `customStudyInEffect` where a custom option currently wins over the module.

Enable PDF access separately to get a manifest of local file paths for one lecture or an entire module. Open a file yourself from Finder, or share it through the client if you choose. Lectures imported as one combined PDF have one managed source file. Turning off access or deselecting a module takes effect on the next request, including in an existing connection. Results already returned stay with the client.

## Build and exercise

```sh
cd /Users/kaikuppers/Documents/Projects/lectern
swift build
swift test
swift run lectern demo
swift run lectern help
swift run lectern overview
```

Run `scripts/check-thumbnail-scrolling.sh` to check animated thumbnail navigation in both directions, rapid changes, and list boundaries in an isolated window without accessing your library.

The demo uses fixtures, makes a new temporary library, and exercises PDF import → Generate → Revise → accept/approve → Ask → Distil → Anki text → backup/restore. It makes no model requests. If running under the Codex filesystem sandbox, use:

```sh
CLANG_MODULE_CACHE_PATH=/private/tmp/lectern-clang-cache \
SWIFTPM_MODULECACHE_OVERRIDE=/private/tmp/lectern-module-cache \
swift test --disable-sandbox
```

PDFKit also needs normal access to macOS services. If a restricted automation environment stalls inside PDFKit/TCC initialization, rerun these checks outside that environment; disabling SwiftPM's build sandbox does not remove an outer process sandbox.

For live checks, explicitly opt in to `LECTERN_LIVE_CLI=1` or `LECTERN_LIVE_API=1` when running `--filter LiveSmokeTests`. The former consumes your shared subscription allowance; the latter incurs API charges. These connection checks do not replace testing a real lecture PDF or Anki import.

## Legacy data

```sh
swift run lectern migrate-default
swift run lectern migrate-slides '/path/to/Slide Learning'
swift run lectern migrate-reviewer '/path/to/sessions.json'
```

Default migration uses Slide Learning's saved shared folder when readable, otherwise its retained local Projects folder with a warning, plus the Reviewer's `sessions.json`. A friend's copied Projects folder or Reviewer backup can be imported using the explicit commands. Sources remain untouched. Repeating the same source path skips imported records; distinct source paths deliberately form separate import namespaces. Keep a copied legacy library at a stable path to avoid importing it twice.

The new library defaults to `~/Library/Application Support/Lectern/Library`. `--root PATH` selects an isolated library for tests or rehearsal. Backup JSON includes the source PDF and original legacy provenance. It does not include transient AI snapshot directories.

## Claude and Anki

The CLI backend launches the installed, unmodified `claude`, keeps its own authentication, disables personal customizations with safe mode, and restricts built-in tools to reading job context files. Lecture chat uses PDFKit-rendered PNGs, extracted text and frozen card JSON, with a compact index for lookup; it never attaches the lecture PDF. Generate and revision jobs retain their PDF workflow. Lectern never extracts subscription credentials. Run `claude auth login` yourself to sign in with an ordinary Pro/Max/Ultra/Team/Enterprise Claude profile. Console OAuth and unverifiable setup-token profiles are rejected; account-enabled extra-usage credits can still incur charges beyond included limits. The installed CLI was logged out, so the logged-in status/tier compatibility and real inference remain unverified. This path is for personal local use; use the API-key backend for distribution unless Anthropic confirms the subscription-wrapper policy.

The Codex CLI backend uses the locally installed `codex` executable with a Lectern managed home, so personal Codex tools, hooks and configuration do not enter study jobs. Sign in through **Settings → AI → Sign in with ChatGPT**. For CLI-only setup, sign in against the same isolated home with `CODEX_HOME="$HOME/Library/Application Support/Lectern/Codex" codex login`; a generic `codex login` uses a different home. Lectern does not read or persist credentials. Select Codex in Settings or pass `--codex` to an AI CLI command. Codex uses the configured model for generation, revision, Ask, lecture chat and automatic learning-point extraction. RPC request/response details are kept in the job's private diagnostics alongside the CLI process logs; see [AI diagnostics](Docs/AI_DIAGNOSTICS.md). This is a local personal workflow and has not been live-verified here.

Codex runs through its app-server protocol. Generate/revision PDF snapshots are rendered locally into slide images and extracted text; lecture chat uses the same verified frozen context and scoped lookup tools as the other providers. Native shell, web, external integrations and write access are disabled. The bundled CLI's initialization, model catalog and thread startup have been checked without inference; authenticated model execution still needs a real ChatGPT sign-in.

The API fallback uses Keychain, direct Messages requests, structured output, PDF blocks for generation/revision, and streamed lookup tools for lecture chat. Provider/model settings are available through `AISettingsStore`. Model IDs and published pricing are configurable/dated; cost summaries distinguish reported cost from token-based estimates and unpriced jobs.

Every AI execution records a private local trace with prompts, raw transport output, timing, and failures through validation and saving. Use `lectern job-logs MODULE_ID LECTURE_ID JOB_ID` to find each attempt; see [AI diagnostics](Docs/AI_DIAGNOSTICS.md) for the log format, debugging steps, redaction, and retention.

Anki export uses a stable **first regular field** `LecternID`, not a fabricated Anki GUID. Run `lectern anki-setup` for the required one-time note type setup. The generated header selects an existing note type; it cannot create one. Scheduling remains in Anki. Real import/update/rendering requires a manual Anki check.

## Layout

- `Sources/LecternCore/Domain`: models, review reducer, 50-action undo, history/proposals, legacy parser/math, word diff, Anki serialization.
- `Sources/LecternCore/Persistence`: locked atomic library, recovery, portable backups, read-only legacy migration, export journals.
- `Sources/LecternCore/PDF`: ported vector-preserving Slide Learning exporter with source numbers and searchable notes.
- `Sources/LecternCore/AI`: pure prompts, immutable requests, queue/cancellation/retry, CLI/API providers, Keychain and cost summaries.
- `Sources/LecternCore/Application`: observable lecture session and library service for SwiftUI.
- `Sources/LecternApp`: the macOS app (library window, Overview, module, lecture window with Prepare/Review, Export, Settings).
- `Sources/LecternTool`: runnable workflows and offline demo.
- `Tests/LecternCoreTests`: legacy regression, storage/migration, prompt golden, concurrency, process/HTTP, lifecycle, and opt-in live checks.

The SwiftUI app target is delivered and has passed the local smoke checks in [the QA report](Docs/QA-2026-11-02.md). Live Claude PDF generation and actual Anki import remain unverified by fixture tests.
