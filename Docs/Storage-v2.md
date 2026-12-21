# SQLite lecture storage v2

The library still uses LCTR, DELETE journaling, FULL synchronous writes and the library lock.
The database user version is 2. Logical Lecture, job and card DTOs remain version 1.
The residual lecture payload has version 2, empty jobs and cards, and a sentinel date.
The header owns the modification date and counts. Child rows carry an ordinal and
the complete versioned value, keyed by module, lecture and entity UUID. Study still
keys history by module and card, so two lectures in a module cannot own the same
card ID. A collision stops conversion. Search uses a disposable v2 index keyed by
module and lecture. A selection with ambiguous bare lecture IDs is rejected.

Edits load the complete value under the existing lock. The connection remembers
one preceding value to compare before saving. Changing a single card normally
updates its row and the header. Reordering deletes moved rows before inserting
their new positions. Study projection, journal, PDF aliases, applied edit markers,
prompts, chat edits, solve pools, revisions and retry files retain their existing formats.
A portable lecture DTO still does not bundle the job directory. Use a whole ZIP to
preserve retry inputs.

## Offline upgrade and recovery

1. Close writers. Export Download Backup with the old app and verify its ZIP and
   preferences in an isolated restore. Allow room for the original, copy, rollback
   journal and retained backups on the same volume. The CLI does not collect app
   preferences or estimate free space.
2. Run `lectern rehearse-sqlite-migration INPUT NEW_DIRECTORY` on a closed
   fixture or ZIP. Check the report and open the staged Library with a compatible
   build. A rehearsal omits local MCP state and requires fresh opt-in.
3. For an explicit cutover run `lectern cut-over-sqlite LIBRARY NEW_RETAINED_DIRECTORY`.
   Ordinary opens refuse SQLite v1. JSON libraries still support their original
   storage path. Upgrading a v1 backup happens in staging before restore.
4. The session and library locks protect the source. The candidate is copied,
   upgraded in a single transaction, reconstructed and validated. Both lock
   inodes are linked before a synced receipt and directory swap. The original
   survives at `NEW_RETAINED_DIRECTORY/Library`. Local MCP sharing is reset.
5. On interruption repeat the command with the same paths. Before publication
   an existing ready candidate is set aside and rebuilt from the locked source.
   After publication the paired directory identities and v2 open guard prevent a
   second swap. A mismatch stops the command. Interrupted hidden working folders
   can remain after a forced process exit. Inspect them before cleanup.
6. Before accepting writes check order, Study, PDF, retry and backup restore.
   The old executable refuses v2. Never lower user_version. Restoring a pre-upgrade
   snapshot restores only its earlier reviews. If later work exists, preserve a
   whole v2 backup and repair forward. Restore keeps the replaced library and
   preferences separately. There is no reverse exporter or history merge.

## Synthetic benchmark

Use the same script against release builds of both revisions on macOS arm64.
With the Xcode SwiftPM layout used for this run, execute the following from the
candidate checkout, setting CHECKOUT to each checkout in turn.

```sh
swift build --package-path "$CHECKOUT" -c release --product lectern
d=$(swift build --package-path "$CHECKOUT" -c release --show-bin-path)
swiftc -O -parse-as-library -target arm64-apple-macos26.0 -I "$d" \
  "$d/LecternCore.o" scripts/benchmark-storage.swift -o .build/bench
.build/bench
```

Each run creates a new temporary library and removes it on exit. One module has
108 synthetic lectures, 1,170 failed chat jobs and 1,404 approved cards. ASCII
prompts, diagnostics, feedback and chat summaries approximate byte distribution,
not content or natural language complexity. The 27.40 MB of encoded lectures
includes 23.72 MB of jobs (18.95 MB of prompt strings), 2.12 MB of cards and
1.18 MB of chats. The largest lecture is 5.38 MB with 5.10 MB of jobs.
There are no PDFs, external providers or network requests.

Measure wall time per awaited operation with three warmups and 30 samples in
fixed order. Verdict and edit use LectureSession on the largest lecture. Job
updates change a finish date through updateLecture and the reducer. Chat changes
the draft. Rows creates a fresh store and loads library rows, a launch proxy.
Study loads the catalog. Grade excludes selecting the entry. These are warm
filesystem timings including decode, validation, serialization and commit.
They do not measure app startup, lock hold time alone or device-specific gains.

## Compatibility rehearsal

On macOS 27.2.1 arm64, a release CLI from dev 6efffa5 generated the offline
two-page demo with its fake provider and converted it to SQLite v1. The candidate
CLI converted that fixture to v2 and repeated the same cutover. One card and
four jobs remained. The v1 CLI rejected create-module with “Unsupported library
schema 2.” The database checksum was unchanged. To simulate a stop after the
ready receipt, the same private directory pair was returned to its pre-swap
positions. The v1 CLI added a module. Retrying rebuilt the candidate and both
modules survived, with clean integrity and foreign key checks.

The SQLite migration tests inject cancellation during row conversion and check
the original database bytes. They also grade after conversion, repeat cutover,
restore a pre-cutover ZIP (zero reviews), then restore the later ZIP (one review).
Generation retry and solve-case undo tests now exercise conversion between
failure and retry or between application and undo. These checks do not simulate
power loss, disk exhaustion or every operating system error.

