# Module and topic map QA

Use a separate Sol session on this checkout. Only use the named Lectern QA application and its leased fixture. Do not launch the normal release app or use a real library.

## Seed a disposable fixture

Follow AGENTS.md and Docs/QA-slots.md. Keep the acquiring shell alive. After acquire, set FIXTURE to the returned fixture directory containing the empty Library folder. Run this from the checkout before the slot build.

~~~sh
LECTERN_TOPIC_QA_FIXTURE="$FIXTURE" swift test --disable-sandbox --filter TopicMapFixtureTests.incrementalAndBatchAgreeOnSixLectures
test -f "$FIXTURE/Library/lectern-ask-fixture"
~~~

The constructor only accepts an empty slot library in a 64-character lease directory. It creates a private SQLite library, synthetic one-page PDFs, and an opt-in marker for the local scripted provider. No keys, networks, or real coursework are required. If the seed fails after creating files, use a fresh lease. Use the slot script to build, run, renew and release as documented.

## Compare both appearances

Use the HTML and stills in Docs/design/module-topic-map as references at 1600 × 1220. Repeat at a smaller laptop window. Record the slot, commit, appearance, dimensions and screenshots for each mismatch.

1. Psychology starts with planned slots and no imported lectures. Check for no Generate button and a Choose files footer. Test dropping a PDF on the list and the separate practice target. Verify secondary row actions, header artwork and sidebar tiles.
2. Business Law has six lecture PDFs and no map. Generate, wait for a progress update and stop. Check that Generate returns, then run to completion. The scripted reader waits one second per uncached lecture. Open a part twice and check the example and page preview.
3. Financial Accounting has a map, an exam with one matched and one unmatched question, and saved examples. Check Focus next, unmatched questions, lecture and practice sources, the info box, Undo and Got it. Use ⌘⇧A to open Ask AI. Send the exact text **qa-hide** to hide Compare depreciation methods, and **qa-fail** for a failed answer. Each answer takes four seconds, so Stop can be tested. Check the empty state, New chat, Earlier chats, resizing, and that closing the sidebar keeps the draft and a running question. Check hidden parts, Undo, and persistence after navigation.
4. In Financial Accounting, switch Old exam 2024 to Exercises. Focus next and the uncovered exam question should disappear. Switch back, then remove the PDF. Drop a new disposable PDF into practice material. The scripted classifier waits two seconds and returns one uncovered exam question. Verify Reading, row menu and correction.
5. Check General live preview with a long title, exam date, every colour, icon and picture. Cancel once, then Save and reopen. Check both Study columns and autosave, both Export panels, and small-window scrolling. Check that the progress fill and chevron use 150 ms ease-out and no motion with Reduce Motion.
6. Verify that no solve creation or card-type controls appear. Confirm that a flashcard can still be created, studied and exported. Report any unreachable scenario or missing fixture.
7. Open Large topic map (110 topics, 550 parts, nothing explained yet). Open a part: the text appears in steps over eight seconds instead of all at once. While it is being written, open other parts and topics. Every row must respond, and the first part must be complete when you return to it.

The fixture proves deterministic interaction paths. Real Financial Accounting topic quality, provider reliability and scanned-PDF interpretation need separate validation.
