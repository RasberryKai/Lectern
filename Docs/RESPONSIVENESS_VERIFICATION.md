# Lectern responsiveness verification

## Offline baseline and comparison

From the repository root, build the benchmark CLI and create the two fixtures once. Reuse those exact directories for each build. The benchmark copies a fixture before every sample and takes its measurements inside the copy. It uses an injected provider that emits a one-paragraph answer 500 ms after entry.

```sh
performance_dir=$(mktemp -d)
swift build --disable-sandbox -c release --product lectern
candidate=$(swift build --disable-sandbox -c release --product lectern --show-bin-path)/lectern
"$candidate" benchmark prepare "$performance_dir/small" small
"$candidate" benchmark prepare "$performance_dir/large" large
"$candidate" benchmark run "$performance_dir/small"
"$candidate" benchmark run "$performance_dir/large"
```

The default sample counts are 30 independent launch processes, 100 Review sequences and 100 two-turn Chat sequences per fixture. Pass three explicit counts after the fixture path to run a subset. `30 100 0` runs launches and Review. `0 0 5` runs five Chat sequences. The command prints successful and failed counts, nearest-rank p50 and p95, and the range of recorded work counts.

To compare against the original `dev` checkout, add these same three harness source files to a separate copy of `eb02f3c` and compile with `-DLECTERN_PERFORMANCE_BASELINE`. This selects the original startup ordering and Review dispatch sequence. The baseline uses the original app and core sources.

```sh
mkdir "$performance_dir/baseline"
git archive eb02f3c | tar -xf - -C "$performance_dir/baseline"
cp Sources/LecternTool/main.swift Sources/LecternTool/PerformanceBenchmark.swift \
   Sources/LecternTool/PerformanceFixture.swift "$performance_dir/baseline/Sources/LecternTool/"
(
  cd "$performance_dir/baseline"
  swift build --disable-sandbox -c release --product lectern -Xswiftc -DLECTERN_PERFORMANCE_BASELINE
  baseline=$(swift build --disable-sandbox -c release --product lectern --show-bin-path)/lectern
  "$baseline" benchmark run "$performance_dir/small"
  "$baseline" benchmark run "$performance_dir/large"
)
```

The small fixture has 2 modules × 4 lectures, 20 pages and 30 cards per lecture. The large fixture has 12 × 15, with 80 pages and 120 cards per lecture. Both include archived records, unfilled planned slots, two generated card sets, revision histories, solve exercises and separate text and image-heavy PDFs. The large fixture includes a 250-message lecture and 10,000 study events in the first module. The fixture fixes the clock and time zone used by dashboard and Study calculations. Tests of app-owned writes use the running clock so that normal revision checks remain active.

| Scenario | What the CLI measures and checks |
| --- | --- |
| Library launch | A fresh process takes the library session lock and uses the release's core startup ordering. It reports bootstrap, row projection, the deferred recovery where applicable, the Study catalog and lookup of rows for the selected module. It checks active, archived and selected-module row counts and Study history. Child wall time includes process entry and exit, including completed deferred work. |
| Review | The lecture session saves ten alternating Approve and Mark bad actions, starting with a dirty card, then undoes the last verdict. The suite reloads the lecture and checks verdicts, order, the staged edit and unaffected cards. These are sequential durable operations. |
| Chat | The lecture session submits the same one-slide question twice in an idle queue. It measures entry into the provider, first plain-text emission, return from enqueue plus session refresh, and completed save. It checks distinct message identities and two durable, successful replies. The candidate reports chat page renders and cache hits after each turn. |

## Recorded core measurements

Release arm64 runs on a 36 GB M3 Pro MacBook Pro, macOS 27.2.1 (26B131), Low Power Mode off. The candidate measurements used the first integrated app package's signed helper, SHA-256 `db6dfe6219fb33ecb994b945a2b546ae44b69ed9005c1eec6e7082a6eafe5323`. Each value is p50 / p95 in milliseconds. Fresh CLI processes use a fresh fixture copy with uncontrolled macOS file caches. Background system load was uncontrolled. The large baseline launch batch overlapped build work and has a wider tail.

