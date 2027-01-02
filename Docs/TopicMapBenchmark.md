# Headless topic map benchmark

From a clean checkout on macOS, run `swift test --filter MapBenchmarkTests` for the offline
two-PDF example. The synthetic judge gives A and B 1/3 and C 2/3. These are fixture
assertions only. The live commands below use Lectern's signed-in Codex CLI profile
(ChatGPT, medium effort, Standard service, Fast disabled). They send study materials to
that provider and consume quota. No API billing fallback or app launch is involved.

```sh
swift build --product topic-map-benchmark
bench=.build/debug/topic-map-benchmark
manifest="$HOME/LecternBenchmarks/fixtures/manifest.json"
out="$HOME/LecternBenchmarks/trial-01"
"$bench" validate --manifest "$manifest"
"$bench" generate --manifest "$manifest" --output "$out" --variants A,B,C --repeats 1
"$bench" grade --manifest "$manifest" --output "$out"
"$bench" report --manifest "$manifest" --output "$out"
```

Keep PDFs, answer keys and outputs outside Git. To try the public example, use
`Fixtures/TopicMapBenchmark/manifest.json`. Copy its layout to add a course. Each course
has a unique ID, ordered unique lecture PDFs with increasing slots, one-based page
counts, SHA-256 digests and a rubric path. Paths are relative to the manifest. Only
list approved lectures. Each rubric has versioned, hashed references and unique
objective IDs. Supply a one-based PDF page or a stable non-PDF locator in `reference`.
Use `confirmed` with current lecture evidence, `supplement` for reference-only content,
or `unresolved` for uncertain support. Both latter categories have empty evidence.
Check handwritten references against the original and audit slide locators before freezing.

Use the same options for generation, grading and replay. Select a subset with
`--courses Squares`, set exact model IDs with `--model` and `--judge` (defaults to the
generator model), or pass `--prompts file.json` with string keys `extract` and `verify`.
Use a fresh output directory for changed settings. For three paired trials set
`--repeats 3` on all commands. Rerunning skips identical complete generations and
validated judgments. Preserve an interrupted generation separately before retrying.
`report` never calls the provider. Run from the checkout used to build the executable.

## Arms and artifacts

Each arm imports original bytes into a fresh SQLite library, runs
`JobRunner.generateMap()`, and retains the production split, merge and theme steps.
A uses the stock prompt and existing hierarchy. B extracts independent actions, then
uses their concepts as initial topic labels. C loads the exact B drafts for that trial
and appends a verification pass against each original PDF. Run B before C. C's time
and tokens are incremental, so include B's extraction calls for a standalone estimate.
A versus B changes several instructions at once.

Each run saves the plan, raw requests and responses, PDF hashes, full page counts,
pre-review map, published map and readings. A successful Codex PDF request renders
each page as in the app. A failed or pending request marks the whole deck as unverified.
Delivery does not establish semantic coverage. Inspect optional call failures and
declined merge plans even when the map was published.

The judge receives anonymous skills from both stages, with repeated entries collapsed
and no variant or stage labels. It evaluates each objective once, then projects matches
onto the reading IDs and published UUIDs. The separate support audit checks cited PDF
text layers only. Review its flags, regressions and diagram-heavy pages against the PDFs.
`assessment.json` records all matches and evidence, `lineage.json` records possible
survivors and merge redirects, and `summary.json` records per-objective changes.
Only full matches count. Confirmed coverage excludes unresolved and supplemental items.
Losses are full-to-less-than-full after grouping. Regressions compare final scores
against A within the same trial. Duplicate, unsupported, uncertain and generation usage
counts are course-wide, repeated on section rows. Unknown usage or cost is shown as
`?`. Judge usage is recorded separately in the raw judgment files.