The release package passed strict signature verification. Its bundled CLI ran
the offline PDF, generation, revision, approval, Ask, Distil, Anki and portable
restore demo on a migrated database. In Lectern QA A, the migrated demo
showed one new card and its slide 1 link. Editing the answer and choosing
Got it completed Study and showed the next review in 10 minutes. After quit,
a read-only check found the edited answer, three revisions, four jobs, one
review event and a clean integrity check. The QA lease was released. Retry,
solve undo, citation lookup and whole-ZIP restore were exercised in automated
tests, not through live providers or the Mac file picker.

### Release timings

Apple Swift 6.4, arm64, macOS 27.2.1. Compare dev 6efffa5 with candidate deea6f1.
The runs were sequential in v1, v2, v2, v1, v1, v2 order after this checkout's
builds finished. A separate QA build was active on the shared Mac during part of
the measurement, and the first pair overlapped the UI smoke test. These are
uncontrolled measurements. Each cell gives p50 / p95 milliseconds.

| Operation | v1 A | v2 A | v2 B | v1 B | v1 C | v2 C |
|---|---:|---:|---:|---:|---:|---:|
| Verdict | 57.3 / 111.3 | 12.1 / 15.5 | 10.4 / 16.0 | 39.0 / 40.7 | 57.1 / 89.3 | 10.3 / 11.3 |
| Edit | 43.0 / 51.2 | 13.3 / 15.8 | 11.7 / 15.7 | 40.2 / 54.9 | 70.6 / 129.9 | 10.3 / 10.8 |
| Job | 37.0 / 43.6 | 11.4 / 13.7 | 10.4 / 16.8 | 36.6 / 49.8 | 59.6 / 82.0 | 9.0 / 9.4 |
| Chat | 33.2 / 41.5 | 11.0 / 14.4 | 8.9 / 9.5 | 32.9 / 39.1 | 39.1 / 54.6 | 9.0 / 9.3 |
| Rows | 193.2 / 274.6 | 92.0 / 226.5 | 80.2 / 103.7 | 124.4 / 145.4 | 155.7 / 173.7 | 87.8 / 94.0 |
| Study | 162.3 / 180.2 | 209.6 / 395.5 | 84.0 / 157.1 | 95.3 / 148.9 | 132.8 / 142.3 | 72.1 / 132.9 |
| Grade | 12.5 / 15.0 | 10.0 / 10.6 | 10.5 / 17.9 | 10.7 / 11.5 | 10.8 / 12.8 | 9.9 / 10.8 |

Card edits and job writes improved in every pair. Full hydration remains on
the read path. Study p95 increased in the first two pairs and grade p95
increased in the second. The proposed 5% regression limit is not established.
Repeat under controlled load before release. The later UUID map parity fix
runs only during v1 conversion and was outside these timed operations.

## Study and grading follow-up after #75 and #76

Compared dev 2623cc3 (v1) with 54f5140 (v2) using the same release build
instructions above and `.build/bench --study-only`. Each process seeds a new
108-lecture fixture. It times Study catalog loading and grading only, in that
order, with three warmups and 60 measured calls each. Grading uses the first
approved entry with early review enabled and excludes fetching the catalog.
Times below are nearest-rank p95 milliseconds pooled from the individual samples.

| Comparison | Samples per operation per version | Study v1 | Study v2 | Grade v1 | Grade v2 |
|---|---:|---:|---:|---:|---:|
| All eight pairs | 480 | 179.205 | 128.421 | 21.966 | 18.380 |
| Four matched pairs | 240 | 165.779 | 121.881 | 19.002 | 17.852 |

I ran two blocks of v1, v2, v2, v1, v2, v1, v1, v2 after builds and tests
finished. Preliminary attempts to wait for an idle Mac and match the second
run to the first were discarded before starting these blocks. Each run waited
for five consecutive one-second iostat samples with at least 40% CPU idle.
Process names were sampled about once a second to exclude Swift and Xcode
builds and tests. A pre-existing idle test helper was ignored at 0% CPU.
No concurrent build or test was detected in either block. The shared Mac
still had other work. CPU idle includes the benchmark itself and does not
control for thermal state, disk contention or brief activity between samples.

For the secondary comparison, select runs with minimum idle at least 25%
and mean idle at least 35%. Match as many v1 and v2 runs as possible without
replacement within three percentage points of mean idle, minimizing total
absolute idle difference. Matching used CPU data only, after measurement.
The v1/v2 run IDs were 3/4, 8/7, 11/9 and 13/12. See the
[raw samples](Storage-v2-samples.json) for milliseconds and CPU idle percentages.

Study p95 fell in all eight chronological pairs. Pooled matched p95 fell
26.5% for Study and 6.1% for grading. Both pooled results satisfy the proposed
5% ceiling. Grading p95 changed by +2.1%, −34.1%, −11.8% and +7.6% in the
matched pairs. One exceeded the ceiling, so a consistent per-run grading
bound is unproven. These fixture measurements do not predict personal results.

The integrated build passed Swift tests (399 core and 59 app reported,
three live-provider skips), the separate MCP script with real helper processes,
release packaging and signature verification. The packaged CLI converted a
new dev demo, repeated cutover, listed its lecture and passed the full offline
demo. The dev CLI refused a v2 write with unchanged checksum. SQLite reported
clean integrity and foreign keys. The interactive QA A smoke above predates
these upstream merges.
