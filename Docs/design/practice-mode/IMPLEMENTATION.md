# Practice foundation

The topic map reads prepared tasks and completed attempts from the optional `ModuleWorkspace.practice` value. A library without this key opens with plain topic counts. Opening the map does not convert uploads or write progress. Production has no session provider yet.

## Try it in a QA slot

Follow [the slot protocol](../../QA-slots.md) from this worktree. After acquiring an empty fixture and before launching, seed it once. Substitute its absolute fixture path.

```sh
LECTERN_PRACTICE_QA_FIXTURE="/path/to/fixtures/TOKEN" swift test --filter PracticeTests.syntheticLibrary
```

Build and run that lease with `scripts/qa-slot.py`. Open **Psychology & OB → Topic map**.

- In **Motivation and rewards**, open the motivation topic. Enter 2.16 and 2.1, check, revise, then check again. The suggestion should be Partly. Override it with 1. Continue to the matching table. Choose Instrumentality for Mia and Expectancy for Jon. Continue and end early. Only the completed task should appear.
- Open **Practice theme**. The first task is written. Compare it with the solution, select a verdict and continue. Quitting discards the next unfinished task. Relaunch the same lease to check the saved result.
- **Applications** contains linked derivatives and extrema, ordering and a booking grid. The formula fixture recognizes only its listed examples. It does not test equivalence.
- **Further reading** has no tasks. Search for a topic to check hit counts.

## Boundaries for the logic pass

A prepared task carries facts, optional table data and parts associated with stable skill IDs. Pass an ordered collection and an asynchronous checker to `PracticeSession`. The QA factory uses only the test library and is gated by the slot bundle. Replace that factory at the map entry point when the start action is defined. The checker returns per-field feedback or an empty list for self-comparison.

Only the final Continue of a task appends an attempt through a revision-checked workspace write. The session keeps partial responses in memory. An unsuccessful save leaves the answer and verdict available. The map projects history through current visible skill IDs, so undo, deletion and restoration never rewrite attempts. Replaying all completed tasks per session lets a later miss supersede an earlier success for the same skill.

Before production, decide source eligibility and provenance, imports and backfill, task selection and ordering, scheduling, grading including formula equivalence, and how to evolve the draft workspace payload. Review the handoff defaults for missing solutions, drawing, hints and regression on a miss. No generation or backfill runs here.
