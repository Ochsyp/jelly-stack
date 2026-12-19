#!/usr/bin/env bats
# bats file_tags=lint
# lint.bats of the repository standard: the same file in every repository; never edit it here.
# Syntax checks (sh -n, dash -n where present, bash -n), ShellCheck, the modes git stores, LF
# line ends, and image pins, for the hooks, the standard's tools and tests, and the shell scripts
# in ci/. CI runs it on Linux in every repository; on Windows the other suites run without it.

# The sh -c scripts, the actionlint template and the fixtures are single-quoted on purpose.
# shellcheck disable=SC2016
load lib

setup() {
    isolate_home
}

# Print the shell files to lint, relative to REPO_ROOT, as "sh PATH" or "bash PATH": the hooks
# and lib.sh, the standard's bin/ and tests/, and every script in ci/ with a shell shebang.
shell_files() {
    local path first
    while IFS= read -r path; do
        case $path in
            .githooks/rules/*) continue ;;
            .githooks/lib.sh) printf 'sh %s\n' "$path"; continue ;;
            *.bash | *.bats) printf 'bash %s\n' "$path"; continue ;;
        esac
        first=
        IFS= read -r first < "$REPO_ROOT/$path" || true
        case $first in
            '#!/bin/sh'*) printf 'sh %s\n' "$path" ;;
            '#!/bin/bash'* | '#!/usr/bin/env bash'*) printf 'bash %s\n' "$path" ;;
        esac
    done < <(git -C "$REPO_ROOT" ls-files -- .githooks .github/standard/bin .github/standard/tests ci)
}

@test "the hooks, lib.sh and the sh scripts pass sh -n, and dash -n where dash exists" {
    local shell path checked=0
    while read -r shell path; do
        [[ $shell == sh ]] || continue
        sh -n "$REPO_ROOT/$path"
        if command -v dash > /dev/null 2>&1; then
            dash -n "$REPO_ROOT/$path"
        fi
        checked=$((checked + 1))
    done < <(shell_files)
    (( checked >= 8 ))
}

@test "the bash scripts and helpers pass bash -n" {
    local shell path
    while read -r shell path; do
        [[ $shell == bash && $path != *.bats ]] || continue
        bash -n "$REPO_ROOT/$path"
    done < <(shell_files)
}

@test "ShellCheck reports nothing in the hooks, the standard's tools and tests, and ci/" {
    local -a paths=()
    local shell path
    need command shellcheck
    while read -r shell path; do
        paths+=("$path")
    done < <(shell_files)
    run_shellcheck "${paths[@]}"
    [ "$status" -eq 0 ] || { shellcheck_code_counts >&2; printf '%s\n' "$output" >&2; return 1; }
}

@test "a ShellCheck on PATH other than the pinned one gets a note that says how to get the pinned one" {
    local pinned note=$BATS_TEST_TMPDIR/note
    pinned=$(sed -n 's/^readonly SHELLCHECK_VERSION=//p' "$REPO_ROOT/.github/standard/bin/install-tools")
    [ -n "$pinned" ]
    stub_init
    mkstub shellcheck <<< 'printf "ShellCheck - shell script analysis tool\nversion: 0.1.0\n"'
    PATH="$STUB_BIN:$PATH" shellcheck_version_note 3> "$note"
    [ "$(cat "$note")" = "# ShellCheck 0.1.0 is on PATH, but the standard's CI runs $pinned; on Linux x86_64 run PATH=\$(.github/standard/bin/install-tools shellcheck):\$PATH first" ] ||
        { cat "$note" >&2; return 1; }
    # The Windows build ends its lines in CR.
    mkstub shellcheck <<< "printf 'version: %s\\r\\n' '$pinned'"
    PATH="$STUB_BIN:$PATH" shellcheck_version_note 3> "$note"
    [ ! -s "$note" ] || { cat "$note" >&2; return 1; }
    # A closed fd 3 loses the note, never the test.
    mkstub shellcheck <<< 'printf "version: 0.1.0\n"'
    PATH="$STUB_BIN:$PATH" shellcheck_version_note 3>&- 2> /dev/null
}

# grep -q, -m and -L stop reading at their answer, so the writer before them can die of SIGPIPE,
# and pipefail then turns a match into a failure (ShellCheck 0.12.0's SC2337). The standard's
# bash tools (bin/, lib.bash included, which runs under its callers' pipefail) and its tests that
# set pipefail match from a variable or a herestring instead. The check reads the options before
# the pattern only. A repository's own ci/ scripts are its own business, so it leaves them out.
@test "no bash tool of the standard, nor a test that sets pipefail, pipes into grep -q, -m or -L" {
    local shell path line checked=0
    local -a found=()
    while read -r shell path; do
        [[ $shell == bash && $path == .github/standard/* ]] || continue
        [[ $path == .github/standard/bin/* ]] ||
            grep -q -E '^[[:space:]]*set [^#]*pipefail' "$REPO_ROOT/$path" || continue
        checked=$((checked + 1))
        while IFS= read -r line; do
            found+=("$path:$line")
        done < <(tr -d '\r' < "$REPO_ROOT/$path" | awk '
            # A line that ends in a pipe continues on the next one; || and |& are no pipe here.
            /^[[:space:]]*#/ && carry == "" { next }
            {
                text = $0
                gsub(/\|\|/, " OR ", text)
                gsub(/\|&/, "|", text)
                if (carry != "") text = carry " " text; else start = NR
                if (text ~ /\|[[:space:]]*\\?[[:space:]]*$/) { sub(/\\[[:space:]]*$/, "", text); carry = text; next }
                carry = ""
                n = split(text, part, /\|[[:space:]]*/)
                for (i = 2; i <= n; i++) {
                    cmd = part[i]
                    sub(/^command[[:space:]]+/, "", cmd)
                    if (cmd !~ /^([^[:space:]]*\/)?grep([[:space:]]|$)/) continue
                    m = split(cmd, word, /[[:space:]]+/)
                    for (j = 2; j <= m; j++) {
                        if (word[j] !~ /^-/ || word[j] == "-e" || word[j] == "--") break
                        if (word[j] ~ /^-[A-Za-z]*[qmL]/ || word[j] ~ /^--(quiet|silent|max-count|files-without-match)/) {
                            print start; break
                        }
                    }
                }
            }')
    done < <(shell_files)
    (( checked >= 5 ))
    (( ${#found[@]} == 0 )) || { printf 'pipes into grep -q, -m or -L: %s\n' "${found[@]}" >&2; return 1; }
}

@test "git stores files with a shebang and .bats files as 100755, the others as 100644" {
    local mode path want first
    while read -r mode _ _ path; do
        first=
        IFS= read -r first < "$REPO_ROOT/$path" || true
        if [[ $first == '#!'* || $path == *.bats ]]; then want=100755; else want=100644; fi
        if [[ $mode != "$want" ]]; then
            printf '%s is stored with mode %s, not %s\n' "$path" "$mode" "$want" >&2
            return 1
        fi
    done < <(git -C "$REPO_ROOT" ls-files -s -- .githooks .github/standard ci)
}

@test "every hook and every tool of bin/ is a shell script that the lint checks" {
    local path
    local listed
    listed=$(shell_files)
    while IFS= read -r path; do
        [[ $path == .githooks/rules/* ]] && continue
        if [[ $listed != *" $path"* ]]; then
            printf '%s is not linted: give it a #!/bin/sh or #!/bin/bash line\n' "$path" >&2
            return 1
        fi
    done < <(git -C "$REPO_ROOT" ls-files -- .githooks .github/standard/bin)
}

@test "the standard's files and the ci/ shell scripts hold no CR byte" {
    local -a files=()
    local path
    while IFS= read -r path; do
        files+=("$REPO_ROOT/$path")
    done < <(git -C "$REPO_ROOT" ls-files -- .githooks .github/standard
        shell_files | awk '$2 ~ /^ci\// { print $2 }')
    (( ${#files[@]} > 0 ))
    # -U keeps a grep that reads files in text mode from dropping each CR before it matches.
    run grep -U -l $'\r' -- "${files[@]}"
    [ "$status" -eq 1 ]
}

# Print "FILE:LINE: REFERENCE" for each image reference without @sha256: in the files given, FILE
# as given: a FROM line, an image: key, a docker:// reference, and an image= option such as
# buildx's driver-opts. FROM counts in capitals, as prose says "from", and in any case in a file
# named Dockerfile, where Docker reads both. A FROM line may name "scratch" or an earlier stage of
# its file, and skips options such as --platform. A reference built from a workflow expression is
# left to the rule that builds it; one built from a Dockerfile ARG is found, as its default cannot
# be read here.
unpinned_images() {
    local path
    for path in "$@"; do
        awk -v file="$path" -v dockerfile="$([[ ${path##*/} == Dockerfile* ]] && echo 1)" '
            { line = $0; sub(/\r$/, "", line) }
            line ~ /^[ \t]*FROM[ \t]/ || (dockerfile && toupper(line) ~ /^[ \t]*FROM[ \t]/) {
                n = split(line, w, /[ \t]+/)
                i = (w[1] == "") ? 2 : 1
                for (i++; i <= n && w[i] ~ /^--/; i++) ;
                ref = w[i]
                if (i + 2 <= n && toupper(w[i + 1]) == "AS") stage[tolower(w[i + 2])] = 1
                if (ref == "" || ref ~ /@sha256:|\$\{\{/ || tolower(ref) == "scratch" || (tolower(ref) in stage)) next
                print file ":" FNR ": FROM " ref
                next
            }
            {
                r = line
                while (match(r, /image:[ \t]+[^ \t]+|image=[A-Za-z0-9][A-Za-z0-9._\/-]*[:\/][^ \t,$]+|docker:\/\/[^ \t]+/)) {
                    ref = substr(r, RSTART, RLENGTH)
                    r = substr(r, RSTART + RLENGTH)
                    if (ref !~ /@sha256:|\$\{\{/) print file ":" FNR ": " ref
                }
            }' "$path"
    done
}

# The files whose image references must be pinned, relative to the repository $1: ci/, .github/
# without the standard's test fixtures, and a root Dockerfile, which the image kind builds.
image_files() {
    git -C "$1" ls-files -- ci .github Dockerfile ':!.github/standard/tests'
}

@test "every image reference in ci/, .github/ and a root Dockerfile carries @sha256:" {
    local -a files=()
    local path
    while IFS= read -r path; do
        files+=("$path")
    done < <(image_files "$REPO_ROOT")
    (( ${#files[@]} > 0 ))
    # From the root, so that each finding names the file as the repository does.
    cd "$REPO_ROOT"
    run unpinned_images "${files[@]}"
    [ -z "$output" ] || {
        printf '%s\n' "$output" | sed 's/$/: an image without its sha256 digest; pin it as NAME:TAG@sha256:DIGEST/' >&2
        return 1
    }
}

@test "a root Dockerfile is among the files whose images must be pinned" {
    local repo=$BATS_TEST_TMPDIR/repo
    git init -q "$repo"
    mkdir -p "$repo/ci" "$repo/sub"
    printf 'FROM debian:13\n' | tee "$repo/Dockerfile" "$repo/ci/Dockerfile" > "$repo/sub/Dockerfile"
    git -C "$repo" add -A
    run image_files "$repo"
    [ "$output" = $'Dockerfile\nci/Dockerfile' ] || { printf '%s\n' "$output" >&2; return 1; }
}

@test "an image reference without @sha256: is found in each form, an image= option included" {
    printf '%s\n' 'FROM debian:13' '    container:' '      image: debian:13' 'uses: docker://alpine:3.22' \
        '          driver-opts: image=moby/buildkit:v0.34.1' 'image=$1' 'type=image,name=x' \
        'image=ghcr.io/$(printf x)' \
        '          driver-opts: image=moby/buildkit:v0.34.1@sha256:0123' > "$BATS_TEST_TMPDIR/pins.yml"
    run unpinned_images "$BATS_TEST_TMPDIR/pins.yml"
    [ "${#lines[@]}" -eq 4 ] || { printf '%s\n' "$output" >&2; return 1; }
    [ "${lines[0]}" = "$BATS_TEST_TMPDIR/pins.yml:1: FROM debian:13" ]
    [ "${lines[3]}" = "$BATS_TEST_TMPDIR/pins.yml:5: image=moby/buildkit:v0.34.1" ]
}

# An earlier stage and scratch are no images to pin; an option before the image is skipped.
@test "a FROM line passes for scratch and an earlier stage, and is found for an image after an option" {
    printf '%s\r\n' 'FROM debian:13@sha256:0123 AS build' 'FROM build' 'FROM Build as test' 'FROM scratch' \
        'COPY --from=build /x /x' 'FROM --platform=$BUILDPLATFORM alpine:3.22 AS tools' \
        'FROM ${BASE}' 'FROM later' 'FROM python:3.13 AS later' 'from node:24' > "$BATS_TEST_TMPDIR/Dockerfile"
    printf 'description: from node:24 on\nfrom node:24\n' > "$BATS_TEST_TMPDIR/notes.yml"
    run unpinned_images "$BATS_TEST_TMPDIR/Dockerfile" "$BATS_TEST_TMPDIR/notes.yml"
    # shellcheck disable=SC2016
    [ "$output" = "$(printf "$BATS_TEST_TMPDIR/Dockerfile:%s\n" '6: FROM alpine:3.22' '7: FROM ${BASE}' \
        '8: FROM later' '9: FROM python:3.13' '10: FROM node:24')" ] ||
        { printf '%s\n' "$output" >&2; return 1; }
}

@test "actionlint finds nothing in the workflows but the ubuntu-26.04 label it does not know yet" {
    local message
    need command actionlint
    # actionlint 1.7.12 does not know that runner label; ci.yml ignores exactly that error.
    # actionlint turns each \n of a -format string into a line feed before it parses the template,
    # so the line feed stands outside the template's actions.
    run --separate-stderr sh -c 'cd "$1" && exec actionlint -no-color -format "$2"' sh "$REPO_ROOT" \
        '{{range $err := .}}{{$err.Message}}\n{{end}}'
    [ "$status" -le 1 ] || { printf '%s\n' "$stderr" >&2; return 1; }
    while IFS= read -r message; do
        [[ -z $message || $message == 'label "ubuntu-26.04" is unknown'* ]] ||
            { printf 'actionlint: %s\n' "$message" >&2; return 1; }
    done <<< "$output"
}
