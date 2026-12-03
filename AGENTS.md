# Lectern

After every substantial change to Lectern, run `./scripts/package-app.sh` from the repository root before wrapping up. Confirm that it succeeds and produces the release app at `.build/Lectern.app`, then include that path in your handoff.

## Local QA slots

Use `./scripts/qa-slot.py status` to see the two shared QA slots. Keep a persistent shell open in this checkout through release. In that shell, run `./scripts/qa-slot.py acquire --owner-pid $$ --wait 60` and keep the returned slot, token, and fixture path. Seed the fixture's `Library` with disposable test data. If both slots are busy, wait or run headless tests.

- `./scripts/qa-slot.py build SLOT TOKEN` packages this checkout into the slot's stable app path.
- `./scripts/qa-slot.py run SLOT TOKEN` holds the single UI lease until the QA app quits. Keep this command running during Computer Use and select the specific **Lectern QA A** or **Lectern QA B** app through the normal approval flow.
- `./scripts/qa-slot.py renew SLOT TOKEN` explicitly restarts the 30-minute lease before expiry. Quit the QA app and run `./scripts/qa-slot.py release SLOT TOKEN` to remove this lease's fixture and build files.

Status and acquire reclaim expired slots once their workers exit. If a slot reports **expired, waiting for cleanup**, let its build finish or quit that specific QA app. See [Local QA slots](Docs/QA-slots.md) for recovery and isolation details.
