# Local QA slots

Run the commands in [AGENTS.md](../AGENTS.md) from the worktree you want to test. Use Python 3.9 or later and the normal Lectern build prerequisites. The registry and bundle paths are shared across worktrees under `~/Library/Application Support/Lectern QA`.

| Slot | Bundle | Bundle identifier |
| --- | --- | --- |
| `a` | `a/Lectern QA A.app` | `com.lectern.qa.a` |
| `b` | `b/Lectern QA B.app` | `com.lectern.qa.b` |

Keep the owner process (normally a persistent shell used with `--owner-pid $$`) alive. Use a second shell to renew while `run` is in the foreground. Use the same checkout and token for building and running. Add `--slot a` or `--slot b` to acquire a specific app, for example when setting up its Computer Use approval. Build jobs use separate Swift build directories and can run in parallel. Keep the checkout stable while building. Inspect `LecternQARevision` and `LecternQASourceDirty` in the bundle's `Contents/Info.plist` for its source provenance. Every new lease needs a successful build, even if an older app is present at the stable path.

Only one slot can launch a UI at a time. `run` holds that lease for the QA app's process lifetime, so keep the process open throughout Computer Use. Quit with Command-Q. Closing the window alone leaves the app running. Use the normal Codex and macOS approval prompts for each QA app. Stable paths and bundle IDs identify the app, and approvals are managed by Codex and macOS.

Each reservation has private fixture directories for its library, thumbnails, and AI logs. Seed it with copies of synthetic files and choose disposable locations for any imports, backups, or exports. The app uses its own bundle preferences, skips the legacy import, and disables live AI, Keychain access, and MCP connections. The QA package omits the MCP helper. Use headless tests for those integrations. During QA, keep any manual file picks and external actions within your test data. For SQLite QA, seed the fixture with the `Library` directory produced by `lectern rehearse-sqlite-migration` from disposable input.

The 30-minute deadline starts on acquisition. Renew explicitly before expiry if a session needs more time. On expiry, the old token loses permission to publish, start UI use, release, or renew. A later `status` or `acquire` frees the slot when the build and app process groups have exited. If a worker is still running, the slot and any UI lease remain reserved until it exits. No process is automatically killed.

For early abandoned recovery, verify the recorded owner and worker are gone and that the slot's app is closed, then run `./scripts/qa-slot.py recover SLOT --confirm-idle`. A live recorded process blocks recovery. Release and reclamation delete only that lease's private fixture and build directories. If cleanup reports unsafe files, inspect the exact path it prints. Keep stable bundles in place for later sessions.

These leases coordinate local sessions using the slot tool. Launch the QA app with `run`, and leave the registry and stable bundle paths to the tool. A normal release package still uses `./scripts/package-app.sh` and produces `.build/Lectern.app`.

Run the slot protocol tests with `python3 scripts/check-qa-slots.py`.
