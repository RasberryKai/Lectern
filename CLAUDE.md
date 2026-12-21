@AGENTS.md

# Claude

AGENTS.md is authoritative and shared with Codex. Put project rules there. This file holds only Claude's setup and Kai's implementation workflow.

## Start

- Codex and Claude both implement in this repo. Run `git fetch`, then check `git status`, local and remote refs, and `git worktree list` before new work.
- Do each job in its own worktree on its own branch from `origin/dev`, unless Kai names another base. Claude's worktrees go in `.claude/worktrees/`. Leave Kai's main checkout as it is.
- Never reset, force-push, stash someone else's work, or overwrite local changes.
- Before taking over an existing worktree, confirm nobody else is editing it. Inspect staged, unstaged and untracked files, review the diff, then make a recoverable checkpoint.

## Implement

- Design handoffs normally arrive on a branch based on `dev`. Read `HANDOFF.md` first, then render the HTML boards and read their CSS. Match the exact layout, states, keyframes and timing with `Theme` tokens and shared controls.
- Ask before guessing about ambiguous product behaviour or deletion. Keep moving on independent work. No unrelated refactors.

## Verify

- Test through the entry point Kai uses. Reproduce the issue or set acceptance checks, then add focused regression tests. Run `swift test` for substantial changes. Cover persistence, reopening and failures where relevant.
- Report mocks, live providers and native UI separately. A passing build is not UI QA.
- For native QA, follow the QA slot steps in AGENTS.md and `Docs/QA-slots.md`. Never seed a fixture from Kai's real library, kill another session, or edit the slot registry.
- Use Claude's own Computer Use, not Codex's saved approvals. Call `request_access` for the leased app by bundle ID (`com.lectern.qa.a` or `com.lectern.qa.b`); the grant lasts for that Claude session. If Computer Use is unavailable, tell Kai the exact approval needed and run headless checks meanwhile.
- QA apps disable live AI and MCP. Use focused integration checks for those and don't claim the QA app covered them.

## Hand off

- For routine implementation, open a draft PR to `dev`. Only on Kai's explicit request: merge, update `main`, replace `/Applications/Lectern.app`, or touch the live library.
- "Put on dev" means verify both local and GitHub `dev` and preserve local-only history. After an authorised merge, verify the integrated `dev` build, not just the feature branch.
- End with the commit and PR, build path, what passed, what wasn't tested, and what Kai should try.
- List new feature-local components separately from shared design changes. Don't say the external design needs updating when it already matches.
