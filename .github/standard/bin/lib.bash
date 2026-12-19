# shellcheck shell=bash
# lib.bash of the repository standard's tools: the same file in every repository; never edit it
# here. The bash tools of .github/standard/bin source it; it runs nothing by itself.
#   say TEXT...           print "TOOL: TEXT" on stderr
#   error TEXT...         the same, as an error annotation (::error::) in Actions
#   die TEXT...           error TEXT, then exit 1
#   on_windows            true in Git Bash and the other Windows shells
#   win_path PATH         PATH as Windows writes it in Git Bash, unchanged elsewhere
#   mixed_path PATH       PATH with a drive letter and forward slashes in Git Bash (C:/...), which
#                         bash and PowerShell both read, so a hook of either kind gets it; unchanged
#                         elsewhere
#   has_hook NAME         true when ci/NAME or ci/NAME.ps1 exists
#   run_hook NAME ARGS... run ci/NAME, then ci/NAME.ps1, with ARGS (the ci/ interface)
#   version_lt A B        true when version A is lower than version B, both X.Y.Z
#   check_sums DIR        true when DIR/SHA256SUMS lists exactly the other files of DIR and
#                         matches them; else false after an error that names the problem
#   check_version_file FILE X.Y.Z
#                         true when FILE holds the bytes X.Y.Z, then at most one CR and one
#                         newline; else false after an error that names the problem and
#                         speaks of VERSION in the archive
#   extract ARCHIVE PATH  print the member PATH of a .zip or .tar.gz ARCHIVE; status 1 without a
#                         word when ARCHIVE reads but holds no PATH, status 2 after an error
#                         "cannot read ARCHIVE: REASON" when it cannot be read
#   zip_reader            print what extract reads a zip with: unzip, or where there is none, as
#                         in Git Bash since 2026, the path of Windows' own tar.exe; false when
#                         there is neither
#   json_value FILE KEY   print the value of KEY in a release JSON file with one key per line,
#                         without its quotes; false unless KEY is there exactly once
#   default_branch REMOTE print the ref of REMOTE's default branch: its HEAD as a clone records
#                         it, else main, else master; false when it has none of them
# TOOL is the name of the script that sources this file. The tools run from the top of the
# repository, where ci/ lives.

std_tool=${0##*/}

say() {
    printf '%s: %s\n' "$std_tool" "$*" >&2
}

error() {
    if [[ ${GITHUB_ACTIONS:-} == true ]]; then
        printf '::error::%s: %s\n' "$std_tool" "$*" >&2
    else
        say "$@"
    fi
}

die() {
    error "$@"
    exit 1
}

on_windows() {
    case $(uname -s) in
        MINGW* | MSYS* | CYGWIN*) return 0 ;;
        *) return 1 ;;
    esac
}

win_path() {
    if command -v cygpath > /dev/null 2>&1; then
        cygpath -w "$1"
    else
        printf '%s\n' "$1"
    fi
}

mixed_path() {
    if command -v cygpath > /dev/null 2>&1; then
        cygpath -m "$1"
    else
        printf '%s\n' "$1"
    fi
}

has_hook() {
    [[ -f ci/$1 || -f ci/$1.ps1 ]]
}

version_lt() {
    local -a first second
    IFS=. read -r -a first <<< "$1"
    IFS=. read -r -a second <<< "$2"
    if (( first[0] != second[0] )); then (( first[0] < second[0] )); return; fi
    if (( first[1] != second[1] )); then (( first[1] < second[1] )); return; fi
    (( first[2] < second[2] ))
}

check_sums() {
    local listed present file
    if [[ ! -f $1/SHA256SUMS ]]; then
        error "the assets have no SHA256SUMS"
        return 1
    fi
    listed=$(sed 's/^[^ ]* [ *]//' "$1/SHA256SUMS" | LC_ALL=C sort)
    present=$(for file in "$1"/*; do
        if [[ -f $file && ${file##*/} != SHA256SUMS ]]; then printf '%s\n' "${file##*/}"; fi
    done | LC_ALL=C sort)
    if [[ $listed != "$present" ]]; then
        error "SHA256SUMS must list exactly the assets"
        return 1
    fi
    if ! (cd "$1" && sha256sum --check --strict --quiet SHA256SUMS) > /dev/null 2>&1; then
        error "SHA256SUMS does not match the assets"
        return 1
    fi
}

