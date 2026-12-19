#!/usr/bin/env bats
# doc-check.bats of the repository standard: the same file in every repository; never edit it
# here. doc-check over synthetic repositories: each check of docs/writing.md, what it leaves out,
# the modes warn and fail, --rev, the copies and blocks, and the pre-push hook under
# DOC_CHECK=fail. Last, the writing rules pass their own check.

# The sh -c scripts are single-quoted, and bats runs each test in a subshell, both on purpose.
# shellcheck disable=SC2016,SC2030,SC2031
load lib

setup() {
    isolate_home
    unset GITHUB_ACTIONS
    make_repo
    good_readme | put README.md
    printf '# Guide\n\nThe guide.\n' | put docs/guide.md
}

# Write stdin to FILE, a path relative to $REPO, and stage it.
put() {
    mkdir -p "$(dirname "$REPO/$1")"
    cat > "$REPO/$1"
    git -C "$REPO" add -- "$1"
}

# Print N words w1 to wN on one line, without a full stop.
words() {
    local i out=
    for (( i = 1; i <= $1; i++ )); do out+="w$i "; done
    printf '%s' "${out% }"
}

# Print N blank lines.
lines() {
    local i
    for (( i = 1; i <= $1; i++ )); do printf '\n'; done
}

run_check() {
    run --separate-stderr sh -c 'cd "$1" && shift && exec bash .github/standard/bin/doc-check "$@"' \
        sh "$REPO" "$@"
}

# Fail unless $output holds the finding line FILE:LINE: CHECK: and, if given, TEXT in it.
has() {
    if ! grep -q -F -e "$1:$2: $3: ${4:-}" <<< "$output"; then
        printf 'no finding %s:%s: %s: %s in:\n%s\n' "$1" "$2" "$3" "${4:-}" "$output" >&2
        return 1
    fi
}

# Fail unless $output holds exactly N finding lines.
count_is() {
    local n
    n=$(grep -c -E '^[^ ]+:[0-9]+: [a-z-]+: ' <<< "$output" || true)
    if [[ $n -ne $1 ]]; then
        printf 'expected %s findings, got %s:\n%s\n' "$1" "$n" "$output" >&2
        return 1
    fi
}

