# Library schema 6

Lectern stores each module’s notes, evidence, removed notes, Undo history, correction cues, exam hint date and instruction transfer status in the new `module_knowledge` table. A missing row means no notes and no completed transfer. Existing module instruction text stays in its original column. The workspace and conversation records carry optional file receipts, note receipts and practice follow-ups. Historical learning points and suggestions remain readable by the storage layer.

## Upgrade and recovery

Before an in-place upgrade of a version 3, 4 or 5 SQLite library, Lectern takes the library lock and verifies the source database. It writes a private copy of the database in **Upgrade Backups** beside the library. The backup name includes the previous schema version and a content hash prefix. A retry can reuse the same verified copy. A failed backup stops the upgrade. The schema changes and user version commit together.

The upgrade leaves PDF and other asset files in place. The database copy alone is not a complete library export. Keep the matching asset tree with any recovery copy. When testing recovery, use a separate library directory and preserve the upgraded database and all later edits.

## Instruction transfer

The schema upgrade makes no AI calls. An active module with nonblank legacy text prompts on first open. Before transfer, AI actions continue to receive the original text even when started elsewhere. Start requests boundaries once and checks the sequence of words, punctuation and repetitions. A failure leaves the original intact and offers a local transfer as one note. The transfer rechecks the original text under the library lock and saves the sourced notes and completion marker in a single transaction.

After transfer, the original stays in the database for recovery. Active notes become the module context. Editing, removing or undoing a note never clears the transfer marker. Archived modules defer the prompt until restored.

## Regression checks

`ModuleKnowledgeTests` exercises an upgrade, verifies the database copy, tests multiple modules including empty and archived cases, and checks the actual module request before and after transfer and edits. `ModuleNotesToolTests` covers note provenance, stale IDs and transactional rollback. `ModuleNotesMCPProcessTests` exercises the local MCP executable, including consent, replay and Undo.
