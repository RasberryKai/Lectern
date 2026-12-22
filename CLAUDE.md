@AGENTS.md

# Claude

AGENTS.md is authoritative and shared with Codex. Put project rules there. This file holds only Claude's setup and Kai's implementation workflow.

## Start

- Codex and Claude both implement in this repo. Run `git fetch`, then check `git status`, local and remote refs, and `git worktree list` before new work.
- Do each job in its own worktree on its own branch from `origin/dev`, unless Kai names another base. Claude's worktrees go in `.claude/worktrees/`. Leave Kai's main checkout as it is.
- Never reset, force-push, stash someone else's work, or overwrite local changes.
- If a task is expected to need native UI QA, ask for Computer Use access immediately after starting, before any other work: call `request_access` for both `com.lectern.qa.a` and `com.lectern.qa.b`, so the prompt doesn't stop the work later. The grant lasts for one Claude session, up to 24 hours, so ask again in each new session. Skip it for headless-only tasks.
- Before taking over an existing worktree, confirm nobody else is editing it. Inspect staged, unstaged and untracked files, review the diff, then make a recoverable checkpoint.

## Implement

- Design handoffs normally arrive on a branch based on `dev`. Read `HANDOFF.md` first, then render the HTML boards and read their CSS. Match the exact layout, states, keyframes and timing with `Theme` tokens and shared controls.
- Ask before guessing about ambiguous product behaviour or deletion. Keep moving on independent work. No unrelated refactors.

## Verify

- Test through the entry point Kai uses. Reproduce the issue or set acceptance checks, then add focused regression tests. Run `swift test` for substantial changes. Cover persistence, reopening and failures where relevant.
- Report mocks, live providers and native UI separately. A passing build is not UI QA.
- For native QA, follow the QA slot steps in AGENTS.md and `Docs/QA-slots.md`. Never seed a fixture from Kai's real library, kill another session, or edit the slot registry.
- Use Claude's own Computer Use, not Codex's saved approvals. If it is unavailable or declined, tell Kai the exact approval needed and run headless checks meanwhile.
- Don't operate or visually check apps from the main session. Launch the `ui-qa` subagent (`.claude/agents/ui-qa.md`), which is pinned to Sonnet 5.6 at medium effort. Don't override its model or effort unless Kai asks. If that agent type isn't listed, launch a `general-purpose` subagent with model `sonnet` and effort `medium`, and tell it to follow that file.
- The main session requests access, holds the QA slot, seeds the fixture, builds, runs and releases. Give the subagent the bundle ID, fixture path, exact checks and expected results. Combine checks into one run, and judge its report yourself. Open a saved screenshot only when a finding needs it.
- QA apps disable live AI and MCP. Use focused integration checks for those and don't claim the QA app covered them.

## Design system

- The [Lectern design system](https://claude.ai/artifact/Qy1QgQHqu5tUtF2ZxWPBsX) is a Claude artifact. Read `project/README.md` in it for reference on any design work. `Theme.swift` stays the source of truth, so sync from code to the artifact only.
- When shared tokens or components change, Claude may update the artifact itself. This is Kai's standing approval for that artifact and for mirroring code changes only. Ask before deleting anything from it or redesigning it.
- Sync once the change is on GitHub `dev`, normally right after an authorised merge. Until then, follow the report and re-sync marker rule in AGENTS.md.
- Launch a `general-purpose` subagent with model `opus` (Opus 5.6) and effort `medium` for the sync. Give it the artifact link, the `dev` commit, the re-sync report and intentional exceptions, and these steps:
  1. List the artifact's files, then read its `SKILL.md`, `project/README.md` and `project/design-system.json`. Diff `Sources/LecternApp/Design/` from the commit in `lastChange.via` to `dev`. That record can lag, so compare the artifact's actual values with the code before editing. If they already match, say so and leave them.
  2. Start from the live files and change only what no longer matches: tokens in light and dark, component previews and guidelines, and any README text that is now wrong. Keep Kai's hand edits.
  3. Publish against the version just read. On a conflict, re-read and redo the edit once, then stop and report. Update `lastChange` in the last publish, with `via` set to `GitHub · RasberryKai/Lectern@dev <commit>`.
  4. Read the changed files back, check the affected previews in light and dark, and report what changed, what was skipped and what couldn't be checked.
- Check the report against the diff. Then tell Kai the design system is synced, with the link, instead of asking for a re-sync. If the artifact tools are missing or the sync fails, keep the AGENTS.md report and marker.

## Hand off

- For routine implementation, open a draft PR to `dev`. Only on Kai's explicit request: merge, update `main`, replace `/Applications/Lectern.app`, or touch the live library.
- "Put on dev" means verify both local and GitHub `dev` and preserve local-only history. After an authorised merge, verify the integrated `dev` build, not just the feature branch.
- Put each finished release build in `~/Downloads` for Kai. Copy it with `ditto .build/Lectern.app "$HOME/Downloads/Lectern <feature> (<PR or dev>, <short commit>).app"`, then run `codesign --verify --deep --strict` on the copy. Copy only the build you hand over, never intermediate or QA builds, and skip it if the app hasn't changed since a build already there. Don't overwrite or delete anything in Downloads.
- These builds open Kai's real library, so don't launch them. If a build changes the library format compared with `dev` (`schemaVersion` or `currentSchemaVersion`), add `UPGRADES LIBRARY` to the file name. In the handoff, say that opening it can stop older builds from reading the library and that Kai should back up first.
- End with the commit and PR, build path in Downloads and in the worktree, what passed, what wasn't tested, and what Kai should try.
- List new feature-local components separately from shared design changes. Don't say the external design needs updating when it already matches.