check_version_file() {
    local got
    # The bytes as they are, so a blank line after the version counts as a second line.
    got=$(head -c 1024 "$1"; printf x)
    got=${got%x}
    got=${got%$'\n'}
    got=${got%$'\r'}
    if [[ $got == *[$'\r\n']* ]]; then
        error "VERSION in the archive holds more than one line"
        return 1
    fi
    if [[ $got != "$2" ]]; then
        # Shown short and harmless: the text goes into an Actions annotation.
        got=${got//[^0-9A-Za-z.-]/?}
        got=${got:0:40}
        error "VERSION in the archive says ${got:-nothing}, not $2"
        return 1
    fi
}

zip_reader() {
    local root=${SYSTEMROOT:-${SystemRoot:-}}
    if command -v unzip > /dev/null 2>&1; then
        printf 'unzip\n'
    elif on_windows && [[ -n $root ]] && root=$(cygpath -u "$root") && [[ -f $root/System32/tar.exe ]]; then
        printf '%s\n' "$root/System32/tar.exe"
    else
        return 1
    fi
}

extract() {
    local archive=$1 member=$2 reader="" pattern err reason status=0
    local -a command
    if [[ ! -f $archive || ! -r $archive ]]; then
        error "cannot read ${archive##*/}: it is no file that can be read"
        return 2
    fi
    case $archive in
        *.zip)
            if ! reader=$(zip_reader); then
                error "cannot read ${archive##*/}: this host has neither unzip nor Windows' tar.exe"
                return 2
            fi
            if [[ $reader == unzip ]]; then
                # unzip takes the name as a pattern; [c] keeps each [, * and ? literal.
                pattern=${member//\[/[[]}
                pattern=${pattern//\*/[*]}
                pattern=${pattern//\?/[?]}
                command=(unzip -p "$archive" "$pattern")
            else
                # Windows' bsdtar by its full path, since the tar that Git Bash finds first is
                # GNU tar, which reads no zip; it gets the archive's Windows path.
                command=("$reader" -xOf "$(win_path "$archive")" "$member")
            fi
            ;;
        # tar reads the archive on stdin, so it never takes a path with a colon for a remote tape
        # host. Its messages in English, since the missing member is told by one; unzip keeps the
        # locale, or it matches no UTF-8 name.
        *) command=(env LC_ALL=C tar -xzOf - "$member") ;;
    esac
    # The member goes to stdout as it comes; the messages are kept, so that a member printed
    # with a warning, such as a wrong CRC-32, still fails. MSYS2_ARG_CONV_EXCL keeps Git Bash
    # from rewriting the name for tar.exe.
    { err=$(MSYS2_ARG_CONV_EXCL='*' "${command[@]}" 2>&1 >&3 < "$archive") || status=$?; } 3>&1
    err=${err//$'\r'/}
    if (( status == 0 )) && [[ -z $err ]]; then
        return 0
    fi
    # No such member: unzip ends with 11, and each tar says "Not found in archive", then that it
    # fails for that. tar.exe may name itself with a drive letter, so no line is anchored there.
    # tar.exe also reads the name as a pattern; release names hold no [, * or ?.
    if (( status != 0 )) && [[ $reader != unzip || $status -eq 11 ]] && ! grep -q -v -E \
        ': Not found in archive$|: (Exiting with failure status|Error exit delayed) |^caution: filename not matched: ' \
        <<< "$err"; then
        return 1
    fi
    reason=$(grep -m 1 . <<< "$err" || :)
    error "cannot read ${archive##*/}: ${reason:-it ended with status $status}"
    return 2
}

json_value() {
    local value
    value=$(sed -n 's/^[[:space:]]*"'"$2"'"[[:space:]]*:[[:space:]]*"\{0,1\}\([^",]*\)"\{0,1\}[[:space:]]*,\{0,1\}[[:space:]]*$/\1/p' \
        "$1" | tr -d '\r') || return 1
    [[ -n $value && $value != *$'\n'* ]] || return 1
    printf '%s\n' "$value"
}

# Run ci/NAME with ARGS when it exists, then ci/NAME.ps1 with ARGS under Windows PowerShell 5.1,
# as the ci/ interface sets it: -NoProfile -ExecutionPolicy Bypass, with TEMP and TMP set to
# RUNNER_TEMP.
# Return the first failing status, or 0. Off Windows, a ci/NAME.ps1 ends the tool with an error.
# POWERSHELL names the PowerShell to run (default powershell.exe).
run_hook() {
    local name=$1 temp
    shift
    if [[ -f ci/$name ]]; then
        "./ci/$name" "$@" || return
    fi
    if [[ -f ci/$name.ps1 ]]; then
        on_windows || die "ci/$name.ps1 needs Windows PowerShell 5.1, which runs on Windows only"
        temp=$(win_path "${RUNNER_TEMP:-${TMPDIR:-/tmp}}")
        TEMP=$temp TMP=$temp "${POWERSHELL:-powershell.exe}" -NoProfile -ExecutionPolicy Bypass \
            -File "$(win_path "ci/$name.ps1")" "$@" || return
    fi
}

default_branch() {
    local ref
    for ref in "$(git symbolic-ref --quiet "refs/remotes/$1/HEAD" 2> /dev/null || true)" \
        "refs/remotes/$1/main" "refs/remotes/$1/master"; do
        if [[ -n $ref ]] && git rev-parse --verify --quiet "$ref^{commit}" > /dev/null; then
            printf '%s\n' "$ref"
            return 0
        fi
    done
    return 1
}