| Scenario | `dev` small | Candidate small | `dev` large | Candidate large |
| --- | ---: | ---: | ---: | ---: |
| Core startup to first module rows | 81.27 / 87.06 (30) | 16.55 / 19.99 (30) | 6,348.21 / 10,858.29 (30) | 623.75 / 785.65 (30) |
| Warm module row lookup | 5.79 / 5.99 (30) | <0.01 / <0.01 (30) | 87.33 / 146.46 (30) | <0.01 / <0.01 (30) |
| Dirty card verdict commit | 13.16 / 15.69 (100) | 3.03 / 3.51 (100) | 114.32 / 141.03 (100) | 13.91 / 20.49 (100) |
| Ten verdicts and Undo commit | 76.62 / 89.14 (100) | 31.71 / 35.70 (100) | 674.84 / 809.70 (100) | 187.67 / 230.43 (100) |
| First question to provider entry | 1,445.46 / 2,391.69 (10) | 1,872.74 / 3,207.53 (10) | 5,573.80 / 5,600.01 (5) | 7,439.88 / 13,144.33 (5) |
| Repeated question to provider entry | 1,493.67 / 3,400.77 (10) | 135.88 / 319.54 (10) | 5,456.87 / 5,488.02 (5) | 551.50 / 1,383.85 (5) |
| Repeated question to provider text emission | 1,993.88 / 3,914.37 (10) | 658.43 / 837.24 (10) | 5,974.45 / 5,993.56 (5) | 1,076.87 / 1,892.62 (5) |

Both builds had zero failed functional samples. The candidate's unchanged row refresh took 0.84 / 1.03 ms on the small fixture and 13.02 / 17.46 ms on the large fixture. The corresponding Study refresh took 0.78 / 0.90 ms and 15.24 / 23.49 ms. Cold and warm refreshes returned equal results.

The first question rendered 20 pages on the small fixture and 80 pages on the large fixture. The repeated question added zero renders on both. The large fixture reused 40 frozen page images and another 40 memory-resident images. The approximate resident image memory for the small and large cases was 47 MiB and 94 MiB respectively. All Chat samples reached the provider twice and saved two answers.

Warm provider entry missed the 300 ms p95 target on both fixtures. The large fixture also missed the 850 ms first-text target, measured at provider emission before presentation. Desktop timing gates and the full 100-pair chat sample set remain open.

The initial cold chat slowdown on the small fixture did not reproduce in a second 10-pair comparison. `dev` cold provider entry measured 1,750.30 / 4,775.99 ms and the candidate measured 1,589.00 / 1,951.38 ms. Candidate warm provider entry was 131.48 / 484.35 ms and warm first-text emission was 647.68 / 984.63 ms. Both builds had zero failed samples.

The large-fixture cold slowdown persisted in a second 5-pair comparison. `dev` cold provider entry measured 7,053.68 / 10,891.19 ms and the candidate measured 8,789.57 / 12,783.39 ms. Candidate warm provider entry was 542.43 / 680.47 ms and warm first-text emission was 1,050.87 / 1,212.18 ms. There were zero rerenders on repeated sends and zero failed samples. Host load varied across batches, so the numbers establish an open cold-preparation regression without isolating its cause.

## Desktop release gates

In a Release smoke check with an isolated large-fixture app, the native accessibility tree exposed selectable library and lecture rows, including unfilled planned slots. Rapid module switching ended on the intended module. Keyboard Approve, Mark bad and Undo selected the expected editor. Slide navigation showed the matching PDF page and zoom changed the displayed scale. New Chat focused an empty composer and accepted a second draft. Stop during preparation restored the submitted draft. The fixture provider completed an uncancelled answer, then exposed a partial answer on a later turn before completion and preserved that partial text when stopped. These checks used an earlier candidate build before the final ordering fixes and did not measure presented-frame latency.

These CLI samples measure backend boundaries. Presented frames, keyboard focus, scroll and selection, VoiceOver, Reduce Motion, offline launch and stop races still need a native Release build in a disposable macOS user or VM. Use the same fixtures, `LECTERN_LIBRARY_ROOT` and `LECTERN_SKIP_LEGACY_IMPORT=1`. Keep preferences, Keychain and app caches inside the disposable account. Record cache state, refresh rate, power mode, build, and any background load. Record screen frames and correlate them with `com.lectern.mac` signposts from the `Responsiveness` and `PDF` categories. For storage qualification, rerun these scenarios once each migration-owned adapter supports the equivalent fixture and coordinate interruption, restore and conflicting-write cases with the storage owner.

## SQLite integration surface

The existing JSON adapter builds `LibraryStore.libraryRows(now:timeZone:)` from per-lecture projections and checks file identity before reusing them. The SQLite implementation can supply `LibraryRowsSnapshot` from indexed data and invalidate it through committed revisions. Preserve the active and archived ordering, slots, progress and running-job state that the app currently reads. `LibraryService.prepareForLibraryAccess()` defines the safe-read boundary and the runner gates AI actions until interrupted jobs are recovered.

Review submits the lecture session's guarded command through `LibraryStore.scopedLectureTransaction`. New Chat and job enqueue also depend on a single authoritative transaction for their outgoing and incoming state. Keep card revision and PDF layout conflict checks, transaction results, and immutable inputs when replacing those calls with SQLite operations. The existing job snapshot stays the retry input. The image cache reuses derived assets and the storage migration owns durable library data and recovery. The bulk study-history helper seeds an isolated JSON fixture through one real grade followed by a journal replay. Use the same logical fixture and replay checks when qualifying the SQLite adapter.
