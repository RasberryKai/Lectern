# Development guide

Setup, tests, AI backends and data import. For what Lectern is and does, see the [README](../README.md).

## Library compatibility

New libraries use SQLite schema 4. Older SQLite libraries are upgraded on first open, after a verified database backup; see [schema 4](Storage-v4.md) and the [schema 3 upgrade and rollback guide](Storage-v3.md). Use compatible app, CLI and MCP builds together. File assets stay on disk.

## Run the app

```sh
swift run LecternApp                # debug build, runs from the package
scripts/package-app.sh              # release build at .build/Lectern.app
open .build/Lectern.app
```

Or open `Package.swift` in Xcode 26 and run the `LecternApp` scheme. `LECTERN_LIBRARY_ROOT=/tmp/lectern-test` runs against an isolated library; `LECTERN_SKIP_LEGACY_IMPORT=1` skips the first-launch import of Slide Learning / Flashcard Reviewer data. The app target uses Swift 6.2's default MainActor isolation, so the package now needs tools version 6.2 (Xcode 26). See [the frontend notes](FRONTEND.md) for structure and what still needs live checks.

## Chat context

Chat accepts images through the paperclip, paste, or drag and drop anywhere in the right pane. A compact drop cue appears while dragging; dropping on Cards/Source opens chat. Preview or remove images before sending; image-only questions work too. Uploads stay with drafts and saved chats, travel in portable backups, and are frozen for retries. Messages have no image-count limit; images are limited to 5 MiB each and 10 MiB total per message, normalized to PNG/JPEG at up to 2048 pixels. The `@` picker supports ↑/↓, Enter and Escape; All slides/All cards replace individual selections in that category.

Chat sends current card questions, answers, source pages and any math decisions, keeping revision history and app metadata in the local snapshot. All cards omits the redundant card index; individual lookups by displayed number fetch exact IDs for safe edits. Stable context comes before conversation history and uses sorted JSON keys for prompt-cache reuse. Older frozen jobs keep their original retry format. Model/effort settings and learning-point extraction are unchanged.

## Build and exercise

```sh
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

The CLI backend launches the installed, unmodified `claude`, keeps its own authentication, disables personal customizations with safe mode, and restricts built-in tools to reading job context files. Lecture chat uses PDFKit-rendered PNGs, extracted text and frozen card JSON, with a compact index for lookup; it never attaches the lecture PDF. Generate and revision jobs retain their PDF workflow. Lectern never extracts subscription credentials. Run `claude auth login` yourself to sign in with an ordinary Pro/Max/Ultra/Team/Enterprise Claude profile. Console OAuth and unverifiable setup-token profiles are rejected; account-enabled extra-usage credits can still incur charges beyond included limits. This path is for personal local use; use the API-key backend for distribution unless Anthropic confirms the subscription-wrapper policy.

The Codex CLI backend uses the locally installed `codex` executable with a Lectern managed home, so personal Codex tools, hooks and configuration do not enter study jobs. Sign in through **Settings → AI → Sign in with ChatGPT**. For CLI-only setup, sign in against the same isolated home with `CODEX_HOME="$HOME/Library/Application Support/Lectern/Codex" codex login`; a generic `codex login` uses a different home. Lectern does not read or persist credentials. Select Codex in Settings or pass `--codex` to an AI CLI command. Codex uses the configured model for generation, revision, Ask, lecture chat and automatic learning-point extraction. RPC request/response details are kept in the job's private diagnostics alongside the CLI process logs; see [AI diagnostics](AI_DIAGNOSTICS.md). This is a local personal workflow.

Codex runs through its app-server protocol. Generate/revision PDF snapshots are rendered locally into slide images and extracted text; lecture chat uses the same verified frozen context and scoped lookup tools as the other providers. Native shell, web, external integrations and write access are disabled. Automated tests use fixtures and make no model requests.

The API fallback uses Keychain, direct Messages requests, structured output, PDF blocks for generation/revision, and streamed lookup tools for lecture chat. Provider/model settings are available through `AISettingsStore`. Model IDs and published pricing are configurable/dated; cost summaries distinguish reported cost from token-based estimates and unpriced jobs.

Every AI execution records a private local trace with prompts, raw transport output, timing, and failures through validation and saving. Use `lectern job-logs MODULE_ID LECTURE_ID JOB_ID` to find each attempt; see [AI diagnostics](AI_DIAGNOSTICS.md) for the log format, debugging steps, redaction, and retention.

Anki export uses a stable **first regular field** `LecternID`, not a fabricated Anki GUID. Run `lectern anki-setup` for the required one-time note type setup. The generated header selects an existing note type; it cannot create one. Scheduling remains in Anki. Real import/update/rendering requires a manual Anki check.

## Design and verification records

- [Frontend notes](FRONTEND.md) and [frontend handoff](FRONTEND_HANDOFF.md)
- [v2 redesign](Design/v2/lectern-v2-design.md) and [its verification](Design/v2/VERIFICATION.md)
- [Original design](learning-app-v1-design.md) and [screen mockups](learning-app-v1-screens.html)
- [Verification](VERIFICATION.md), [first QA report](QA-2026-11-02.md) and [integration research](INTEGRATION_RESEARCH.md)
