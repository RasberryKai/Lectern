# Lectern library schema 3

New app libraries and CLI creation/import commands initialize SQLite on an empty root. The raw LibraryStore initializer also supports file-backed fixtures and legacy conversion. Existing libraries require offline conversion. Use the bundled lectern executable from the same build as the app.

## Durable records

| Data | Storage |
| --- | --- |
| Module names, instructions, exam date, plan, archive time, lecture ordering, slots and overrides | Existing modules, lecture_order and slot_overrides rows. Calendar date components remain one value. |
| Lecture identity and PDF edit receipt, timestamps and counts | lectures and lecture_headers. Schema 3 removes both aggregate payload columns. |
| Name, filename, progress override, completion, archive, creation, layout revision | lecture_details. A nullable part count distinguishes a missing list from an empty list. |
| Selection, note, order, skipped slides and PDF parts | slides keyed by page index (the domain identity), skipped_slides by ordinal, pdf_parts by UUID and ordinal. |
| View state including review filters, source and set selections | One versioned lecture_preferences value per lecture. |
| Generated sets and inherited membership | card_sets and card_membership. Derived from origin, split lineage, inherited generation and job order, verified against those records on load. Imported generation IDs can outlive their job. |
| Cards and jobs | Existing ordered entity rows. Versioned JSON keeps card revisions, proposals, solves and undo values with the owning card, and prompts, citations and retry metadata with the owning job. |
| Chats, drafts, sources, summaries, legacy slide threads | conversations by kind, UUID and ordinal. Chat zero is current. Header payloads exclude child collections. |
| Messages and learning points | Ordered versioned rows scoped by conversation. The lecture-wide point owner is separate from thread points even if IDs coincide. |
| Study defaults, module overrides, scheduling, grades, undo and replay | Existing study_preferences, study_overrides, review_events and study_projection. The event stream remains authoritative. |
| Card rules selection and AI accounting | library_settings and usage_attempts replace card-rules-preset.json and per-lecture ai-usage.jsonl. The ledger retains exact lines including partial writes. Readers resolve the last valid entry per attempt. |

Every lecture child is scoped by module and lecture. Foreign keys, uniqueness, ordered counts and identity checks protect reconstruction. Leaf payloads preserve the corresponding Codable contracts and date precision. A change to a single message, card or job need only encode changed entities. Reading a complete lecture still loads its children.

## Files and machine state

PDFs, rendered images, Markdown rule documents, attachments and exports remain files. Frozen job workspaces include snapshot.json, source-search manifests, card/case JSON, PDF context and provider inputs. Their byte paths are part of the retry and provider contract. Legacy provenance preserves original import bytes. Portable backup DTOs, interchange databases, ZIP preferences and Anki output remain interchange formats. Full ZIPs carry the database and assets. Per-lecture and module exports retain their existing scope.

API credentials stay in Keychain. AI provider preferences, appearance and other app defaults stay in UserDefaults. MCP consent is a local security boundary read before opening the database. In-place conversion preserves .mcp-connections.json. Rehearsals and restored backups exclude consent and local client receipts. Missing or corrupt settings default to disabled. Client configs, MCP activity receipts, diagnostics, transport traces, locks, pending PDF/export/backup operations and cutover receipts remain operational files. Source search indexes, thumbnail and row caches can be rebuilt. No network or sync migration runs.

## Offline upgrade and rollback

1. Quit all writers, including CLI jobs and writable MCP sessions. Make a verified separate backup. Ensure there is room for a full copy.
2. Run `lectern rehearse-sqlite-migration LIBRARY NEW_DIRECTORY`. Inspect the report and open the staged Library with this version.
3. Run `lectern cut-over-sqlite LIBRARY NEW_RETENTION_DIRECTORY`. Use sibling locations on the same volume. Versions 1 and 2 upgrade in a private transaction. The converter compares every reloaded lecture before dropping the old columns. Sidecar ingestion checks data in the private candidate before publication. The legacy JSON path also validates recovery, journal replay and asset parity.
4. A synchronized atomic directory swap retains the complete original under NEW_RETENTION_DIRECTORY/Library. Retry an interruption with the same paths. The receipt recognizes publication and preserves subsequent reviews. Old SQLite builds reject schema 3. The Modules marker blocks legacy record creation. Update running app and MCP executables together.
5. To roll back, stop all clients and retain a separate full copy of the current generation first. Restore the pre-upgrade snapshot separately with its compatible build. It contains only reviews and edits through snapshot time. Restoring it cannot include later events. Never swap it back over new work. A current ZIP restored by this build preserves post-upgrade history and requires fresh MCP consent.

## Release validation

The release v2 CLI created an offline demo with four jobs. The v3 CLI upgraded it, and the v2 CLI refused both list and create-module with schema 3. The refused write left the database checksum unchanged. Fresh v3 demo generation, revision, acceptance, chat, distillation, Anki text and portable restore passed with the offline provider. In a separate QA slot the Mac app loaded the migrated demo and graded its card. The reopened database held one event. Automated tests cover cancellation, both historical SQLite schemas, repeat cutover after grading, pre/post-cutover restore, archive, MCP opt-in, revocation and scoped writes. Live provider checks were skipped.

### Synthetic timings

Use the release compilation instructions in [Storage-v2](Storage-v2.md#synthetic-benchmark) and the unchanged scripts/benchmark-storage.swift. The baseline core has the source tree of e29ba9f, candidate core 8a3068b. macOS 27.2.1 arm64. Each fresh synthetic library contained 108 lectures, 27.40 MB encoded including 23.72 MB jobs, 18.95 MB prompts, 2.12 MB cards and 1.18 MB chat. Largest lecture 5.38 MB. No PDF or network. Three warmups and 30 measured operations per row per run. Rows opens a fresh store. Grade excludes looking up the entry. Measurements ran sequentially after builds, UI tests and copy verification ended. Other system activity was uncontrolled. Each cell gives p50 / p95 wall milliseconds in execution order.

| Operation | v2 A | v3 A | v3 B | v2 B |
| --- | --- | --- | --- | --- |
| verdict | 9.29 / 9.46 | 8.75 / 9.09 | 8.80 / 9.10 | 9.19 / 9.41 |
| edit | 9.43 / 9.80 | 9.21 / 9.80 | 8.97 / 9.15 | 9.39 / 9.64 |
| job | 8.32 / 8.56 | 8.61 / 9.09 | 7.81 / 7.88 | 8.23 / 8.41 |
| chat | 8.18 / 8.39 | 8.35 / 8.50 | 7.61 / 7.76 | 8.16 / 8.34 |
| rows | 67.47 / 71.42 | 70.99 / 72.09 | 67.60 / 68.16 | 70.99 / 71.59 |
| study | 56.75 / 58.75 | 56.14 / 56.59 | 59.70 / 61.02 | 55.78 / 56.19 |
| grade | 7.99 / 8.38 | 1.68 / 2.29 | 1.89 / 2.27 | 8.07 / 8.42 |

A separate --study-only run in v3, v2, v2, v3 order pooled 120 samples per operation per version using nearest ranks 60 and 114. Study was 58.38 / 59.67 ms on v2 and 58.36 / 59.48 ms on v3. Grade was 8.32 / 8.99 and 2.03 / 2.61 respectively. Individual runs vary. These synthetic observations do not predict timing for a particular library. The first candidate had slower Study reads. The final adapter reuses prepared statements within the lock and checks the current card directly for grading.
