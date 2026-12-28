<p align="center">
  <img src="Docs/images/cover.png" alt="Lectern: from lecture slides to exam-ready. Three app windows show a module page, a graded practice exercise and a topic map." width="100%">
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-26-3e5c41" alt="macOS 26">
  <img src="https://img.shields.io/badge/Swift-6-3e5c41" alt="Swift 6">
  <img src="https://img.shields.io/badge/UI-SwiftUI-3e5c41" alt="SwiftUI">
  <img src="https://img.shields.io/badge/package_dependencies-0-3e5c41" alt="No package dependencies">
  <img src="https://img.shields.io/badge/library-stored_locally-3e5c41" alt="Library stored locally">
</p>

**Lectern is a native macOS study app that covers the whole path from lecture PDF to exam.** It turns slides into source-linked flashcards, schedules them with spaced repetition, maps every skill a course expects, and grades worked answers to show which skills hold up.

Generic AI chats forget the course. Flashcard apps don't know the slides. Lectern keeps lectures, notes, cards, old exams and progress in one local library, and every AI feature works from that material.

## What it does

### Turn slides into cards worth learning

<img src="Docs/images/review.png" alt="Reviewing a generated flashcard next to an AI chat about the lecture">

- **Generate cards** from selected slides, notes and extra files. Cards link back to their source slides.
- **Stay in control.** Review every card, revise it with AI, compare changes word by word, and undo.
- **Ask AI with real context.** Mention slides, cards or other lectures with `@`, attach images and PDFs, and get answers with citations. Chats keep running in the background.
- **Keep what clicked.** Explanations you understood become learning points and card drafts.
- **See the gaps.** Coverage view shows which slides have cards and which don't.

### Know everything the exam can ask

<img src="Docs/images/topic-map.png" alt="Topic map with themes, skill levels, an explanation, a worked example and links to lecture pages">

- **Topic maps** read a module's lectures and organise them into themes, topics and testable skills, each cited to lecture pages.
- **Old exams and worksheets** are matched to those skills, including questions the lectures never covered.
- **Explanations and worked examples** are written per topic from the cited pages.
- **Editable by conversation.** Ask AI proposes changes to the map. Nothing changes until you apply them.

### Practise, get graded, improve

<img src="Docs/images/practice.png" alt="A calculus answer graded as partly correct, with the mistake marked and the affected skill shown">

- **Practise a topic, theme or module** with your own worksheets first, then new AI-written exercises for the skills that need work.
- **Get feedback on the working, not just the result.** Lectern marks the mistake, explains it and offers a worked answer.
- **Check fixed answers locally.** Known numbers and choices don't need an AI grader. Written answers are graded against a reference solution and rubric.
- **Track real mastery.** Skills move from *Not yet* to *Shaky* to *Solid*, and only two good, unassisted sessions make a skill Solid.

### Remember it until exam day

<img src="Docs/images/study.png" alt="Studying a flashcard with Got it and Missed buttons showing the next review interval">

- **Spaced repetition with FSRS-6**, the scheduling model family used by Anki, with an adjustable retention target (90% by default).
- **Exam-aware planning** shows the lectures per week and cards per day needed to finish in time.
- **Anki export** as a ready-to-import `.apkg`, with one subdeck per lecture.

### Connect your own AI tools

A built-in **MCP server** gives Claude, Codex and other local clients scoped access to lectures, topic maps and study plans. It has 14 tools, access is granted per module, and editing is off by default. [Set it up](Docs/MCP.md).

## Engineering highlights

| Area | What's there |
| --- | --- |
| **Native app** | About 59,000 lines of Swift in one package: a UI-independent core, a SwiftUI app and a CLI. Swift 6 language mode with strict concurrency. No third-party packages; MathJax is bundled for formulas. |
| **AI pipeline** | One provider interface over Claude Code, Codex and the Anthropic API. Structured outputs are validated before they are saved. Jobs can be cancelled and retried, and each run has a local diagnostic trace. |
| **Grounded retrieval** | Lecture text and approved cards are indexed in SQLite FTS5 with BM25 ranking. All three AI backends share the same scoped search and read tools. |
| **Scheduling** | A Swift port of the FSRS-6 memory model, tested against fixtures from the Python reference implementation. |
| **Data safety** | Local SQLite library, transactional migrations with a verified backup first, and full-library ZIP backup and restore. |
| **Testing** | About 670 test cases across the core and the app, covering migrations, concurrency, AI contracts and UI state. Separate QA builds run on disposable data. |
| **Design system** | Shared tokens and components for light and dark mode, defined once in [`Theme.swift`](Sources/LecternApp/Design/Theme.swift). |

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Docs/images/flow-dark.png">
  <img src="Docs/images/flow-light.png" alt="How Lectern fits together. Lecture PDFs become flashcards, which feed spaced repetition. Lecture PDFs, old exams and worksheets build the topic map, which feeds graded practice. Practice results update the skill levels on the map." width="100%">
</picture>

## Privacy

The library lives on your Mac and Lectern has no server or account of its own. AI features send the material needed for a request to the provider you choose. API keys are stored in the macOS Keychain.

## Run it

You need macOS 26 and Xcode 26. AI features need Claude Code, Codex or an Anthropic API key.

```sh
git clone https://github.com/RasberryKai/Lectern.git
cd Lectern
./scripts/package-app.sh
open .build/Lectern.app
```

Run the tests with `swift test`, or try the core workflow offline with `swift run lectern demo`.

## Project status

Lectern is in active development, and there is no packaged download yet. AI-written exercises and solutions can contain mistakes, so Lectern shows the sources and leaves the final call to the learner.

## Documentation

- [Development guide](Docs/DEVELOPMENT.md): setup, tests, AI backends, importing older data
- [MCP connections](Docs/MCP.md): connecting Claude or Codex, permissions
- [Scheduler](Docs/study/SCHEDULER.md): how reviews are planned
- [Practice and skill evidence](Docs/Practice-skill-evidence.md): how grading affects skill levels
- [Storage](Docs/Storage-v4.md) and [AI diagnostics](Docs/AI_DIAGNOSTICS.md)

---

Designed and built by [Kai Küppers](https://github.com/RasberryKai). Images show the interface design with sample data.
