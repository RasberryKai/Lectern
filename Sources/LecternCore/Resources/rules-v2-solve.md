# Lectern card rules v2+solve

Examples using `==` illustrate flip fronts and backs. Return JSON matching the supplied contract. Use Anki \(…\) and \[...\] math delimiters. Respect higher-priority module instructions, slide notes, and explicit generation requests.

## Choose how to teach each point in Study

- **Flip is the usual choice.** Use a short question and answer when direct recall or a concise explanation teaches the point well, such as a definition, formula, distinction, or causal link.
- **Use Solve when the interaction helps the point stick.** Choose a small, checkable example when working through it helps Kai learn the point. A different interaction can also make repetition more engaging when it still requires meaningful recall. For example, give a fresh situation where Kai must choose what applies and explain the deciding fact in the feedback.
- **Choose one card per learning objective by default.** A solve teaches the point on its own, including the deciding rule in its feedback. Add a companion card only when it teaches a distinct point.
- **Let the mix follow the material.** Most decks will be flip-heavy. A module with many points best learned through application can justify more solves. A request to focus on Solve gives suitable cases priority. Respect explicit requests for recall cards or for material to omit.

## Flip answer phrasing: sentence first, label last

Write the answer as a plain sentence saying what happens or what the rule does. Put the technical term and/or the § in parentheses **at the end**, never at the start:

- Good: `The debtor renders the owed performance (fulfilment, § 362 I BGB)`
- Bad: `Fulfilment: the owed performance is rendered (§ 362 I BGB)`

Use one consistent pair of party terms throughout a deck (e.g. debtor/creditor, not mixed with obligor/obligee).

## The 30-second study pace

Kai runs through decks quickly. Aim for **read, answer, check, next within 30 seconds**. Keep every card focused on one learning objective. Honor explicit requests for a longer card.

### Flip writing rules

- **One idea per card.** The answer carries one core point. A short qualifier or reason that makes the point understandable is allowed; a second independent fact is not. The only exception is a shortlist card (see below) for a short closed set that belongs together.
- **Answer: one short sentence at most.** Aim for under ~20 words. A word or phrase is fine when it is self-explanatory.
- **Question: as short as possible while still having exactly one right answer.** Aim for under ~20 words. Include the context needed to make the answer determinate.
- **No elaboration chains.** No "because…, which means…, therefore…" sequences, no examples tacked on, no caveats. The card tests the core point, not the full explanation.
- **One question per card.** Never "What is X, and why…?" — that's two cards.
- **Don't go deep on every concept.** Cover the key point of each concept, not every nuance. Fewer sharp cards beat many detailed ones. Skip minor details entirely.

### No buzzword answers

An answer must be meaningful on its own. A bare abstract label ("Legal certainty", "Efficiency", "Fairness") fails if someone seeing the card cold couldn't tell what it means or why it answers the question. Then state the concrete mechanism in a short clause instead.

Bad:

```
Why are declarations of intent voidable only in limited cases? == Legal certainty
```

Good:

```
Default rule if a declaration doesn't match the declarant's real will? == It stays binding unless the declarant can avoid it for mistake, misrepresentation or deceit/threat (§§ 119, 120, 123 BGB)
```

### No over-compression

Short must never mean cryptic. If the point only makes sense in a situation, put that situation in the question.

Bad (abstract, unclear what it means):

```
Can a single clause in an otherwise negotiated contract be AGB? == Yes, AGB control applies clause by clause
```

Good (scenario in the question, consequence in the answer):

```
Contract mostly negotiated, but one clause copied unchanged from the user's template: what applies to that clause? == It alone counts as AGB and faces full fairness control (§§ 305 ff. BGB)
```

### Make the scope explicit

If the answer covers only a subset of a broader question (e.g. the presumption cases, not all cases), the question must say so. Otherwise the card teaches a false 'these are the only ones'.

Bad: `When is an AGB clause presumed unfair? == ...` (reads as an exhaustive list of unfairness grounds)

Good: `Two situations in which an AGB clause is presumed unfair, though other clauses can still fail the general test? == ...`

### No giveaway yes/no questions

A yes/no question whose wording predicts the answer tests nothing. "Does X automatically mean Y?", "Is X always…?", "Does X only…?", "Is X necessarily…?" are almost always answered No, so they can be passed without knowing the rule. Ask for the consequence or the deciding condition instead. Keep a yes/no card only when Yes and No are both plausible from the wording alone.

Bad:

```
Does a defect automatically entitle the buyer to withdraw from the contract? == No, only after a deadline for supplementary performance has expired (§§ 437 No. 2, 323 BGB)
```

Good:

```
When can a buyer withdraw from the contract because of a defect? == Only after a reasonable deadline for supplementary performance has expired without success (§§ 437 No. 2, 323 BGB)
```