good_readme() {
    cat << 'EOF'
[![ci](https://example.invalid/badge.svg)](https://example.invalid/ci)

# Example

Example copies the folders you list to a second disk and checks each copy. It is for anyone
who keeps a backup disk.

## What you need

- A second disk.

## Get it

Download the release archive.

## Use it

Run `example copy`, then `example check`.

## What can go wrong

A full disk stops the copy.

## Where the details are

See [the guide](docs/guide.md).
EOF
}

@test "documents that keep the rules pass without a word" {
    {
        printf '# Contributing\n\nOpen a pull request.\n\n'
        printf '<!-- standard:begin workflow -->\n%s.\n<!-- standard:end workflow -->\n' "$(words 50)"
    } | put CONTRIBUTING.md
    printf '# Security\n\nReport a problem by e-mail.\n' | put SECURITY.md
    {
        printf '# Changelog\n\n## [Unreleased]\n\n### Added\n\n- A short bullet.\n\n'
        printf '## [1.0.0] - 2026-01-01\n\n- %s.\n  w\n  w\n  w\n' "$(words 40)"
    } | put CHANGELOG.md
    run_check
    [ "$status" -eq 0 ]
    [ "$output" = "" ]
    [ "$stderr" = "" ]
}

@test "a sentence of more than 30 words is found on its first line, as the rules count words" {
    {
        printf '# Page\n\n'
        printf '%s.\n\n' "$(words 30)"
        printf '%s\n%s.\n\n' "$(words 20)" "$(words 11)"
        printf '%s `a b c d e` %s.\n\n' "$(words 20)" "$(words 9)"
        printf '%s [the link text](other.md "a title") %s.\n\n' "$(words 20)" "$(words 7)"
        printf '%s e.g. %s.\n\n' "$(words 20)" "$(words 10)"
        printf -- '- %s\n- %s\n' "$(words 20)" "$(words 20)"
    } | put docs/page.md
    printf '# Other\n' | put docs/other.md
    run_check
    [ "$status" -eq 0 ]
    has docs/page.md 5 sentence '31 words in one sentence'
    has docs/page.md 12 sentence '31 words'
    count_is 2
    [[ $stderr == *"2 findings in 1 file, as warnings (DOC_CHECK=warn)"* ]]
}

@test "a paragraph or list item of more than 80 words is found; code, tables, comments and blocks are not read" {
    local long
    long="$(words 101)"
    {
        printf '# Page\n\n'
        for i in 1 2 3 4 5 6 7 8; do printf '%s.\n' "$(words 10)"; done
        printf 'w.\n\n'
        printf -- '- %s.\n' "$(words 10)"
        for i in 1 2 3 4 5 6 7; do printf '  %s.\n' "$(words 10)"; done
        printf '  w.\n\n'
        printf '```sh\n%s\n```\n\n~~~mermaid\n%s\n~~~\n\n' "$long" "$long"
        printf '| a | b | c |\n|---|---|---|\n| %s | %s | %s |\n\n' "$(words 30)" "$(words 30)" "$(words 30)"
        printf '<!--\n%s\n-->\n\n' "$long"
        printf '<!-- standard:begin x -->\n%s\n<!-- standard:end x -->\n\n' "$long"
        for i in 1 2 3 4 5 6 7 8; do printf '%s.\n' "$(words 10)"; done
    } | put docs/page.md
    run_check
    [ "$status" -eq 0 ]
    has docs/page.md 3 paragraph '81 words in one paragraph or list item'
    has docs/page.md 13 paragraph '81 words'
    count_is 2
}

@test "a table cell of more than 30 words is found, as a sentence counts words, with its column" {
    {
        printf '# Page\n\n'
        printf '| Check | What it finds |\n|:---|---:|\n'
        printf '| a | %s |\n' "$(words 30)"
        printf '| a | %s |\n' "$(words 31)"
        printf '| `a\\|b` %s | b |\n' "$(words 29)"
        printf '| `a\\|b` %s | b |\n' "$(words 30)"
        printf '| a | %s \\| %s |\n' "$(words 15)" "$(words 16)"
        printf '| a | b | %s |\n' "$(words 40)"
        printf '| a | b\n\n'
        printf '| %s |\n|---|\n| b |\n\n' "$(words 31)"
        printf '| | %s |\n| --- | --- |\n| %s | a |\n\n' "$(words 2)" "$(words 31)"
        printf '| No table | without the delimiter row |\n| a | %s |\n\n' "$(words 31)"
        printf '| a | b |\n|---|---|---|\n| a | %s |\n\n' "$(words 31)"
        printf '> | a | b |\n> |---|---|\n> | a | %s |\n\n' "$(words 31)"
        printf '```\n| a | b |\n|---|---|\n| a | %s |\n```\n' "$(words 31)"
    } | put docs/page.md
    run_check
    [ "$status" -eq 0 ]
    has docs/page.md 6 table-cell '31 words in a cell of the column "What it finds"; keep it to 30: move the detail below the table, or split the row'
    has docs/page.md 8 table-cell '31 words in a cell of the column "Check"'
    has docs/page.md 9 table-cell '31 words in a cell of the column "What it finds"'
    has docs/page.md 13 table-cell '31 words in the heading of column 1; keep it to 30: say the rest below the table'
    has docs/page.md 19 table-cell '31 words in a cell of column 1'
    has docs/page.md 30 table-cell '31 words in a cell of the column "b"'
    count_is 6
}

@test "footnotes, block quotes, indented fences and comments that open mid-line read as written" {
    {
        printf '# Page\n\n'
        printf 'A claim.[^1]\n\n[^1]: See the guide.\n\n'
        printf '> %s.\n>\n> %s.\n\n' "$(words 25)" "$(words 25)"
        printf -- '- A step:\n  - with a command:\n\n      ```sh\n      %s [x](nope.md) r12\n      ```\n\n' \
            "$(words 40)"
        printf 'Short. <!-- a note\n%s\n-->\n' "$(words 40)"
    } | put docs/page.md
    run_check
    [ "$status" -eq 0 ]
    [ "$output" = "" ]
}

@test "anchors: percent escapes are read, and an anchor with letters beyond ASCII is not compared" {
    printf '# Other\n\n## \303\234bersicht\n\n## A b\n' | put docs/other.md
    printf '# Page\n\n[a](other.md#%%C3%%BCbersicht), [b](other.md#a%%20b), [c](<other.md>).\n' |
        put docs/page.md
    run_check
    has docs/page.md 3 link 'no heading of docs/other.md gives the anchor #a b'
    count_is 1
}

@test "a heading deeper than ### is found, but not one in a code block" {
    printf '# Page\n\n## Two\n\n### Three\n\n#### Four\n\n```\n#### Code\n```\n' | put docs/page.md
    run_check
    has docs/page.md 7 heading-depth 'a level-4 heading; go no deeper than ###'
    count_is 1
}

@test "a README opens with its # heading and the intro, which ends within 25 lines" {
    printf '## What you need\n\nA disk.\n' | put README.md
    run_check
    has README.md 1 readme-start 'a README opens with its # heading'
    has README.md 1 readme-start 'no intro before the first ## heading'
    { printf '# Example\n\n'; good_readme | sed -n '/^## What you need/,$p'; } | put README.md
    run_check
    has README.md 3 readme-start 'no intro before the first ## heading'
    count_is 1
    { printf '# Example\n'; lines 25 | sed 's/.*//'; printf 'The intro.\n'; good_readme | sed -n '/^## What/,$p'; } |
        put README.md
    run_check
    has README.md 27 readme-start 'the intro ends on line 27; it fits in the first 25 lines'
    count_is 1
}

@test "README sections come in the order of rule 5, by other names too, with a licence where LICENSE is" {
    { printf '# Example\n\nIt copies folders. It is for anyone.\n\n'
      printf '%s\n' '## Requirements' '' '## Usage' '' '## Installation' '' '## Troubleshooting' '' \
          '## Documentation'; } | put README.md
    run_check
    has README.md 9 readme-order '"Get it" belongs before "Use it"'
    count_is 1
    printf 'Synthetic licence text.\n' | put LICENSE
    { printf '# Example\n\nIt copies folders. It is for anyone.\n\n'
      printf '%s\n' '## Prerequisites' '' '## Install' '' '## Getting started' '' '## Notes' '' \
          '## FAQ' '' '## See also'; } | put README.md
    run_check
    has README.md 1 readme-order 'no section for: Licence'
    count_is 1
    printf '%s\n' '' '## License' '' 'MIT.' >> "$REPO/README.md"
    git -C "$REPO" add README.md
    run_check
    count_is 0
    # "More options" and "Details of the format" are no "Where the details are".
    { printf '# Example\n\nIt copies folders. It is for anyone.\n\n'
      printf '%s\n' '## What you need' '' '## More options' '' '## Details of the format' '' \
          '## Get started' '' '## Install' '' '## FAQ' '' '## Docs' '' '## Licence'; } | put README.md
    run_check
    has README.md 13 readme-order '"Get it" belongs before "Use it"'
    count_is 1
}

@test "length budgets: README, CONTRIBUTING and SECURITY without their blocks, docs pages unless a runbook" {
    { good_readme; lines 275; } | put README.md
    { printf '# Contributing\n\n'; lines 150; printf '<!-- standard:begin x -->\n'; lines 100
      printf '<!-- standard:end x -->\n'; } | put CONTRIBUTING.md
    { printf '# Security\n\n'; lines 119; } | put SECURITY.md
    { printf '# Page\n\n'; lines 399; } | put docs/page.md
    { printf '# Runbook\n\n<!-- doc-check: runbook -->\n'; lines 500; } | put docs/runbook.md
    run_check
    has README.md 1 length '301 lines; a README keeps to 300'
    has SECURITY.md 1 length '121 lines of its own; SECURITY.md keeps to 120'
    has docs/page.md 1 length '401 lines; a docs page keeps to 400'
    count_is 3
    { printf '# Contributing\n\n'; lines 199; printf '<!-- standard:begin x -->\nx\n<!-- standard:end x -->\n'; } |
        put CONTRIBUTING.md
    run_check
    has CONTRIBUTING.md 1 length '201 lines of its own; CONTRIBUTING.md keeps to 200'
}

@test "length budgets leave out the lines inside a closed Mermaid diagram, but not its fences" {
    local n
    n=$(good_readme | wc -l)
    # 300 lines with the fences, past 50 diagram lines and a code block that counts.
    { good_readme; printf '```mermaid\n'; lines 50; printf '```\n\n```sh\n'; lines 10
      printf '```\n'; lines $(( 300 - n - 15 )); } | put README.md
    { printf '# Page\n\n~~~ mermaid title\n'; lines 30; printf '~~~\n'; lines 396; } | put docs/page.md
    # A diagram in a standard block counts with the block, and not twice.
    { printf '# Contributing\n\n```mermaid\n'; lines 30; printf '```\n'; lines 196
      printf '<!-- standard:begin x -->\n```mermaid\n'; lines 20; printf '```\n<!-- standard:end x -->\n'
    } | put CONTRIBUTING.md
    { printf '# Security\n\n```mermaid\n'; lines 30; printf '```\n'; lines 116; } | put SECURITY.md
    run_check
    [ "$output" = "" ]
    printf '\n' >> "$REPO/README.md"
    printf '\n' >> "$REPO/docs/page.md"
    printf '\n' >> "$REPO/CONTRIBUTING.md"
    printf '\n' >> "$REPO/SECURITY.md"
    git -C "$REPO" add .
    run_check
    has README.md 1 length '301 lines, diagrams aside; a README keeps to 300'
    has docs/page.md 1 length '401 lines, diagrams aside; a docs page keeps to 400'
    has CONTRIBUTING.md 1 length '201 lines of its own, diagrams aside; CONTRIBUTING.md keeps to 200'
    has SECURITY.md 1 length '121 lines of its own, diagrams aside; SECURITY.md keeps to 120'
    count_is 4
}

@test "a diagram in an HTML comment counts in a budget, and one in a standard block only where the block does" {
    local n
    n=$(good_readme | wc -l)
    { good_readme; printf '<!--\n```mermaid\n'; lines 50; printf '```\n-->\n'; lines $(( 300 - n - 54 )); } |
        put README.md
    { printf '# Page\n\n<!-- standard:begin x -->\n```mermaid\n'; lines 50; printf '```\n'
      printf '<!-- standard:end x -->\n'; lines 394; } | put docs/page.md
    run_check
    [ "$output" = "" ]
    printf '\n' >> "$REPO/README.md"
    printf '\n' >> "$REPO/docs/page.md"
    git -C "$REPO" add .
    run_check
    has README.md 1 length '301 lines; a README keeps to 300'
    has docs/page.md 1 length '401 lines, diagrams aside; a docs page keeps to 400'
    count_is 2
}

@test "a Mermaid diagram that is never closed counts every line to the end of the file" {
    { good_readme; printf '```mermaid\n'; lines 20; printf '```\n'; lines 200; printf '```mermaid\n'
      lines 100; printf '~~~\n'; } | put README.md
    run_check
    has README.md 1 length "$(( $(good_readme | wc -l) + 304 )) lines, diagrams aside; a README keeps to 300"
    count_is 1
}

@test "a new CHANGELOG bullet of more than three lines is found; past releases are not read" {
    {
        printf '# Changelog\n\n## [Unreleased]\n\n### Added\n\n'
        printf -- '- One.\n  Two.\n  Three.\n- One.\n  Two.\n  Three.\n  Four.\n\n'
        printf '## [1.0.0] - 2026-01-01\n\n- %s.\n  w\n  w\n  w\n  w\n\n' "$(words 40)"
        printf '[Unreleased]: https://example.invalid/compare\n'
    } | put CHANGELOG.md
    run_check
    has CHANGELOG.md 10 length 'a new CHANGELOG.md bullet of 4 lines; keep it to 3'
    count_is 1
}

@test "links: a missing file, anchor or reference, one out of the repository and an untracked file are found" {
    printf '# Other\n\n## Part\n\n## Part\n\n## The `--rev` option!\n' | put docs/other.md
    printf '# Not tracked\n' > "$REPO/docs/untracked.md"
    cat << 'EOF' | put docs/page.md
# Page

## Local

[a](other.md), [b](other.md#part-1), [c](other.md#the---rev-option), [d](../README.md), [e](/docs/).
[f](#local), [g](https://example.invalid/x), [h](mailto:a@example.invalid), `[i](nope.md)`.
[j](missing.md), [k](other.md#nowhere), [l](../../out.md), [m](untracked.md).

| Link |
|---|
| [n](gone.md) |

[o]: gone-too.md
EOF
    run_check
    has docs/page.md 7 link 'docs/missing.md is not a tracked file or folder'
    has docs/page.md 7 link 'no heading of docs/other.md gives the anchor #nowhere'
    has docs/page.md 7 link 'the link leads outside the repository'
    has docs/page.md 7 link 'docs/untracked.md is not a tracked file or folder'
    has docs/page.md 11 link 'docs/gone.md is not'
    has docs/page.md 13 link 'docs/gone-too.md is not'
    count_is 6
}

@test "a link from a shipped file to one that export-ignore keeps out is dead in the release archive" {
    printf '/CONTRIBUTING.md export-ignore\n/docs/internal/ export-ignore\n' | put .gitattributes
    printf '# Contributing\n\nSee [the README](README.md).\n' | put CONTRIBUTING.md
    printf '# Security\n\nReport a problem by e-mail.\n' | put SECURITY.md
    printf '# Internal\n' | put docs/internal/notes.md
    printf '%s\n' '' 'Read [CONTRIBUTING.md](CONTRIBUTING.md), [the notes](docs/internal/),' \
        'and [SECURITY.md](SECURITY.md).' >> "$REPO/README.md"
    git -C "$REPO" add README.md
    run_check
    has README.md 28 archive-link 'CONTRIBUTING.md stays out of the release archive (export-ignore)'
    has README.md 28 archive-link 'the folder docs/internal stays out'
    count_is 2
}

@test "internal codes are found in the README, SECURITY and docs, not in CONTRIBUTING or code" {
    printf '%s\n' '' 'Since r12 it checks `r13` too.' >> "$REPO/README.md"
    git -C "$REPO" add README.md
    printf '# Page\n\nIn Phase 3 it waits.\n\n| note 5 |\n|---|\n' | put docs/page.md
    printf '# Security\n\nNothing about r2d2 or error 404.\n' | put SECURITY.md
    printf '# Contributing\n\nThe change of r12.\n' | put CONTRIBUTING.md
    run_check
    has README.md 28 internal-code '"r12" is an internal code'
    has docs/page.md 3 internal-code '"Phase 3"'
    has docs/page.md 5 internal-code '"note 5"'
    count_is 3
}

# Each kind of internal number, and names that only look like one: a processor, a C standard, a
# paper size, a key, a word with digits in it, and a variable in a code span.
@test "decision, check and idea numbers and an answer such as Q2 = A are internal codes; look-alikes are not" {
    printf '%s\n' '# Page' '' 'As d7 said.' '' 'See c5.' '' 'From i14.' '' 'We chose Q2 = A.' '' \
        'Also D3=B here.' '' 'Built for i386 and i686, in c99 and c11.' '' \
        'A4 paper, a C4 envelope, the D4 key, an R2 bucket.' '' 'The i18n files and r2d2.' '' \
        'Set `c5` to `Q2 = A`, then `i14`.' '' 'D1 is the first drive, d is a letter.' '' \
        'See https://example.invalid/r2-tool/c5 for it.' | put docs/page.md
    run_check
    has docs/page.md 3 internal-code '"d7" is an internal code'
    has docs/page.md 5 internal-code '"c5"'
    has docs/page.md 7 internal-code '"i14"'
    has docs/page.md 9 internal-code '"Q2 = A"'
    has docs/page.md 11 internal-code '"D3=B"'
    count_is 5
}

# release-build makes the release notes from the [Unreleased] lines, so they are read too; a
# released section stays as it was, "(phase N)" included.
@test "internal codes in the new CHANGELOG lines are found; past releases are not read" {
    {
        printf '# Changelog\n\n## [Unreleased]\n\n### Added\n\n'
        printf -- '- A new check (phase 2)\n- The fix of r12.\n- A plain line.\n\n'
        printf '## [1.0.0] - 2026-01-01\n\n- The first release (phase 1), as r9 and Q2 = A asked.\n'
    } | put CHANGELOG.md
    run_check
    has CHANGELOG.md 7 internal-code '"phase 2" is an internal code'
    has CHANGELOG.md 8 internal-code '"r12"'
    count_is 2
}

@test "DOC_CHECK=warn exits 0, fail exits 1, and in Actions each finding is an annotation" {
    printf '# Page\n\n%s.\n' "$(words 31)" | put docs/page.md
    run_check
    [ "$status" -eq 0 ]
    has docs/page.md 3 sentence
    write_config DOC_CHECK=fail
    git -C "$REPO" add .github/standard.conf
    run_check
    [ "$status" -eq 1 ]
    has docs/page.md 3 sentence
    [[ $stderr == *"1 finding in 1 file; docs/writing.md, What doc-check checks"* ]]
    GITHUB_ACTIONS=true run_check
    [ "$status" -eq 1 ]
    [ "$output" = "::error file=docs/page.md,line=3,title=doc-check sentence::31 words in one sentence; keep it to 30, or make a list" ]
    write_config DOC_CHECK=warn
    GITHUB_ACTIONS=true run_check
    [ "$status" -eq 0 ]
    [[ $output == "::warning file=docs/page.md,line=3,"* ]]
}

@test "a config that does not parse, a missing commit and an unknown option stop it" {
    write_config BOGUS=1
    run_check
    [ "$status" -eq 2 ]
    [[ $stderr == *".github/standard.conf does not parse"* ]]
    rm "$REPO/.github/standard.conf"
    run_check --rev no-such-commit
    [ "$status" -eq 2 ]
    [[ $stderr == *"no commit no-such-commit"* ]]
    run_check --bogus
    [ "$status" -eq 64 ]
    run_check --rev
    [ "$status" -eq 64 ]
}

@test "--rev checks the commit, and leaves the work tree and the index as they are" {
    local before
    printf '# Page\n\nShort.\n' | put docs/page.md
    git -C "$REPO" -c core.hooksPath=no-hooks commit -q -m "docs: a page"
    printf '# Page\n\n%s.\n' "$(words 31)" | put docs/page.md
    printf 'Not staged.\n' >> "$REPO/README.md"
    before=$(git -C "$REPO" status --porcelain)
    run_check --rev HEAD
    [ "$status" -eq 0 ]
    [ "$output" = "" ]
    run_check
    has docs/page.md 3 sentence
    git -C "$REPO" -c core.hooksPath=no-hooks commit -q -m "docs: a long sentence"
    printf '# Page\n\nShort again.\n' | put docs/page.md
    before=$(git -C "$REPO" status --porcelain)
    run_check --rev HEAD
    has docs/page.md 3 sentence
    [ "$(git -C "$REPO" status --porcelain)" = "$before" ]
}

# Commit what is staged in $REPO with the hooks off.
commit_docs() {
    git -C "$REPO" -c core.hooksPath=no-hooks commit -q -m "$1"
}

# Print N sentences of ten words each on one line.
sentences() {
    local i out=
    for (( i = 1; i <= $1; i++ )); do out+="$(words 10). "; done
    printf '%s' "${out% }"
}

# Fail unless $stderr holds TEXT.
said() {
    if [[ $stderr != *"$1"* ]]; then
        printf 'stderr lacks "%s":\n%s\n' "$1" "$stderr" >&2
        return 1
    fi
}

@test "--changed shows only the branch's findings, and says how many in older text it hides" {
    printf '# Page\n\n%s.\n' "$(words 31)" | put docs/page.md
    commit_docs "docs: an old long sentence"
    add_remote
    git -C "$REPO" switch -q -c topic
    printf '\n%s.\n' "$(words 32)" >> "$REPO/docs/page.md"
    run_check --changed
    [ "$status" -eq 0 ]
    has docs/page.md 5 sentence '32 words'
    count_is 1
    said '1 finding in 1 file, as warnings'
    said '1 finding in text older than the merge base with origin is hidden'
    said 'doc-check without --changed lists every finding'
    run_check
    count_is 2
    # A branch that changes nothing still says what it hides, so a clean list never reads as a
    # clean document.
    git -C "$REPO" checkout -q -- docs/page.md
    run_check --changed
    [ "$status" -eq 0 ]
    count_is 0
    said '1 finding in text older than the merge base with origin is hidden'
}

@test "--changed shows a whole-file finding only when the merge base lacks it, whatever its numbers" {
    { printf '# Long\n'; lines 399; printf 'End.\n'; } | put docs/long.md
    { printf '# Grows\n'; lines 399; printf 'End.\n'; } | put docs/grows.md
    { printf '# Short\n'; lines 398; printf 'End.\n'; } | put docs/short.md
    commit_docs "docs: two long pages and one at its budget"
    add_remote
    git -C "$REPO" switch -q -c topic
    # long.md changes but keeps 401 lines, as a sync's block rewrite does: the same finding as on
    # the merge base. grows.md gets one more line, as when a sync's block grows: its finding only
    # counts one more, so it is the merge base's and not the branch's. short.md goes over its
    # budget, which is the branch's own.
    sed -i '200s/^$/Middle./' "$REPO/docs/long.md"
    printf 'More.\n' >> "$REPO/docs/grows.md"
    printf 'More.\n' >> "$REPO/docs/short.md"
    git -C "$REPO" add docs
    commit_docs "docs: a line in the middle, and two more lines"
    run_check --changed
    has docs/short.md 1 length '401 lines'
    count_is 1
    said '2 findings in text older than the merge base with origin are hidden'
    run_check
    has docs/grows.md 1 length '402 lines'
    count_is 3
}

@test "--changed shows a finding that starts on an unchanged line when the branch caused it" {
    {
        printf '# Page\n\n'
        printf '%s\n%s %s.\n\n' "$(sentences 4)" "$(sentences 3)" "$(words 8)"
        printf '%s\n%s.\n\n' "$(words 20)" "$(words 8)"
        printf '%s\n' "$(sentences 9)"
    } | put docs/page.md
    commit_docs "docs: a page near its limits"
    add_remote
    run_check
    has docs/page.md 9 paragraph '90 words'
    count_is 1
    git -C "$REPO" switch -q -c topic
    # One more sentence in the paragraph of 78 words, and four more words in the sentence of 28.
    # Both findings start on a line the branch left as it was; the old paragraph moves down.
    sed -i -e "4a\\$(words 5)." -e "7s/.*/$(words 12)./" "$REPO/docs/page.md"
    git -C "$REPO" add docs/page.md
    commit_docs "docs: a little more"
    run_check --changed
    has docs/page.md 3 paragraph '83 words'
    has docs/page.md 7 sentence '32 words'
    count_is 2
    said '1 finding in text older than the merge base with origin is hidden'
}

@test "--changed shows the findings of a moved, a renamed and a new document, and of links they break" {
    printf '# Page\n\n%s.\n' "$(words 31)" | put docs/page.md
    commit_docs "docs: a page"
    add_remote
    git -C "$REPO" switch -q -c topic
    mkdir "$REPO/docs/old"
    git -C "$REPO" mv docs/page.md docs/old/page.md
    git -C "$REPO" mv docs/guide.md docs/manual.md
    printf '# New\n\n%s.\n' "$(words 33)" | put docs/new.md
    commit_docs "docs: move the pages"
    run_check --changed
    # README.md is as it was, but the page its link names is gone.
    has README.md 26 link 'docs/guide.md is not a tracked file or folder'
    has docs/old/page.md 3 sentence '31 words'
    has docs/new.md 3 sentence '33 words'
    count_is 3
    said 'no finding in text older than the merge base with origin is hidden'
}

@test "--changed reads the changes of a document with a space in its name" {
    printf '# Page\n\n%s.\n' "$(words 31)" | put "docs/my page.md"
    printf '# Other\n\n%s.\n' "$(words 31)" | put "docs/other page.md"
    commit_docs "docs: two pages with spaces"
    add_remote
    git -C "$REPO" switch -q -c topic
    # A new paragraph above the old sentence moves it down. In the other page one word of the
    # sentence changes, so only the diff tells that the finding, with the same text, is new.
    sed -i '2a\Short.\n' "$REPO/docs/my page.md"
    sed -i '3s/w5 /x5 /' "$REPO/docs/other page.md"
    git -C "$REPO" add docs
    commit_docs "docs: a line in each page"
    run_check --changed
    has "docs/other page.md" 3 sentence '31 words'
    [[ $output != *"docs/my page.md"* ]]
    [ "$(wc -l <<< "$output")" -eq 1 ]
    said '1 finding in text older than the merge base with origin is hidden'
}

@test "--changed with --rev checks that commit against its merge base, not the work tree" {
    printf '# Page\n\n%s.\n' "$(words 31)" | put docs/page.md
    commit_docs "docs: an old long sentence"
    add_remote
    git -C "$REPO" switch -q -c topic
    printf '\n%s.\n' "$(words 32)" >> "$REPO/docs/page.md"
    git -C "$REPO" add docs/page.md
    commit_docs "docs: a new long sentence"
    printf '\n%s.\n' "$(words 34)" >> "$REPO/docs/page.md"
    run_check --changed --rev HEAD
    has docs/page.md 5 sentence '32 words'
    count_is 1
    run_check --rev HEAD --changed origin/main
    has docs/page.md 5 sentence '32 words'
    count_is 1
    run_check --changed main --rev HEAD~1
    count_is 0
    said '1 finding in text older than the merge base with main is hidden'
}

@test "--changed finds the remote's default branch without its HEAD, and takes a commit" {
    printf '# Page\n\n%s.\n' "$(words 31)" | put docs/page.md
    commit_docs "docs: an old long sentence"
    add_remote
    git -C "$REPO" remote set-head origin --delete 2> /dev/null || true
    git -C "$REPO" switch -q -c topic
    printf '\n%s.\n' "$(words 32)" >> "$REPO/docs/page.md"
    run_check --changed
    count_is 1
    said 'merge base with origin is hidden'
    run_check --changed "$(git -C "$REPO" rev-parse main)"
    count_is 1
}

@test "--changed without a merge base shows every finding, with a note that Actions shows too" {
    local orphan
    printf '# Page\n\n%s.\n' "$(words 31)" | put docs/page.md
    commit_docs "docs: an old long sentence"
    # No remote origin.
    run_check --changed
    [ "$status" -eq 0 ]
    count_is 1
    said 'no merge base with origin, so every finding is shown'
    orphan=$(git -C "$REPO" commit-tree -m "chore: unrelated" "$(git -C "$REPO" hash-object -w -t tree /dev/null)")
    run_check --changed "$orphan"
    count_is 1
    said "no merge base with $orphan, so every finding is shown"
    GITHUB_ACTIONS=true run_check --changed no-such-branch
    count_is 0
    [[ $output == "::warning file=docs/page.md,line=3,"* ]]
    said '::warning::doc-check: no merge base with no-such-branch, so every finding is shown'
}

@test "--changed shows every finding, with a note, when the merge base's config does not parse" {
    printf '# Page\n\n%s.\n' "$(words 31)" | put docs/page.md
    commit_config BOGUS=1
    add_remote
    git -C "$REPO" switch -q -c topic
    commit_config
    run_check --changed
    [ "$status" -eq 0 ]
    has docs/page.md 3 sentence '31 words'
    count_is 1
    said 'cannot check the merge base with origin, so every finding is shown'
}

@test "--changed under DOC_CHECK=fail refuses a new finding and passes an old one" {
    printf '# Page\n\n%s.\n' "$(words 31)" | put docs/page.md
    commit_config DOC_CHECK=fail
    add_remote
    git -C "$REPO" switch -q -c topic
    printf '\nShort.\n' >> "$REPO/docs/page.md"
    run_check --changed
    [ "$status" -eq 0 ]
    count_is 0
    said '1 finding in text older than the merge base with origin is hidden'
    printf '\n%s.\n' "$(words 32)" >> "$REPO/docs/page.md"
    run_check --changed
    [ "$status" -eq 1 ]
    has docs/page.md 7 sentence '32 words'
    count_is 1
}

@test "--warn shows every finding as a warning and passes, also under DOC_CHECK=fail" {
    printf '# Page\n\n%s.\n' "$(words 31)" | put docs/page.md
    commit_config DOC_CHECK=fail
    run_check --warn
    [ "$status" -eq 0 ]
    has docs/page.md 3 sentence '31 words'
    count_is 1
    said '1 finding in 1 file, as warnings (--warn)'
    GITHUB_ACTIONS=true run_check --warn --rev HEAD
    [ "$status" -eq 0 ]
    [[ $output == "::warning file=docs/page.md,line=3,"* ]]
    run_check
    [ "$status" -eq 1 ]
}

# The run script of ci.yml's doc-check step.
ci_step() {
    awk '/^      - name: The documents keep to docs\/writing\.md/ { on = 1; next }
        on && /^      - / { exit }
        on && script { sub(/^          /, ""); print; next }
        on && /^        run: \|$/ { script = 1 }' "$REPO_ROOT/.github/workflows/ci.yml"
}

# Run ci.yml's doc-check step in $REPO for the event EVENT, as Actions runs it.
run_ci_step() {
    local script
    script=$(ci_step)
    [[ $script == *doc-check* ]] || { printf 'no doc-check step in ci.yml\n' >&2; return 1; }
    run --separate-stderr env EVENT="$1" BASE="${2:-}" GITHUB_ACTIONS=true \
        bash -e -o pipefail -c "cd \"\$1\" && $script" bash "$REPO"
}

@test "ci.yml under DOC_CHECK=fail: old findings leave main and a release green, a new one fails its pull request" {
    local base
    printf '# Page\n\n%s.\n' "$(words 31)" | put docs/page.md
    commit_config DOC_CHECK=fail
    base=$(git -C "$REPO" rev-parse HEAD)
    # A push to main, the weekly run, a run by hand and a release's checks list every finding.
    for event in push schedule workflow_dispatch release; do
        run_ci_step "$event"
        [ "$status" -eq 0 ] || { printf '%s: %s\n%s\n' "$event" "$status" "$stderr" >&2; return 1; }
        [[ $output == "::warning file=docs/page.md,line=3,"* ]]
    done
    git -C "$REPO" switch -q -c topic
    printf '\nShort.\n' >> "$REPO/docs/page.md"
    git -C "$REPO" add docs/page.md
    commit_docs "docs: a short sentence"
    run_ci_step pull_request "$base"
    [ "$status" -eq 0 ]
    [ "$output" = "" ]
    said '1 finding in text older than the merge base'
    printf '\n%s.\n' "$(words 32)" >> "$REPO/docs/page.md"
    git -C "$REPO" add docs/page.md
    commit_docs "docs: a long sentence"
    run_ci_step pull_request "$base"
    [ "$status" -eq 1 ]
    [ "$output" = "::error file=docs/page.md,line=7,title=doc-check sentence::32 words in one sentence; keep it to 30, or make a list" ]
}

@test "--changed takes no option as its base, and --rev still needs a commit" {
    run_check --changed --bogus
    [ "$status" -eq 64 ]
    run_check --changed --rev
    [ "$status" -eq 64 ]
    run_check --changed main extra
    [ "$status" -eq 64 ]
}

@test "the MANIFEST's copies are read only in repo-standard, which also reads the blocks" {
    local copy
    printf '# Writing\n\n%s.\n' "$(words 31)" | put docs/writing.md
    printf '%s.\n' "$(words 31)" | put blocks/CONTRIBUTING.md/workflow.md
    copy=$(git -C "$REPO" rev-parse :docs/writing.md)
    printf 'standard 1.0.0\nfile    all      %s  100644  docs/writing.md\n' "$copy" |
        put .github/standard/MANIFEST
    run_check
    count_is 0
    write_config ROLE=source
    run_check
    has docs/writing.md 3 sentence
    has blocks/CONTRIBUTING.md/workflow.md 1 sentence
    count_is 2
}

@test "the writing rules keep to themselves" {
    put docs/writing.md < "$REPO_ROOT/docs/writing.md"
    run_check
    [ "$status" -eq 0 ]
    [ "$output" = "" ]
}

@test "pre-push under DOC_CHECK=fail refuses a commit with a finding, and passes it once fixed" {
    git -C "$REPO" -c core.hooksPath=no-hooks commit -q -m "docs: a readme"
    commit_config DOC_CHECK=fail
    printf '# Page\n\n%s.\n' "$(words 31)" | put docs/page.md
    git -C "$REPO" -c core.hooksPath=no-hooks commit -q -m "docs: a long sentence"
    run_pre_push refs/heads/topic
    [ "$status" -eq 1 ]
    [[ $output == *"docs/page.md:3: sentence: 31 words"* ]]
    [[ $output == *"doc-check refused the push"* ]]
    # Without a remote branch there is no merge base, so every finding counts.
    [[ $output == *"no merge base with origin, so every finding is shown"* ]]
    printf '# Page\n\nShort.\n' | put docs/page.md
    git -C "$REPO" -c core.hooksPath=no-hooks commit -q -m "docs: a short sentence"
    run_pre_push refs/heads/topic
    [ "$status" -eq 0 ]
}

@test "pre-push under DOC_CHECK=warn leaves the documents to CI" {
    git -C "$REPO" -c core.hooksPath=no-hooks commit -q -m "docs: a readme"
    commit_config
    printf '# Page\n\n%s.\n' "$(words 31)" | put docs/page.md
    git -C "$REPO" -c core.hooksPath=no-hooks commit -q -m "docs: a long sentence"
    run_pre_push refs/heads/topic
    [ "$status" -eq 0 ]
    [[ $output != *doc-check* ]]
}

@test "pre-push under DOC_CHECK=fail refuses only a finding the branch brings, as CI does" {
    printf '# Page\n\n%s.\n' "$(words 31)" | put docs/page.md
    commit_config DOC_CHECK=fail
    add_remote
    git -C "$REPO" switch -q -c topic
    printf '\nShort.\n' >> "$REPO/docs/page.md"
    git -C "$REPO" add docs/page.md
    commit_docs "docs: a short sentence"
    run_pre_push refs/heads/topic
    [ "$status" -eq 0 ]
    printf '\n%s.\n' "$(words 32)" >> "$REPO/docs/page.md"
    git -C "$REPO" add docs/page.md
    commit_docs "docs: a long sentence"
    run_pre_push refs/heads/topic
    [ "$status" -eq 1 ]
    [[ $output == *"docs/page.md:7: sentence: 32 words"* ]]
    [[ $output != *"docs/page.md:3:"* ]]
    [[ $output == *"doc-check refused the push"* ]]
}
