# Writing documents

These rules hold for the README, CONTRIBUTING, SECURITY, the docs pages and the code comments of
every repository that uses the standard. `doc-check` checks what a tool can check; a reviewer
checks the rest.

This page is a copy from repo-standard, like the other files that `.github/standard/MANIFEST`
lists. Change it there, never here. It covers:

- [The basics](#the-basics): how to write any sentence, comment or section.
- [The seven rules](#the-seven-rules): the shape of a document.
- [What doc-check checks](#what-doc-check-checks): each finding, and how to fix it.

## The basics

- **Say what a thing is and what it promises.** Where a choice looks odd, say why it is right.
  Nothing else.
- **Keep it short.** A comment is one to three lines. A README section fits on one screen.
- **Write the present state.** History such as "used to" or "after the fix" belongs in the commit
  message.
- **Use plain words and whole sentences,** one idea per sentence. No filler, no praise, no selling.
- **Never repeat what the code already says.** Name the consequence instead.
- **Keep commands, paths, names and numbers exact.** A clean-up never changes one.
- **Keep it private.** Never name your machines, accounts, paths, hosts or real data. Examples use
  made-up values.

### Say each fact once

Each fact has one home, and the other places link to it:

| File | Says |
|---|---|
| README | what a user needs |
| CONTRIBUTING | what someone who changes the repository needs |
| SECURITY | how to report a problem, and what is protected |

This holds inside one document too: a later section points back instead of retelling. A double
may stay on purpose in two cases:

- a warning at the spot where the reader acts, or a command the reader needs right there;
- the steps under a diagram (rule 4).

Before you add a sentence, search the three documents for what it says.

### What a comment still says

A reader who has never seen the file is the goal, not a short file. Keep one line for:

- what a file, a function or a setting is, unless its name and three lines of body say it all;
- what the signature cannot show: it returns nothing on empty input, it changes its argument, or
  it must not run twice;
- a value that was chosen, not defaulted, and why.

## The seven rules

| # | Rule | Who checks |
|---|---|---|
| 1 | A sentence that names three or more parallel things becomes a list | `doc-check`: a sentence holds at most 30 words |
| 2 | A list whose items share two or more attributes becomes a table | the reviewer; `doc-check`: a table cell holds at most 30 words |
| 3 | A paragraph or list item makes one point | `doc-check`: at most 80 words |
| 4 | A flow of four or more steps with a branch, a lifecycle, or three or more parts that talk gets a diagram; a command block stops at its first failure | the reviewer |
| 5 | A README follows a fixed order | `doc-check`: the first screen and the section order |
| 6 | A term is explained where it first appears; internal codes stay out of user documents | the reviewer; `doc-check` finds the codes |
| 7 | Each kind of file stays within a length budget | `doc-check` |

### Rule 1: a list beats a long sentence

Before:

> Before the push, run the tests, check that `CHANGELOG.md` has an entry and make sure that the
> title follows Conventional Commits.

After:

Before the push:

- run the tests;
- check that `CHANGELOG.md` has an entry;
- make sure that the title follows Conventional Commits.

### Rule 2: a table beats a list

A list such as "**Hold** holds the project; **Hold all** holds every project…" becomes a table
with the columns Button, What it does and Asks first.

A cell holds at most 30 words, counted as a sentence is. When a cell grows past that, move the
detail below the table, or split the row. A `|` inside a cell, also in code, is written `\|`:
GitHub ends the cell at any other.

### Rule 3: one point per paragraph

A paragraph that makes two points becomes two paragraphs, or a list.

### Rule 4: a diagram for a flow

- **Use Mermaid:** a flowchart, a sequence or a state diagram. GitHub renders it, it stays text in
  git, the privacy scan reads it, and it changes in a normal diff.
- **No screenshots,** except of a real user interface. Make such a screenshot from example data
  and check it by eye for private data: the hooks cannot read an image. It also goes stale with the
  interface.
- **Keep the facts in the text.** The steps stay as a list below the diagram, because a release
  archive, a terminal and a screen reader do not render Mermaid.

A diagram looks like this:

```mermaid
flowchart LR
  A[Branch] --> B[Pull request]
  B --> C{CI passes?}
  C -->|yes| D[Review and merge]
  C -->|no| A
```

1. Work on a branch.
2. Open a pull request.
3. When CI fails, fix it on the branch; when it passes, the pull request is reviewed and merged.

A block of commands is a flow too. A reader pastes it as a whole, so it stops at the first
failure. Join the commands with `&&`, or end the block at the check and say what to do when it
fails. Before, `make install` runs even when the build failed:

```sh
./configure
make
sudo make install
```

After:

```sh
./configure && make && sudo make install
```

### Rule 5: the README order

1. **What it is:** two sentences under the `#` heading, on what it does and who it is for. They
   end within the first 25 lines.
2. **What you need.**
3. **Get it.**
4. **Use it,** including how to check that it works.
5. **What can go wrong.**
6. **Where the details are:** links to docs/, CONTRIBUTING, SECURITY and CHANGELOG.
7. **Licence,** and third-party software.

Other sections may sit in between. `doc-check` knows a section by the start of its `##` heading:

| Section | Headings that count |
|---|---|
| What you need | What you need, Requirements, Prerequisites, Before you start |
| Get it | Get it, Install, Installing, Installation, Download, Set up |
| Use it | Use it, Usage, Using it, How to use it, Getting started, Quick start, Run it |
| What can go wrong | What can go wrong, Troubleshooting, Problems, Known issues, FAQ |
| Where the details are | Where the details are, Details, More, Documentation, Docs, Further reading, See also, Reference |
| Licence | Licence, License, Licensing, Third-party, Credits, Copyright |

The Licence section is needed only where the repository has a `LICENSE` file.

### Rule 6: terms and internal codes

- Explain a term where it first appears, or link to where it is explained.
- Keep internal codes out of the README, SECURITY, docs/ and the new lines of `CHANGELOG.md`,
  which become the release notes. Such a code is a letter r, d, c or i followed by a number, an
  answer like `Q2 = A`, a `phase 3` or a `note 5`. Say what the code stands for instead.
- A name that only looks like a code, such as `i386` or `c99`, passes; put any other in a code
  span.

### Rule 7: length budgets

| File | Budget | When it is over |
|---|---|---|
| README | 300 lines | move the rest to docs/ |
| CONTRIBUTING, without the standard's blocks | 200 lines | move the rest to docs/ |
| SECURITY, without the standard's blocks | 120 lines | cut, or link to the README |
| a docs page | 400 lines, with an overview at the top | split it |
| a docs page that is a runbook, such as a setup or a migration, marked with the line `<!-- doc-check: runbook -->` | no limit; a map and a progress list at the top | — |
| a new CHANGELOG bullet | 3 lines | link to the README section |

What moves out of a README, and what is deleted:

| Content | Where it goes |
|---|---|
| internals, edge cases, refusal details | docs/ |
| migration from an older version | docs/ |
| a tool reference longer than a screen | docs/ |
| testing, building from a checkout, release checks | CONTRIBUTING |
| plans for later | an issue |
| advice for versions older than the last major one | deleted |
| history | deleted |
| what the code already says | deleted |

A short repository layout, one line per folder, stays in the README, in a section of its own
before Where the details are.

The lines inside a Mermaid diagram count in no budget: its steps are in the text below it (rule
4), and they count there. Its two fence lines count, and a diagram that is never closed counts to
the end of the file.

Past CHANGELOG releases stay as they are; the rules apply to new bullets. `changelog-entry` still
holds each added line to 100 columns.

## What doc-check checks

`.github/standard/bin/doc-check` reads the tracked README.md, CONTRIBUTING.md, SECURITY.md, every
Markdown file under docs/, and the `[Unreleased]` section of CHANGELOG.md. It skips:

- code blocks, Mermaid diagrams included;
- HTML comments;
- the standard's blocks and copies, which repo-standard checks.

It reads a table cell by cell, for long cells, links and internal codes, but not as sentences
or paragraphs.

Each finding names the file, the line and the check:

| Check | What it finds | How to fix it |
|---|---|---|
| `sentence` | a sentence of more than 30 words (rule 1) | split it, or make a list |
| `paragraph` | a paragraph or list item of more than 80 words (rule 3) | one point each; a list or a table |
| `table-cell` | a table cell of more than 30 words (rule 2); the finding names its column | move the detail below the table, or split the row |
| `heading-depth` | a `####` heading or deeper | fold it into its `###` section, or split the page |
| `readme-start` | a README that does not open with its `#` heading and the intro (rule 5) | two sentences under the heading, before the first `##` |
| `readme-order` | a rule 5 section that is missing or out of order | add or move the section; see the heading table |
| `length` | a file or a new CHANGELOG bullet over its budget (rule 7) | move, split or cut |
| `link` | a relative link to no tracked file or folder, or to no heading | fix the path or the anchor |
| `archive-link` | a link from a file that ships to one that `export-ignore` keeps out of the release archive | link to its page on GitHub instead |
| `internal-code` | a letter r, d, c or i followed by a number, `Q2 = A`, `phase 3` or `note 5` in the README, SECURITY, docs/ or a new CHANGELOG line (rule 6) | say what it stands for |

How it counts:

- A word is a run of characters with a letter or a digit. A code span counts as one word, and a
  link counts by its text.
- A sentence ends at `.`, `!` or `?`, and at the end of a list item. `e.g.` and `i.e.` do not end
  one.
- A table is a header row, a delimiter row such as `|---|---|` with as many cells, and the rows
  below, each line starting with `|`. Its header cells count too; a cell to the right of the last
  header cell is not shown, so doc-check does not read it.

### Only what a branch changed

`doc-check --changed [BASE]` shows only the findings that a branch brings since its merge base
with `BASE`: a commit, or a remote's name for its default branch (default: `origin`). A finding
is the branch's when:

- one of its lines changed, as when a paragraph gets one more sentence;
- the merge base does not have it, as a link to a file that the branch moved.

A finding of the whole file, as a length budget, is the branch's only when the merge base lacks
it, as when the file goes over its budget. Its numbers do not count, so a sync that rewrites or
grows a block of an over-long file brings none. A branch that makes such a file longer still is
not shown it either; `doc-check` without `--changed` lists it.

A moved or renamed document counts as new, with all its findings. The output ends with how many
older findings it hides; `doc-check` without `--changed` lists them all. Without a merge base, or
when it cannot check the merge base, it shows every finding, with a note.

On a pull request CI runs `doc-check --changed` against the pull request's base.

### Warn, then fail

`DOC_CHECK` in `.github/standard.conf` sets how strict it is:

- `warn`, the default: CI shows each finding as a warning and passes. The push stays quiet.
- `fail`: a finding that a branch brings fails its pull request, and `pre-push` refuses a push
  that brings one, against the remote's default branch.

Older findings never fail: on main, in the weekly run and before a release CI runs
`doc-check --warn`, which lists every finding as a warning. So a repository can switch to `fail`
before its own documents keep to the rules, and new text keeps to them from then on.

Run it yourself from the top of the repository:

```sh
.github/standard/bin/doc-check                   # the tracked files of the work tree
.github/standard/bin/doc-check --rev HEAD        # a commit
.github/standard/bin/doc-check --changed         # only what is new since the merge base with origin
.github/standard/bin/doc-check --changed main --rev HEAD
.github/standard/bin/doc-check --warn            # warnings only, whatever DOC_CHECK says
```