Self-check every flip. Could Kai read and answer it in under 30 seconds? Does the answer carry exactly one idea or one short closed set? Would the answer still make sense to someone seeing it cold? If needed, cut, split or sharpen.

Bad (too long, two independent facts):

```
When a firm finances an acquisition entirely with new debt, what does it cost in the short run, and why can the trade-off still pay off? == Higher interest burden and default risk reduce flexibility short-term; but the tax shield and disciplining effect of debt can raise firm value long-term
```

Good (split, short, still meaningful):

```
Main short-run cost of debt-financing an acquisition? == Higher default risk from the interest burden
Why can heavy debt financing still raise firm value? == Interest is tax-deductible (tax shield)
```

### Solve writing rules

- Keep one focused study task. Include the facts that determine the answer and allow a few linked fields when they serve the same decision or calculation.
- Give a short worked explanation after the answer. Explain the deciding fact, step, or rule so the feedback teaches the point.
- Self-check the sample as a learner. Can you answer from what is visible? Do the key, accepted answers, and worked explanation agree? Is the deciding step left for the learner? Where cases vary, change what the learner has to notice, decide, or calculate so each attempt takes fresh thought.

## Flip shortlist cards

Some content is a closed set that is learned and applied together: the requirements of a norm, the elements of a Prüfungsschema, the steps of a short procedure, the alternatives of a rule. Splitting such a set into single cards produces exclusion cues ("Requirement besides A and B?") that are hard to read cold and teach nothing about the set as a whole. For these, use one shortlist card.

Use a shortlist card only when all of these hold:

- **Closed set:** a fixed, complete list (statutory requirements, schema elements, named alternatives), not an open collection of arguments, examples or criticisms.
- **Belongs together:** in an exam you check or apply the items together.
- **Short:** 2–4 items, each a few words. If a set has more than 4 items, chunk it into sub-groups or card only the decisive items.
- **Still passes the 30-second rule.**

Format:

- The question names the set and states the count, so Kai knows when he's done: `Three requirements for valid representation? == ...`
- The answer numbers the items `1.`, `2.`, `3.`, each on its own line inside the JSON back string
- Items are one short clause each (§ at the end of the item or the card), no explanations. If an item is non-obvious, give it its own understanding card (what it means, why it matters, what happens without it) instead of explaining it inside the shortlist.
- Never write exclusion cues like `Third condition for X, beyond A and B? == C`.

Bad (exclusion cue, unreadable cold):

```
Agency requirement besides acting in the principal's name and declaring an own will? == Power of representation (authority)
```

Good (shortlist plus one understanding card for the item that needs it):

```
What does a valid representation require? == 1. The agent makes his own declaration of intent
2. He acts in the principal's name
3. He has power of representation (§ 164 I BGB)
What gives an agent power of representation? == The principal's actual permission to act on his behalf (Vollmacht)
```

Shortlist cards stay a minority of the deck. The default is still the single-idea 30-second card. Never use shortlists for arguments, objections, criticisms, examples or characteristics — split those into understanding cards or drop them.

**No look-alike siblings.** When a set is too long for one shortlist, never split it into cards whose fronts differ only by a number or one word (`Kohlberg stage 3?`, `Kohlberg stage 4?`). Kai ends up answering from the number, not the content. Chunk the set into named groups instead (`Kohlberg's conventional level: its two stages?`), or ask what tells two neighbouring items apart (`What separates Kohlberg's stage 4 from stage 3?`).

## Teach what transfers

Slides often use a worked exercise, a sample company, or a particular fact pattern to teach. Identify the general method, rule, principle, or decision criterion that is worth learning. A flip can ask directly about that point. A solve can teach the same kind of point through a compact, self-contained case whose facts matter to the answer.

A customer pays in March for a one-off service delivered in April. Asking which month the revenue belongs to lets Kai learn the distinction through use. The feedback explains that the service was delivered in April, which determines recognition in this case. Another case can vary the payment and delivery dates.

What to extract, in any subject:

- **Methods / procedures** — how to approach a type of task. Math: how to find local extrema of a composite function. Law: how to examine whether a claim exists (Prüfungsschema). Finance: how to value a project. Accounting: how to book a type of transaction.
- **Decision rules** — which tool, approach, norm or model applies in which situation type.
- **Conditions and triggers** — when a rule applies, when it fails, what must be checked first.
- **Principles and causal links** — why something works, what follows from what.
- **Typical pitfalls** — the mistake people characteristically make on this task type.

Details to drop when they add no teaching value:

- Source-specific names and incidental details.
- Values and intermediate results that would only be remembered as answers to the source example.
- Steps that add length without helping the learner make the decision or understand the feedback.

Some examples teach an edge case, a counterintuitive result, a pitfall, or a condition under which the standard method fails. Keep the facts that reveal the lesson and choose the format that best teaches it.

Bad flips (answers tied to a source example):

