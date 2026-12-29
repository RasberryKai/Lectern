# Every board

Each is `boards/<name>.html` and `screens/<name>.png`. Titles are the ones from the design canvas, in its order.

## How it fits together
- `HowItWorks`: How it works
- `HowItLearns`: How it learns

## The module page
- `ModuleNew`: New module, nothing noted yet
- `ModulePage`: Module page
- `ModuleTold`: Ask AI open, after you told it something
- `FileReading`: You add a file: Lectern doesn’t know yet what it is
- `FileTopics`: It turned out to be an old exam: comparing topics
- `FileNotes`: Then at what it knows
- `ExamAdded`: Old exam read: one receipt, one question where the message box was
- `ExamOther`: Question: you pick Other and type
- `ExamAnswered`: Question answered, the message box is back
- `ExamUndone`: Old exam undone
- `SummaryAdded`: You add a summary
- `TypeMenu`: Changing the type of a file
- `TypeChanged`: Summary is a lecture now
- `LectureReading`: You add another file: Lectern doesn’t know yet what it is
- `LectureTopics`: It turned out to be a lecture: it moves up to the lectures
- `LectureRead`: Lecture read, open it when you want

## Moving the module instructions, once per module
- `MoveStart`: First time you open a module that has instructions
- `MoveRunning`: Moving
- `MoveFailed`: If the AI doesn’t answer
- `MoveTip1`: Then What Lectern knows opens: hint 1
- `MoveTip2`: Hint 2
- `MoveTip3`: Hint 3, in the sidebar

## What Lectern knows
- `FirstTime`: First time
- `Noting`: Noting this down
- `Noted`: Notes added
- `AddNoteEmpty`: Add a note: opens at the bottom
- `AddNote`: Add a note: written
- `NoteChanged`: A note changed
- `Evidence`: Where a note comes from
- `FilledByClaude`: Filled by Claude
- `ThreeWeeks`: 3 weeks before the exam
- `ThreeWeeksTold`: 3 weeks before, after you told it

## Making cards
- `CardsMade`: Cards made, notes used
- `CardsTold`: Telling it something in a lecture

## Correcting cards
- `CorrectOnce`: First card: changed, not noted
- `CorrectTwice`: Second card, same wish: noted
- `NoteUndone`: Note undone
- `CorrectFact`: A wrong fact: never noted
- `CorrectAll`: Meant for every card: noted at once

## After practice
- `AfterPractice`: After practice
- `AfterPracticeSkipped`: One thing skipped

## The main screens in dark
- `HowItWorksDark`: How it works, dark
- `ModulePageDark`: Module page, dark
- `FileTopicsDark`: It turned out to be an old exam: comparing topics, dark
- `ExamAddedDark`: Old exam read: one receipt, one question where the message box was, dark
- `LectureReadDark`: Lecture read, open it when you want, dark
- `MoveStartDark`: First time you open a module that has instructions, dark
- `MoveTip1Dark`: Then What Lectern knows opens: hint 1, dark
- `FirstTimeDark`: First time, dark
- `NotedDark`: Notes added, dark
- `CardsMadeDark`: Cards made, notes used, dark
- `CorrectTwiceDark`: Second card, same wish: noted, dark
- `AfterPracticeDark`: After practice, dark

## Every UI element
- `ElementsPage`: Elements on the pages
- `ElementsSidebar`: Elements in the sidebar
- `ElementsPageDark`: Elements on the pages, dark
- `ElementsSidebarDark`: Elements in the sidebar, dark

## Every animation, playing
- `AnimMove`: Moving the module instructions. Repeats while the AI works. A line leaves the page, then its note is written on the right. 3.6 s, 0.55 s apart.
- `AnimReading`: 1. Reading upright pages. Repeats. The lines draw one after another: 2.4 s, 0.24 s apart, ease-out.
- `AnimSlides`: 1. Reading landscape pages. Repeats. A slide is read line by line, then moves off the stack. 2.4 s.
- `AnimTopics`: 2. Comparing with your topics. Repeats. It goes down the topics, 0.4 s apart. The ones that match fill. 2.4 s.
- `AnimNotes`: 3. Checking what Lectern knows. Repeats. It goes down the notes, then writes a new one. 2.4 s.
- `AnimNoting`: Noting this down. Repeats. Same drawing as reading a file.
- `AnimBar`: File being read, on the module page. Repeats. The bar slides back and forth: 1.3 s, ease-in-out.
- `AnimLand`: New notes land in the list. Once in the app, on repeat here. Each note 0.3 s, 0.26 s apart, 0.7 s after “Noting this down” starts.
- `AnimLearn`: Something gets noted. Once in the app, on repeat here. The block lands in 0.3 s. Same block for everything that gets noted.
- `AnimAsk`: The AI asks a question. Once in the app, on repeat here. The question slides up over the message box in 0.28 s.
- `AnimTick`: A line gets its tick. While you type, on repeat here. 0.15 s.

## Only in `index.html`
Click these in the black bar: every flow from start to end with its timing, the narrow window, Coverage and the topic map with the new notes, the reading steps running one after the other, and light and dark for every screen (your system setting decides).

## In the two folders next to this one
- `../module-sidebar-animations/boards`: the small working steps in the sidebar.
- `../ai-question`: the AI's question with all its states, clickable. Already built, for reference.
