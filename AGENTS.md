# Lectern

After every substantial change to Lectern, run `./scripts/package-app.sh` from the repository root before wrapping up. Confirm that it succeeds and produces the release app at `.build/Lectern.app`, then include that path in your handoff.

## Local QA slots

Use `./scripts/qa-slot.py status` to see the two shared QA slots. Keep a persistent shell open in this checkout through release. In that shell, run `./scripts/qa-slot.py acquire --owner-pid $$ --wait 60` and keep the returned slot, token, and fixture path. Seed the fixture's `Library` with disposable test data. If both slots are busy, wait or run headless tests.

- `./scripts/qa-slot.py build SLOT TOKEN` packages this checkout into the slot's stable app path.
- `./scripts/qa-slot.py run SLOT TOKEN` holds the single UI lease until the QA app quits. Keep this command running during Computer Use and select the specific **Lectern QA A** or **Lectern QA B** app through the normal approval flow.
- `./scripts/qa-slot.py renew SLOT TOKEN` explicitly restarts the 30-minute lease before expiry. Quit the QA app and run `./scripts/qa-slot.py release SLOT TOKEN` to remove this lease's fixture and build files.

Status and acquire reclaim expired slots once their workers exit. If a slot reports **expired, waiting for cleanup**, let its build finish or quit that specific QA app. See [Local QA slots](Docs/QA-slots.md) for recovery and isolation details.

## Design system

`Sources/LecternApp/Design/Theme.swift` is the source of truth for colours, radii, type and shared components. The Lectern design system on claude.ai is generated from it; never the other way round.

- Use only `Theme` tokens and the shared components: Primary/Secondary/Link/QuietButtonStyle (with `ButtonSize`), `SegmentedControl`, `.lecternField`, `Tag`, `Banner`, `StatusDot`, `ProgressBar`, `.panel()`, `.eyebrow()`, `ShortcutKey`, `Theme.display`.
- No local `ButtonStyle`s, tags, banners or field styles. No `Color(hex:)` or `cornerRadius:` literals in views: use `Theme` colours and `Radius.s/m/l`.
- Need something the system lacks? Add it to `Design/` first, with light and dark values, then use it.
- Check every changed screen in light and dark.
- Whenever a design system re-sync is needed, include a short, copy-ready report for the design agent before the closing marker. Name the tokens and components that changed in code, specify what to update in the design artifact and its export, and flag any intentional exceptions to preserve.
- If you changed anything under `Design/`, end your handoff with "Design system needs a re-sync".