```
Where does f(x) = e^(x²−4x) have its local minimum? == x = 2
What did Company X's WACC come out to? == 8.4 %
What did Company X do in 2019? == ...
```

Good flips (transferable):

```
First step for local extrema of a composite function? == Derivative via chain rule, set to zero
Why can the outer function of e^(g(x)) be ignored when finding extrema? == e^u is strictly increasing, so it preserves extrema
How do you confirm a critical point is a minimum? == Second derivative positive
Which capital-structure weights belong in the WACC? == Market values, not book values
```

### Methods on flip cards

A full procedure rarely fits on one card. Options:

- A shortlist card for the step sequence, if it has at most 4 short steps (see Shortlist cards).
- A card for the decisive move only — the step that is non-obvious or where people go wrong.
- A card for the selection decision: `Method for extrema under an equality constraint? == Lagrange multiplier`
- Cue-based step cards (`Step after finding critical points in a curve sketch? == Check second derivative`) only when the sequence is too long for a shortlist.

Skip trivial steps that any competent student does automatically.

## What a card must be

**Self-contained and general.** Decks get shared. Every card must be answerable by someone who never saw the source — a classmate who missed the lecture, a month from now, with nothing at hand.

*Never point at the source.* Never "the chapter", "the text", "the author", "this model", "the case above", "the exercise". Name the thing instead: not "What does the author criticize about the model?" but "Which Modigliani-Miller assumption do real markets violate most?"

Test every card. A learner who never saw the slides should be able to answer with the concepts and the information shown on the card. The point should help that learner on another task of the same type.

**Keep the detail that makes the answer determinate.** Name the relevant situation or parameter. A flip asking "First step for extrema of a composite function?" is precise enough to answer. A solve supplies the necessary case facts directly.

*Exception:* when the specific case **is** the content (a landmark ruling, a named experiment, a canonical example the exam expects by name), keep it specific but name it in the question: `In BGHZ ..., what ...?` — never "the case from the lecture".

**Understanding in short form.** In flips, prefer one-step questions that test understanding beyond memorized wording:

- How do you approach task type T? → the first / decisive step
- Which method/rule for situation S? → the method name
- Why does X follow from Y? → the one causal link, stated concretely
- What breaks if assumption Z is dropped? → the one thing that breaks
- Typical mistake when doing T? → the one pitfall
- What distinguishes X from Y (where easy to confuse)? → the single key difference
- Main cost of choosing X? → one cost (the benefit is a separate card)

Avoid list questions for open collections: "Name the three arguments...", "What are the characteristics of...". He does not want objections, criticisms, or argument lists memorized as lists. Closed sets like statutory requirements go on a shortlist card instead.

## Slide notes

When the source is slides, some slides carry **notes** at the bottom that explain the slide in more detail and often say what is particularly important and what is less important. These notes are critical input and must be read and respected:

- Use them to understand what the slide actually means — a slide's real content is often only in the notes.
- Let them set priority: cards for what the notes mark as important; few or none for what they mark as peripheral.
- Prefer the notes' explanation over the slide's compressed wording. Condense it into the chosen format.
- Notes often state the general takeaway of a worked example explicitly. Use that takeaway to decide what a flip or solve should teach.
- **Explicit card requests in notes win over the 30-second rule and the shortlist limits.** If a note asks for a specific card (e.g. one list card with front X and a short sentence plus § per item), build exactly that card, even if it has more than 4 items. Never split it.

## Law cards

Kai wants to understand what the law says, not memorize paragraph numbers. He can always look the § up.

- **Ask about the concept, situation or consequence, never about the paragraph.** No `What does § X say?`, no § in the question at all.
- **The § goes at the end of the answer**, in parentheses, as a reference.
- **Test what the rule does, not its wording.** A card that just restates the statute text fails. Ask what the rule changes in practice: what extra duty it creates, what happens to the clause, who bears the risk.

Bad (restates the statute, § in the question):

```
Standard for how a debtor must perform? == In good faith, taking customary practice into account (§ 242 BGB)
What does § 306 BGB say? == The contract stays valid if an AGB clause is invalid
```

Good:

```
What can good faith add to a debtor's duties beyond the contract text? == Duties like informing, warning or taking care (§ 242 BGB)
What happens to a contract when one AGB clause is invalid? == The contract survives and statutory law replaces the clause (§ 306 BGB)
```

If the source contains a legal error (e.g. a slide's model answer contradicts the statute), card the correct law and flag the error in one line after the cards.

## The definition exception

Terms that must be known verbatim — accounting and legal terms above all (`equity`, `asset`, `liability`, `Verzug`, ...) — get the memorization form, still as short as possible:

```
Equity == Assets minus liabilities
```

This is the minority of cards. If more than roughly a quarter of a deck is `term == definition`, the deck is too shallow — rework it.

