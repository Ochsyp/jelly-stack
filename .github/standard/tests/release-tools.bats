#!/usr/bin/env bats
# release-tools.bats of the repository standard: the same file in every repository; never edit
# it here. release-prepare, release-build, release-draft, release-promote and release-verify
# against synthetic repositories and releases, with the gh and docker stubs of stub-bin. Every
# value is synthetic.

# The sh -c scripts are single-quoted, and bats runs each test in a subshell, both on purpose.
# shellcheck disable=SC2016,SC2030,SC2031
load lib

URL=https://github.com/example-owner/example
SLUG=example-owner/example

setup() {
    isolate_home
    export STUB_LOG="$BATS_TEST_TMPDIR/stub.log"
    export STUB_GH="$BATS_TEST_TMPDIR/gh"
    export STUB_DOCKER_TAGS="$BATS_TEST_TMPDIR/docker-tags"
    mkdir -p "$STUB_GH"
    : > "$STUB_LOG"
    : > "$STUB_DOCKER_TAGS"
    unset GITHUB_ACTIONS GITHUB_REF GITHUB_ACTOR GH_TOKEN STUB_GH_READONLY VERSION COMMIT
    export GITHUB_REPOSITORY=$SLUG
}

# The name of the gh stub's reply file for the call ARGS, as stub-bin/gh builds it.
gh_key() {
    local key
    key=$(printf '%s ' "$@" | sed 's/[^A-Za-z0-9.-]\{1,\}/_/g')
    if (( ${#key} > 120 )); then key=$(printf '%s' "$key" | sha256sum | cut -c 1-64); fi
    printf '%s\n' "$key"
}

# Make the gh call ARGS print stdin, and exit with RC when that is set.
gh_reply() {
    local key
    key=$(gh_key "$@")
    cat > "$STUB_GH/$key"
    [[ -z ${RC:-} ]] || printf '%s\n' "$RC" > "$STUB_GH/$key.rc"
}

# Run the tool $1 with the other arguments in $REPO, with the stubs first on PATH, through bats
# `run`, stderr apart.
tool() {
    local name=$1
    shift
    run --separate-stderr env PATH="$REPO_ROOT/.github/standard/tests/stub-bin:$PATH" \
        sh -c 'cd "$1" && shift && exec bash ".github/standard/bin/$0" "$@"' "$name" "$REPO" "$@"
}

# Commit everything in $REPO with the message $1, as the author $2 (Test User by default).
commit_all() {
    git -C "$REPO" add -A
    git -C "$REPO" -c core.hooksPath=no-hooks -c user.name="${2:-Test User}" commit -q --allow-empty -m "$1"
}

# A repository at $REPO of the release kind $1 with the config lines that follow, at VERSION
# 1.0.0-dev, with no release yet and one line under [Unreleased].
release_repo() {
    make_repo
    write_config "RELEASE_KIND=$1" "${@:2}"
    printf '1.0.0-dev\n' > "$REPO/VERSION"
    printf '%s\n' '# Changelog' '' \
        'All notable changes to this project are listed here. The format follows' \
        '[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow' \
        '[Semantic Versioning](https://semver.org/spec/v2.0.0.html). There are no releases yet.' '' \
        '## [Unreleased]' '' '### Added' '' '- A first feature.' '' "[Unreleased]: $URL/commits/main" \
        > "$REPO/CHANGELOG.md"
    commit_all "feat: a first feature"
}

@test "release-prepare writes a first release: VERSION, its section, the state sentence and the links" {
    release_repo tar
    tool release-prepare 1.0.0
    [ "$status" -eq 0 ] || { printf '%s\n' "$stderr" >&2; return 1; }
    [[ $output == *"## What and why"* && $output == *"Release 1.0.0"* ]]
    [[ $output == *$'\nDependency updates since the start:\n'* ]]
    [ "$(cat "$REPO/VERSION")" = 1.0.0 ]
    grep -q -x -F "## [1.0.0] - $(date -u +%F)" "$REPO/CHANGELOG.md"
    grep -q -x -F 'Each version is the GitHub release `vX.Y.Z`.' "$REPO/CHANGELOG.md"
    [[ $(cat "$REPO/CHANGELOG.md") != *"There are no releases yet."* ]]
    grep -q -x -F "[Unreleased]: $URL/compare/v1.0.0...HEAD" "$REPO/CHANGELOG.md"
    grep -q -x -F "[1.0.0]: $URL/releases/tag/v1.0.0" "$REPO/CHANGELOG.md"
    [ -z "$(awk 'length($0) > 100' "$REPO/CHANGELOG.md")" ]
    run bash -c 'cd "$1" && bash .github/standard/bin/release-meta check < /dev/null' sh "$REPO"
    [ "$status" -eq 0 ] || { printf '%s\n' "$output" >&2; return 1; }
    [[ $output == *"state=pending"* ]]
}

@test "release-prepare writes a later release with VERSION_COPY, and names the Dependabot updates" {
    release_repo tar 'VERSION_COPY=version.txt|version = X.Y.Z'
    printf 'version = 1.0.0-dev\n' > "$REPO/version.txt"
    commit_all "feat: a version file"
    tool release-prepare 1.0.0
    [ "$status" -eq 0 ] || { printf '%s\n' "$stderr" >&2; return 1; }
    commit_all "chore: release 1.0.0"
    git -C "$REPO" tag v1.0.0
    commit_all "ci: bump an action" 'dependabot[bot]'
    sed -i 's/^## \[Unreleased\]$/## [Unreleased]\n\n### Fixed\n\n- A fix./' "$REPO/CHANGELOG.md"
    printf '1.0.1-dev\n' > "$REPO/VERSION"
    printf 'version = 1.0.1-dev\n' > "$REPO/version.txt"
    commit_all "fix: a fix"
    tool release-prepare 1.1.0
    [ "$status" -eq 0 ] || { printf '%s\n' "$stderr" >&2; return 1; }
    [[ $output == *$'\nDependency updates since v1.0.0:\n- ci: bump an action\n'* ]]
    [ "$(cat "$REPO/version.txt")" = "version = 1.1.0" ]
    grep -q -x -F "[Unreleased]: $URL/compare/v1.1.0...HEAD" "$REPO/CHANGELOG.md"
    grep -q -x -F "[1.1.0]: $URL/compare/v1.0.0...v1.1.0" "$REPO/CHANGELOG.md"
    grep -q -x -F "[1.0.0]: $URL/releases/tag/v1.0.0" "$REPO/CHANGELOG.md"
    run bash -c 'cd "$1" && git tag --list "v*" | bash .github/standard/bin/release-meta check' sh "$REPO"
    [[ $output == *"state=pending"* ]]
}

@test "release-prepare refuses a version that is not new, an empty [Unreleased] and a bad version" {
    release_repo tar
    tool release-prepare 1.0.0
    commit_all "chore: release 1.0.0"
    git -C "$REPO" tag v1.0.0
    tool release-prepare 1.0.0
    [ "$status" -eq 1 ]
    [[ $stderr == *"1.0.0 is not above the newest tag v1.0.0"* ]]
    tool release-prepare 1.1.0
    [ "$status" -eq 1 ]
    [[ $stderr == *"[Unreleased] holds nothing to release"* ]]
    tool release-prepare 1.2
    [ "$status" -eq 64 ]
}

@test "release-prepare rebuilds the MANIFEST with tools/manifest where ROLE=source, VERSION staged first" {
    release_repo tar ROLE=source
    mkdir -p "$REPO/tools"
    # tools/manifest reads the index, so it must find the new VERSION there.
    printf '#!/bin/sh\necho ran > "%s/manifest-ran"\ngit show :VERSION > "%s/manifest-version"\n' \
        "$BATS_TEST_TMPDIR" "$BATS_TEST_TMPDIR" > "$REPO/tools/manifest"
    commit_all "chore: a manifest tool"
    tool release-prepare 1.0.0
    [ "$status" -eq 0 ] || { printf '%s\n' "$stderr" >&2; return 1; }
    [ "$(cat "$BATS_TEST_TMPDIR/manifest-version")" = 1.0.0 ]
    [ -f "$BATS_TEST_TMPDIR/manifest-ran" ]
}

@test "release-build builds a tar archive with its manifest, RELEASE_ASSETS, SHA256SUMS and notes, twice the same" {
    local commit out=$BATS_TEST_TMPDIR/out
    release_repo tar 'RELEASE_ASSETS=example-release.json'
    tool release-prepare 1.0.0
    commit_all "chore: release 1.0.0"
    commit=$(git -C "$REPO" rev-parse HEAD)
    GITHUB_REF=refs/heads/main tool release-build --out "$out"
    [ "$status" -eq 0 ] || { printf '%s\n' "$stderr" >&2; return 1; }
    [ "$(cd "$out/assets" && find . -type f | LC_ALL=C sort | tr '\n' ' ')" = \
        "./SHA256SUMS ./example-1.0.0.tar.gz ./example-release.json " ]
    (cd "$out/assets" && sha256sum --check --strict --quiet SHA256SUMS)
    tar -xzOf "$out/assets/example-1.0.0.tar.gz" example-1.0.0/example-release.json > "$BATS_TEST_TMPDIR/manifest.json"
    cmp "$BATS_TEST_TMPDIR/manifest.json" "$out/assets/example-release.json"
    grep -q '"schema": 1,' "$out/assets/example-release.json"
    grep -q '"name": "example",' "$out/assets/example-release.json"
    grep -q '"version": "1.0.0",' "$out/assets/example-release.json"
    grep -q '"tag": "v1.0.0",' "$out/assets/example-release.json"
    grep -q "\"commit\": \"$commit\"" "$out/assets/example-release.json"
    [ "$(cat "$out/notes.md")" = $'### Added\n\n- A first feature.' ]
    tool release-build --dry-run --out "$BATS_TEST_TMPDIR/dry"
    [ "$status" -eq 0 ] || { printf '%s\n' "$stderr" >&2; return 1; }
    [[ $stderr == *"the two builds are the same, byte for byte"* ]]
    GITHUB_REF=refs/heads/feat/x tool release-build --out "$BATS_TEST_TMPDIR/other"
    [ "$status" -eq 1 ]
    [[ $stderr == *"a release is built from refs/heads/main only"* ]]
    GITHUB_REF=refs/heads/main tool release-build --out "$out"
    [ "$status" -eq 1 ]
    [[ $stderr == *"is not empty"* ]]
}

@test "release-build leaves out a folder whose every file export-ignore keeps out" {
    local out=$BATS_TEST_TMPDIR/out
    release_repo tar
    mkdir -p "$REPO/docs" "$REPO/kept"
    printf 'rules\n' > "$REPO/docs/writing.md"
    printf 'kept\n' > "$REPO/kept/file.txt"
    printf '/docs/writing.md export-ignore\n' >> "$REPO/.gitattributes"
    tool release-prepare 1.0.0
    commit_all "chore: release 1.0.0"
    GITHUB_REF=refs/heads/main tool release-build --out "$out"
    [ "$status" -eq 0 ] || { printf '%s\n' "$stderr" >&2; return 1; }
    tar -tzf "$out/assets/example-1.0.0.tar.gz" > "$BATS_TEST_TMPDIR/list"
    grep -q -x 'example-1.0.0/kept/' "$BATS_TEST_TMPDIR/list"
    grep -q -x 'example-1.0.0/kept/file.txt' "$BATS_TEST_TMPDIR/list"
    grep -q -x 'example-1.0.0/example-release.json' "$BATS_TEST_TMPDIR/list"
    run grep '^example-1.0.0/docs/' "$BATS_TEST_TMPDIR/list"
    [ "$status" -eq 1 ]
}

@test "release-build runs ci/release-build and ci/release-check, and holds the hook's SHA256SUMS to its assets" {
    release_repo zip
    mkdir -p "$REPO/ci"
    printf '%s\n' '#!/bin/bash' 'set -eu' 'while (( $# )); do case $1 in --out) out=$2; shift ;; esac; shift; done' \
        'mkdir -p "$out/assets"' 'git archive --format=zip --prefix=example-1.0.0/ HEAD > "$out/assets/example-1.0.0.zip"' \
        '(cd "$out/assets" && sha256sum example-1.0.0.zip > SHA256SUMS && echo "0  other.zip" >> SHA256SUMS)' \
        > "$REPO/ci/release-build"
    printf '#!/bin/sh\necho "$*" > "%s/check-args"\n' "$BATS_TEST_TMPDIR" > "$REPO/ci/release-check"
    chmod +x "$REPO/ci/release-build" "$REPO/ci/release-check"
    tool release-prepare 1.0.0
    commit_all "chore: release 1.0.0"
    GITHUB_REF=refs/heads/main tool release-build --out "$BATS_TEST_TMPDIR/out"
    [ "$status" -eq 1 ]
    [[ $stderr == *"SHA256SUMS must list exactly the assets"* ]]
    sed -i '/other.zip/d' "$REPO/ci/release-build"
    GITHUB_REF=refs/heads/main tool release-build --out "$BATS_TEST_TMPDIR/out2"
    [ "$status" -eq 0 ] || { printf '%s\n' "$stderr" >&2; return 1; }
    [[ $(cat "$BATS_TEST_TMPDIR/check-args") == "--archive "*"example-1.0.0.zip --version 1.0.0" ]]
}

# A ci/release-build in $REPO that packs a tar archive whose VERSION holds STUB_VERSION, or the
# version it is given with a newline; STUB_VERSION=- leaves VERSION out. A ci/release-check
# notes that it ran.
version_hook() {
    mkdir -p "$REPO/ci"
    cat > "$REPO/ci/release-build" << 'EOF'
#!/bin/bash
set -eu
while (( $# )); do case $1 in --out) out=$2; shift ;; --version) version=$2; shift ;; esac; shift; done
stage=$(mktemp -d)
mkdir -p "$stage/example-$version" "$out/assets"
text=${STUB_VERSION-$version$'\n'}
[[ $text == - ]] || printf '%s' "$text" > "$stage/example-$version/VERSION"
printf 'x\n' > "$stage/example-$version/README"
tar --mtime=@0 --owner=0 --group=0 --numeric-owner -cf - -C "$stage" "example-$version" |
    gzip -n > "$out/assets/example-$version.tar.gz"
rm -rf "$stage"
EOF
    printf '#!/bin/sh\ntouch "%s/checked"\n' "$BATS_TEST_TMPDIR" > "$REPO/ci/release-check"
    chmod +x "$REPO/ci/release-build" "$REPO/ci/release-check"
}

@test "release-build requires VERSION in the archive of ci/release-build to name the version" {
    release_repo tar
    version_hook
    commit_all "build: a release build of its own"
    # The dry run of a pull request builds the -dev version, and catches a wrong VERSION there.
    tool release-build --dry-run --out "$BATS_TEST_TMPDIR/dry"
    [ "$status" -eq 0 ] || { printf '%s\n' "$stderr" >&2; return 1; }
    STUB_VERSION=$'1.0.0\n' tool release-build --dry-run --out "$BATS_TEST_TMPDIR/dry2"
    [ "$status" -eq 1 ]
    [[ $stderr == *"VERSION in the archive says 1.0.0, not 1.0.0-dev"* ]]
    tool release-prepare 1.0.0
    commit_all "chore: release 1.0.0"
    rm -f "$BATS_TEST_TMPDIR/checked"
    STUB_VERSION=- GITHUB_REF=refs/heads/main tool release-build --out "$BATS_TEST_TMPDIR/out1"
    [ "$status" -eq 1 ]
    [[ $stderr == *"the archive holds no example-1.0.0/VERSION"* ]]
    # The check comes before ci/release-check.
    [ ! -e "$BATS_TEST_TMPDIR/checked" ]
    STUB_VERSION=$'1.0.1\n' GITHUB_REF=refs/heads/main tool release-build --out "$BATS_TEST_TMPDIR/out2"
    [ "$status" -eq 1 ]
    [[ $stderr == *"VERSION in the archive says 1.0.1, not 1.0.0"* ]]
    STUB_VERSION=$'1.0.0\n1.0.0\n' GITHUB_REF=refs/heads/main tool release-build --out "$BATS_TEST_TMPDIR/out3"
    [ "$status" -eq 1 ]
    [[ $stderr == *"VERSION in the archive holds more than one line"* ]]
    STUB_VERSION="1.0.0 %0A$(printf 'x%.0s' {1..60})" GITHUB_REF=refs/heads/main \
        tool release-build --out "$BATS_TEST_TMPDIR/out4"
    [ "$status" -eq 1 ]
    [[ $stderr == *"VERSION in the archive says 1.0.0??0A$(printf 'x%.0s' {1..31}), not 1.0.0"* ]]
    STUB_VERSION=$'1.0.0\r\n' GITHUB_REF=refs/heads/main tool release-build --out "$BATS_TEST_TMPDIR/out5"
    [ "$status" -eq 0 ] || { printf '%s\n' "$stderr" >&2; return 1; }
    [ -e "$BATS_TEST_TMPDIR/checked" ]
}

@test "release-build requires VERSION in the generic archive to name the version" {
    release_repo tar
    tool release-prepare 1.0.0
    printf '1.0.0\n\n' > "$REPO/VERSION"
    commit_all "chore: release 1.0.0"
    GITHUB_REF=refs/heads/main tool release-build --out "$BATS_TEST_TMPDIR/out1"
    [ "$status" -eq 1 ]
    [[ $stderr == *"VERSION in the archive holds more than one line"* ]]
    printf '1.0.0\n' > "$REPO/VERSION"
    printf 'VERSION export-ignore\n' > "$REPO/.gitattributes"
    commit_all "chore: leave VERSION out of the archive"
    GITHUB_REF=refs/heads/main tool release-build --out "$BATS_TEST_TMPDIR/out2"
    [ "$status" -eq 1 ]
    [[ $stderr == *"the archive holds no example-1.0.0/VERSION"* ]]
}

# Release 1.0.0 at $REPO, of the kind $1 (zip or tar), with a long file so that two deflate
# levels pack it differently, and the further files that follow. Its release build's assets stand
# in for the draft: DRAFT is their folder and ARCHIVE the archive's name.
compare_repo() {
    local file
    release_repo "$1" 'RELEASE_ASSETS=example-release.json'
    for file in "${@:2}"; do printf 'one\n' > "$REPO/$file"; done
    printf 'one\n' > "$REPO/a.txt"
    printf 'bee\n' > "$REPO/b.txt"
    seq 1 4000 > "$REPO/long.txt"
    commit_all "feat: files to pack"
    tool release-prepare 1.0.0
    commit_all "chore: release 1.0.0"
    GITHUB_REF=refs/heads/main tool release-build --out "$BATS_TEST_TMPDIR/build"
    [ "$status" -eq 0 ] || { printf '%s\n' "$stderr" >&2; return 1; }
    DRAFT=$BATS_TEST_TMPDIR/build/assets
    ARCHIVE=example-1.0.0.tar.gz
    [[ $1 != zip ]] || ARCHIVE=example-1.0.0.zip
}

# Write the hash of the draft's archive into the draft's SHA256SUMS.
resum() {
    local sum
    sum=$(sha256sum "$DRAFT/$ARCHIVE" | cut -c 1-64)
    sed -i "s/^[0-9a-f]\{64\}  $ARCHIVE\$/$sum  $ARCHIVE/" "$DRAFT/SHA256SUMS"
}

# Pack the commit $1 as the draft's archive, with the draft's manifest and the git archive
# options that follow, as the generic build does; then resum.
repack() {
    local rev=$1 format=tar.gz
    shift
    [[ $ARCHIVE != *.zip ]] || format=zip
    TZ=UTC git -C "$REPO" archive "$@" --format="$format" --prefix=example-1.0.0/ \
        --add-file="$DRAFT/example-release.json" "$rev" > "$DRAFT/$ARCHIVE"
    resum
}

# Commit the work tree as a side commit at the release commit's date, or at DATE when set, print
# its id and reset $REPO to the release commit.
side_commit() {
    local head date
    head=$(git -C "$REPO" rev-parse HEAD)
    date=${DATE:-$(git -C "$REPO" log -1 --format='%ct +0000' HEAD)}
    GIT_AUTHOR_DATE=$date GIT_COMMITTER_DATE=$date commit_all "test: a side commit" > /dev/null
    git -C "$REPO" rev-parse HEAD
    git -C "$REPO" reset -q --hard "$head"
}

@test "release-build --compare passes its own build, and a tar.gz gzipped at another level as only the compression" {
    local repacked=$BATS_TEST_TMPDIR/repacked
    compare_repo tar
    tool release-build --compare "$DRAFT"
    [ "$status" -eq 0 ] || { printf '%s\n' "$stderr" >&2; return 1; }
    [[ $stderr == *"the draft and the build are equal, byte for byte"* ]]
    gzip -dc "$DRAFT/$ARCHIVE" | gzip -1 -n > "$repacked"
    run cmp -s "$repacked" "$DRAFT/$ARCHIVE"
    [ "$status" -eq 1 ]
    mv "$repacked" "$DRAFT/$ARCHIVE"
    tool release-build --compare "$DRAFT"
    [ "$status" -eq 1 ]
    [[ $stderr == *"SHA256SUMS does not match the assets"* ]]
    resum
    tool release-build --compare "$DRAFT"
    [ "$status" -eq 0 ] || { printf '%s\n' "$stderr" >&2; return 1; }
    [[ $stderr == *"the files are equal; only the compression differs"* ]]
}

@test "release-build --compare passes a zip deflated at another level as only the compression" {
    compare_repo zip
    cp "$DRAFT/$ARCHIVE" "$BATS_TEST_TMPDIR/built.zip"
    repack HEAD -1
    run cmp -s "$BATS_TEST_TMPDIR/built.zip" "$DRAFT/$ARCHIVE"
    [ "$status" -eq 1 ]
    tool release-build --compare "$DRAFT"
    [ "$status" -eq 0 ] || { printf '%s\n' "$stderr" >&2; return 1; }
    [[ $stderr == *"the files are equal; only the compression differs"* ]]
}

@test "release-build --compare fails when it cannot read an archive's entries" {
    local bin=$BATS_TEST_TMPDIR/bin real
    compare_repo zip
    repack HEAD -1
    # An unzip whose verbose listing has no entry headers, as another build of it might print.
    real=$(command -v unzip)
    mkdir -p "$bin"
    printf '%s\n' '#!/bin/bash' 'if [[ $1 == -Z && $2 == -v ]]; then' \
        "    '$real' \"\$@\" | grep -v '^Central directory entry #'" '    exit "${PIPESTATUS[0]}"' 'fi' \
        "exec '$real' \"\$@\"" > "$bin/unzip"
    chmod +x "$bin/unzip"
    PATH=$bin:$PATH tool release-build --compare "$DRAFT"
    [ "$status" -eq 1 ]
    [[ $stderr == *"cannot read the entries of the build's example-1.0.0.zip"* ]]
}

@test "release-build --compare names the zip entry that differs, is added, is missing, or has another mode or time" {
    local rev
    compare_repo zip
    printf 'two\n' > "$REPO/a.txt"
    rev=$(side_commit)
    repack "$rev"
    tool release-build --compare "$DRAFT"
    [ "$status" -eq 1 ]
    [[ $stderr == *"the entry example-1.0.0/a.txt differs"* ]]
    printf 'sea\n' > "$REPO/c.txt"
    rev=$(side_commit)
    repack "$rev"
    tool release-build --compare "$DRAFT"
    [ "$status" -eq 1 ]
    [[ $stderr == *"the draft has the entry example-1.0.0/c.txt, which the build has not"* ]]
    git -C "$REPO" rm -q b.txt
    rev=$(side_commit)
    repack "$rev"
    tool release-build --compare "$DRAFT"
    [ "$status" -eq 1 ]
    [[ $stderr == *"the draft lacks the entry example-1.0.0/b.txt"* ]]
    chmod +x "$REPO/a.txt"
    rev=$(side_commit)
    repack "$rev"
    tool release-build --compare "$DRAFT"
    [ "$status" -eq 1 ]
    [[ $stderr == *"the entry example-1.0.0/a.txt differs"* ]]
    rev=$(DATE="$(( $(git -C "$REPO" log -1 --format=%ct HEAD) + 120 )) +0000" side_commit)
    repack "$rev"
    tool release-build --compare "$DRAFT"
    [ "$status" -eq 1 ]
    [[ $stderr == *"the entry example-1.0.0/ differs"* ]]
    # Every entry the same; only the commit in the zip comment differs.
    rev=$(side_commit)
    repack "$rev"
    tool release-build --compare "$DRAFT"
    [ "$status" -eq 1 ]
    [[ $stderr == *"the zip comments differ"* ]]
}

# Run extract of lib.bash on the archive $1 and the member $2, through bats `run`, with stdout
# into the file $BATS_TEST_TMPDIR/member and stderr apart.
extract_run() {
    run --separate-stderr bash -c '. "$1/.github/standard/bin/lib.bash" && extract "$2" "$3" > "$4"' \
        extract "$REPO_ROOT" "$1" "$2" "$BATS_TEST_TMPDIR/member"
}

# Write the byte $2 (0 to 255) at the offset $3 of the file $1.
poke() {
    printf '%b' "$(printf '\\0%03o' "$2")" | dd of="$1" bs=1 seek="$3" conv=notrunc status=none
}

# Print the offset where the data of the first member of the zip $1 begins: after its local
# header of 30 bytes, its name and its extra field, whose lengths the header gives.
first_data() {
    local name extra
    name=$(od -An -v -tu2 -j 26 -N 2 "$1" | tr -d ' ')
    extra=$(od -An -v -tu2 -j 28 -N 2 "$1" | tr -d ' ')
    printf '%s\n' $((30 + name + extra))
}

# A repository at $REPO whose commit holds what a zip reader must get right: a file git deflates,
# a small one it stores, an empty one, every byte value, a name with spaces and UTF-8, and an
# executable. FILES lists their paths. commit-tree writes the commit, which runs no hook.
zip_repo() {
    local commit
    make_repo
    mkdir -p "$REPO/sub dir"
    seq 1 40000 > "$REPO/long.txt"
    printf '1.0.0\n' > "$REPO/VERSION"
    : > "$REPO/empty"
    printf '%b' "$(printf '\\0%03o' {0..255})" > "$REPO/bytes.bin"
    printf 'café\n' > "$REPO/sub dir/naïve file.txt"
    printf '#!/bin/sh\n' > "$REPO/run.sh"
    git -C "$REPO" add -A
    git -C "$REPO" update-index --chmod=+x run.sh
    commit=$(git -C "$REPO" commit-tree -p HEAD -m "test: files to pack" "$(git -C "$REPO" write-tree)")
    git -C "$REPO" update-ref HEAD "$commit"
    FILES=(long.txt VERSION empty bytes.bin 'sub dir/naïve file.txt' run.sh)
}

# The zip tests run in the Windows job too, where Git Bash has no unzip and extract reads a zip
# with Windows' own tar.exe; both must give the same bytes and the same answers.
@test "zip: extract prints each file of a git archive zip byte for byte, deflated or stored" {
    local level zip file
    zip_repo
    [ "$(wc -c < "$REPO/bytes.bin")" -eq 256 ]
    for level in -6 -0; do
        zip=$BATS_TEST_TMPDIR/example$level.zip
        git -C "$REPO" archive --format=zip "$level" --prefix=example-1.0.0/ HEAD > "$zip"
        for file in "${FILES[@]}"; do
            extract_run "$zip" "example-1.0.0/$file"
            [ "$status" -eq 0 ] || { printf 'level %s: %s: %s\n' "$level" "$file" "$stderr" >&2; return 1; }
            git -C "$REPO" cat-file blob "HEAD:$file" > "$BATS_TEST_TMPDIR/want"
            cmp "$BATS_TEST_TMPDIR/member" "$BATS_TEST_TMPDIR/want" ||
                { printf 'level %s: %s differs\n' "$level" "$file" >&2; return 1; }
        done
        # VERSION as it is: no CR added on Windows.
        extract_run "$zip" example-1.0.0/VERSION
        [ "$(od -An -tx1 "$BATS_TEST_TMPDIR/member" | tr -d ' ')" = 312e302e300a ]
    done
}

@test "zip: extract exits 1 without a word for a missing member, and 2 with the reason for an archive it cannot read" {
    local zip=$BATS_TEST_TMPDIR/example.zip tgz=$BATS_TEST_TMPDIR/example.tar.gz archive
    zip_repo
    git -C "$REPO" archive --format=zip --prefix=example-1.0.0/ HEAD > "$zip"
    git -C "$REPO" archive --format=tar.gz --prefix=example-1.0.0/ HEAD > "$tgz"
    for archive in "$zip" "$tgz"; do
        extract_run "$archive" example-1.0.0/none.txt
        [ "$status" -eq 1 ] || { printf '%s: %s\n' "$status" "$stderr" >&2; return 1; }
        [ ! -s "$BATS_TEST_TMPDIR/member" ] && [ -z "$stderr" ]
        extract_run "$archive" example-1.0.0/VERSION
        [ "$status" -eq 0 ] && [ "$(cat "$BATS_TEST_TMPDIR/member")" = 1.0.0 ]
    done
    head -c 100 "$zip" > "$BATS_TEST_TMPDIR/short.zip"
    extract_run "$BATS_TEST_TMPDIR/short.zip" example-1.0.0/VERSION
    [ "$status" -eq 2 ]
    [[ $stderr == *"cannot read short.zip: "* ]] || { printf '%s\n' "$stderr" >&2; return 1; }
    printf 'not an archive\n' > "$BATS_TEST_TMPDIR/text.zip"
    extract_run "$BATS_TEST_TMPDIR/text.zip" example-1.0.0/VERSION
    [ "$status" -eq 2 ]
    [[ $stderr == *"cannot read text.zip: "* ]]
    head -c 100 "$tgz" > "$BATS_TEST_TMPDIR/short.tar.gz"
    extract_run "$BATS_TEST_TMPDIR/short.tar.gz" example-1.0.0/VERSION
    [ "$status" -eq 2 ]
    [[ $stderr == *"cannot read short.tar.gz: "* ]] || { printf '%s\n' "$stderr" >&2; return 1; }
}

# A changed byte in a stored file only its CRC-32 shows; in a deflated one the data may break
# first. Both must fail, even where the reader prints the file and only warns.
@test "zip: extract fails on a file whose bytes do not match its CRC-32, stored or deflated" {
    local level zip at
    zip_repo
    for level in -0 -6; do
        zip=$BATS_TEST_TMPDIR/broken$level.zip
        git -C "$REPO" archive --format=zip "$level" HEAD long.txt > "$zip"
        at=$(first_data "$zip")
        poke "$zip" 0 $((at + 100))
        extract_run "$zip" long.txt
        [ "$status" -eq 2 ] || { printf 'level %s: %s: %s\n' "$level" "$status" "$stderr" >&2; return 1; }
        [[ $stderr == *"cannot read broken$level.zip: "* ]] || { printf '%s\n' "$stderr" >&2; return 1; }
    done
}

@test "zip: extract says which tool it lacks when it has no zip reader" {
    local zip=$BATS_TEST_TMPDIR/example.zip bin=$BATS_TEST_TMPDIR/bin
    zip_repo
    git -C "$REPO" archive --format=zip --prefix=example-1.0.0/ HEAD > "$zip"
    # A PATH with uname only, and no SYSTEMROOT: neither unzip nor Windows' tar.exe is found.
    mkdir -p "$bin"
    ln -s "$(command -v uname)" "$bin/uname"
    run --separate-stderr env PATH="$bin" SYSTEMROOT= SystemRoot= "$BASH" -c \
        '. "$1/.github/standard/bin/lib.bash" && extract "$2" example-1.0.0/VERSION' extract "$REPO_ROOT" "$zip"
    [ "$status" -eq 2 ]
    [[ $stderr == *"cannot read example.zip: this host has neither unzip nor Windows' tar.exe" ]] ||
        { printf '%s\n' "$stderr" >&2; return 1; }
    [[ $stderr != *"not found"* ]]
}

@test "zip: release-build builds and checks a zip release, and says when it cannot read it" {
    compare_repo zip
    tool release-build --dry-run --out "$BATS_TEST_TMPDIR/dry"
    [ "$status" -eq 0 ] || { printf '%s\n' "$stderr" >&2; return 1; }
    # A build that writes no zip at all: the archive cannot be read, which is not a missing file.
    mkdir -p "$REPO/ci"
    printf '%s\n' '#!/bin/bash' 'set -eu' \
        'while (( $# )); do case $1 in --out) out=$2; shift ;; --version) version=$2; shift ;; esac; shift; done' \
        'mkdir -p "$out/assets"' 'printf "not a zip\n" > "$out/assets/example-$version.zip"' > "$REPO/ci/release-build"
    chmod +x "$REPO/ci/release-build"
    commit_all "build: a release build of its own"
    tool release-build --dry-run --out "$BATS_TEST_TMPDIR/dry2"
    [ "$status" -eq 1 ]
    [[ $stderr == *"cannot read example-"*".zip: "* ]] || { printf '%s\n' "$stderr" >&2; return 1; }
    [[ $stderr != *"holds no"* ]]
}

# Git for Windows dropped unzip in 2026, and the release dry run on Windows broke without a word.
# This test fails in the Windows job first when Git Bash loses a program the release tools run.
@test "zip: the programs the release tools run are on PATH, and extract has a zip reader" {
    local program missing=()
    for program in git tar gzip env head tail awk sed grep cmp sha256sum wc tr cut sort mktemp find cp \
        mkdir rm readlink uname; do
        command -v "$program" > /dev/null || missing+=("$program")
    done
    [ ${#missing[@]} -eq 0 ] || { printf 'not on PATH: %s\n' "${missing[*]}" >&2; return 1; }
    run --separate-stderr bash -c '. "$1/.github/standard/bin/lib.bash" && zip_reader' reader "$REPO_ROOT"
    [ "$status" -eq 0 ] || { printf 'no zip reader: %s\n' "$stderr" >&2; return 1; }
}

# release-build --compare reads a zip with unzip only; Git Bash has none since 2026.
@test "release-build --compare stops with a clear message where unzip is missing" {
    local bin=$BATS_TEST_TMPDIR/bin dir file
    local -a dirs
    compare_repo zip
    # A PATH with every program but unzip and zipinfo.
    mkdir -p "$bin"
    IFS=: read -r -a dirs <<< "$PATH"
    for dir in "${dirs[@]}"; do
        for file in "$dir"/*; do
            [[ -x $file && ! -d $file && ! -e $bin/${file##*/} ]] || continue
            [[ ${file##*/} != unzip && ${file##*/} != zipinfo ]] || continue
            ln -s "$file" "$bin/${file##*/}"
        done
    done
    PATH=$bin tool release-build --compare "$DRAFT"
    [ "$status" -eq 1 ]
    [[ $stderr == *"comparing a zip needs unzip, which this host lacks; compare on Linux"* ]] ||
        { printf '%s\n' "$stderr" >&2; return 1; }
}

@test "release-build --compare names the tar entry that differs in its contents, mode or place" {
    local rev x=$BATS_TEST_TMPDIR/x
    compare_repo tar 'café.txt'
    # The same size, so only the contents tell.
    printf 'two\n' > "$REPO/a.txt"
    rev=$(side_commit)
    repack "$rev"
    tool release-build --compare "$DRAFT"
    [ "$status" -eq 1 ]
    [[ $stderr == *"the entry example-1.0.0/a.txt differs in its contents"* ]]
    # Under the C locale tar escapes this name in its listings; the entry is still named.
    printf 'two\n' > "$REPO/café.txt"
    rev=$(side_commit)
    repack "$rev"
    LC_ALL=C tool release-build --compare "$DRAFT"
    [ "$status" -eq 1 ]
    [[ $stderr == *"the entry example-1.0.0/café.txt differs in its contents"* ]]
    chmod +x "$REPO/b.txt"
    rev=$(side_commit)
    repack "$rev"
    tool release-build --compare "$DRAFT"
    [ "$status" -eq 1 ]
    [[ $stderr == *"the entry example-1.0.0/b.txt differs"* ]]
    # Every entry the same; only the commit in the pax header differs.
    rev=$(side_commit)
    repack "$rev"
    tool release-build --compare "$DRAFT"
    [ "$status" -eq 1 ]
    [[ $stderr == *"the tar streams differ outside their entries"* ]]
    # a.txt and b.txt swapped, packed by tar from the build's own files.
    repack HEAD
    mkdir "$x"
    tar -xzf "$DRAFT/$ARCHIVE" -C "$x"
    tar -tzf "$DRAFT/$ARCHIVE" |
        awk '$0 == "example-1.0.0/a.txt" { held = $0; next } { print } $0 == "example-1.0.0/b.txt" { print held }' \
        > "$BATS_TEST_TMPDIR/list"
    tar --no-recursion -C "$x" -cf - -T "$BATS_TEST_TMPDIR/list" | gzip -n > "$DRAFT/$ARCHIVE"
    resum
    tool release-build --compare "$DRAFT"
    [ "$status" -eq 1 ]
    [[ $stderr == *"the draft has the entry example-1.0.0/b.txt where the build has example-1.0.0/a.txt"* ]]
}

@test "release-build --compare holds the other assets and SHA256SUMS to the build, and needs every asset" {
    compare_repo tar
    cp -R "$DRAFT" "$BATS_TEST_TMPDIR/saved"
    printf ' ' >> "$DRAFT/example-release.json"
    tool release-build --compare "$DRAFT"
    [ "$status" -eq 1 ]
    [[ $stderr == *"the asset example-release.json differs from the build's"* ]]
    cp "$BATS_TEST_TMPDIR/saved/example-release.json" "$DRAFT/"
    printf '\n' >> "$DRAFT/SHA256SUMS"
    tool release-build --compare "$DRAFT"
    [ "$status" -eq 1 ]
    [[ $stderr == *"SHA256SUMS differs from the build's"* ]]
    cp "$BATS_TEST_TMPDIR/saved/SHA256SUMS" "$DRAFT/"
    rm "$DRAFT/$ARCHIVE"
    tool release-build --compare "$DRAFT"
    [ "$status" -eq 1 ]
    [[ $stderr == *"the draft has no example-1.0.0.tar.gz"* ]]
    cp "$BATS_TEST_TMPDIR/saved/$ARCHIVE" "$DRAFT/"
    printf 'x\n' > "$DRAFT/other.txt"
    tool release-build --compare "$DRAFT"
    [ "$status" -eq 1 ]
    [[ $stderr == *"the draft has other.txt, which the build has not"* ]]
}

# Pass when the folder $1 holds exactly what a normal build of the release commit wrote: the
# assets that compare_repo built, and notes.md.
kept_build() {
    [ "$(ls -A "$1")" = "$(printf 'assets\nnotes.md')" ]
    diff -r "$BATS_TEST_TMPDIR/normal" "$1/assets"
    cmp "$BATS_TEST_TMPDIR/build/notes.md" "$1/notes.md"
}

@test "release-build --compare --out keeps the build when the draft differs, and still names the entry" {
    local rev keep=$BATS_TEST_TMPDIR/keep
    compare_repo zip
    cp -R "$DRAFT" "$BATS_TEST_TMPDIR/normal"
    printf 'two\n' > "$REPO/a.txt"
    rev=$(side_commit)
    repack "$rev"
    tool release-build --compare "$DRAFT" --out "$keep"
    [ "$status" -eq 1 ]
    [[ ${stderr##*$'\n'} == *"the entry example-1.0.0/a.txt differs"* ]]
    kept_build "$keep"
}

@test "release-build --compare --out keeps the build when the draft passes, in an empty folder or a new one" {
    compare_repo tar
    cp -R "$DRAFT" "$BATS_TEST_TMPDIR/normal"
    # Relative to the repository, where the tool runs.
    tool release-build --compare "$DRAFT" --out ../keep
    [ "$status" -eq 0 ] || { printf '%s\n' "$stderr" >&2; return 1; }
    [[ ${stderr##*$'\n'} == *"the draft and the build are equal, byte for byte"* ]]
    kept_build "$BATS_TEST_TMPDIR/keep"
    mkdir "$BATS_TEST_TMPDIR/empty"
    tool release-build --compare "$DRAFT" --out "$BATS_TEST_TMPDIR/empty"
    [ "$status" -eq 0 ] || { printf '%s\n' "$stderr" >&2; return 1; }
    kept_build "$BATS_TEST_TMPDIR/empty"
}

@test "release-build --compare --out refuses a folder that is not empty or lies in the draft folder, before any build" {
    local keep=$BATS_TEST_TMPDIR/keep link=$BATS_TEST_TMPDIR/link draft_files out
    compare_repo tar
    draft_files=$(ls -A "$DRAFT")
    mkdir "$keep"
    printf 'x\n' > "$keep/x"
    tool release-build --compare "$DRAFT" --out "$keep"
    [ "$status" -eq 1 ]
    [[ $stderr == *"the output folder $keep is not empty"* ]]
    [ ! -e "$keep/assets" ]
    ln -s "$DRAFT" "$link"
    # The draft folder itself, a folder in it, the same written another way, and a path through
    # a symlink, as the output folder or as the draft folder.
    for out in "$DRAFT" "$DRAFT/keep" "$DRAFT/keep/" "$DRAFT/a/b" ../build/assets/keep \
        "$DRAFT/../assets/keep" "$link" "$link/keep"; do
        tool release-build --compare "$DRAFT" --out "$out"
        [ "$status" -eq 1 ]
        [[ $stderr == *"lies in the draft folder"* ]] || { printf '%s: %s\n' "$out" "$stderr" >&2; return 1; }
    done
    tool release-build --compare "$link" --out "$DRAFT/keep"
    [ "$status" -eq 1 ]
    [[ $stderr == *"lies in the draft folder"* ]]
    [ "$(ls -A "$DRAFT")" = "$draft_files" ]
}

@test "release-build --compare is usage with --dry-run or --image, and needs a release and a folder" {
    compare_repo tar
    tool release-build --compare "$DRAFT" --out
    [ "$status" -eq 64 ]
    tool release-build --compare "$DRAFT" --dry-run
    [ "$status" -eq 64 ]
    tool release-build --compare "$DRAFT" --image --digest "sha256:$(printf '4%.0s' {1..64})"
    [ "$status" -eq 64 ]
    tool release-build --compare
    [ "$status" -eq 64 ]
    tool release-build --compare "$BATS_TEST_TMPDIR/none"
    [ "$status" -eq 1 ]
    [[ $stderr == *"the draft folder $BATS_TEST_TMPDIR/none does not exist"* ]]
    printf '1.0.1-dev\n' > "$REPO/VERSION"
    commit_all "chore: start 1.0.1"
    tool release-build --compare "$DRAFT"
    [ "$status" -eq 1 ]
    [[ $stderr == *"VERSION is 1.0.1-dev, which is no release"* ]]
}

@test "release-build --image writes image.json, SHA256SUMS and notes for the pushed digest" {
    local commit digest out=$BATS_TEST_TMPDIR/out
    digest=sha256:$(printf '4%.0s' {1..64})
    release_repo image 'IMAGE_PLATFORMS=linux/amd64 linux/arm64'
    tool release-prepare 1.0.0
    commit_all "chore: release 1.0.0"
    commit=$(git -C "$REPO" rev-parse HEAD)
    GITHUB_REF=refs/heads/main tool release-build --image --digest "$digest" --out "$out"
    [ "$status" -eq 0 ] || { printf '%s\n' "$stderr" >&2; return 1; }
    [ "$(cd "$out/assets" && find . -type f | LC_ALL=C sort | tr '\n' ' ')" = "./SHA256SUMS ./image.json " ]
    (cd "$out/assets" && sha256sum --check --strict --quiet SHA256SUMS)
    grep -q -x -F '  "tag": "v1.0.0",' "$out/assets/image.json"
    grep -q -x -F "  \"commit\": \"$commit\"," "$out/assets/image.json"
    grep -q -x -F "  \"image\": \"ghcr.io/$SLUG\"," "$out/assets/image.json"
    grep -q -x -F "  \"digest\": \"$digest\"," "$out/assets/image.json"
    grep -q -x -F '  "platforms": ["linux/amd64", "linux/arm64"]' "$out/assets/image.json"
    [ "$(cat "$out/notes.md")" = $'### Added\n\n- A first feature.' ]
    tool release-build --image --digest sha256:0123 --out "$BATS_TEST_TMPDIR/short"
    [ "$status" -eq 64 ]
    tool release-build --out "$BATS_TEST_TMPDIR/archive"
    [ "$status" -eq 1 ]
    [[ $stderr == *"RELEASE_KIND=image is built by image.yml"* ]]
}

# The assets of a synthetic release at $1/assets, with SHA256SUMS, and notes at $1/notes.md.
draft_files() {
    mkdir -p "$1/assets"
    printf 'archive\n' > "$1/assets/example-1.0.0.tar.gz"
    (cd "$1/assets" && sha256sum example-1.0.0.tar.gz > SHA256SUMS)
    printf '### Added\n\n- A first feature.\n' > "$1/notes.md"
}

@test "release-draft replaces the earlier drafts of the tag and drafts the tip of main" {
    local commit
    make_repo
    commit=$(git -C "$REPO" rev-parse HEAD)
    draft_files "$REPO/release-build"
    gh_reply api "repos/$SLUG/git/ref/heads/main" --jq .object.sha <<< "$commit"
    gh_reply api "repos/$SLUG/git/matching-refs/tags/v1.0.0" --jq '.[].ref' <<< refs/tags/v1.0.0-rc.1
    gh_reply api --paginate "repos/$SLUG/releases?per_page=100" --jq '.[] | [.id, .draft, .tag_name] | @tsv' \
        <<< $'11\ttrue\tv1.0.0\n12\tfalse\tv0.9.0'
    gh_reply api "repos/$SLUG/releases/11" --jq .draft <<< true
    VERSION=1.0.0 COMMIT=$commit tool release-draft --dir release-build
    [ "$status" -eq 0 ] || { printf '%s\n' "$stderr" >&2; return 1; }
    grep -q -x -F "gh api --method DELETE repos/$SLUG/releases/11" "$STUB_LOG"
    grep -q -F "gh release create v1.0.0 " "$STUB_LOG"
    grep -q -F -e "--draft --target $commit" "$STUB_LOG"
    grep -q -x -F -e '- A first feature.' "$STUB_LOG"
    [ "$(grep -c 'Container image' "$STUB_LOG")" -eq 0 ]
}

@test "release-draft gives the notes of the image kind the image reference with its digest" {
    local commit digest
    make_repo
    commit=$(git -C "$REPO" rev-parse HEAD)
    digest=sha256:$(printf '5%.0s' {1..64})
    mkdir -p "$REPO/release-build/assets"
    printf '{\n  "schema": 1,\n  "image": "ghcr.io/%s",\n  "digest": "%s",\n  "platforms": ["linux/amd64"]\n}\n' \
        "$SLUG" "$digest" > "$REPO/release-build/assets/image.json"
    (cd "$REPO/release-build/assets" && sha256sum image.json > SHA256SUMS)
    printf '### Added\n\n- A first feature.\n' > "$REPO/release-build/notes.md"
    gh_reply api "repos/$SLUG/git/ref/heads/main" --jq .object.sha <<< "$commit"
    : | gh_reply api "repos/$SLUG/git/matching-refs/tags/v1.0.0" --jq '.[].ref'
    : | gh_reply api --paginate "repos/$SLUG/releases?per_page=100" --jq '.[] | [.id, .draft, .tag_name] | @tsv'
    VERSION=1.0.0 COMMIT=$commit tool release-draft --dir release-build
    [ "$status" -eq 0 ] || { printf '%s\n' "$stderr" >&2; return 1; }
    grep -q -x -F '## Container image' "$STUB_LOG"
    grep -q -x -F "\`ghcr.io/$SLUG:1.0.0@$digest\`" "$STUB_LOG"
}

@test "release-draft refuses a moved main, a published release, an orphan tag and wrong sums" {
    local commit
    make_repo
    commit=$(git -C "$REPO" rev-parse HEAD)
    draft_files "$REPO/release-build"
    gh_reply api "repos/$SLUG/git/ref/heads/main" --jq .object.sha <<< 0123456789012345678901234567890123456789
    : | gh_reply api "repos/$SLUG/git/matching-refs/tags/v1.0.0" --jq '.[].ref'
    : | gh_reply api --paginate "repos/$SLUG/releases?per_page=100" --jq '.[] | [.id, .draft, .tag_name] | @tsv'
    VERSION=1.0.0 COMMIT=$commit tool release-draft --dir release-build
    [ "$status" -eq 1 ]
    [[ $stderr == *"main is at 0123456789012345678901234567890123456789 now"* ]]
    gh_reply api "repos/$SLUG/git/ref/heads/main" --jq .object.sha <<< "$commit"
    gh_reply api --paginate "repos/$SLUG/releases?per_page=100" --jq '.[] | [.id, .draft, .tag_name] | @tsv' \
        <<< $'13\tfalse\tv1.0.0'
    VERSION=1.0.0 COMMIT=$commit tool release-draft --dir release-build
    [ "$status" -eq 1 ]
    [[ $stderr == *"release v1.0.0 is published, and a published release never changes"* ]]
    : | gh_reply api --paginate "repos/$SLUG/releases?per_page=100" --jq '.[] | [.id, .draft, .tag_name] | @tsv'
    gh_reply api "repos/$SLUG/git/matching-refs/tags/v1.0.0" --jq '.[].ref' <<< refs/tags/v1.0.0
    VERSION=1.0.0 COMMIT=$commit tool release-draft --dir release-build
    [ "$status" -eq 1 ]
    [[ $stderr == *"tag v1.0.0 exists without a release"* ]]
    RC=1 gh_reply api "repos/$SLUG/git/matching-refs/tags/v1.0.0" --jq '.[].ref' < /dev/null
    VERSION=1.0.0 COMMIT=$commit tool release-draft --dir release-build
    [ "$status" -eq 1 ]
    [[ $stderr == *"cannot read the tags"* ]]
    VERSION=1.0 COMMIT=$commit tool release-draft --dir release-build
    [ "$status" -eq 64 ]
    printf 'other\n' > "$REPO/release-build/assets/example-1.0.0.tar.gz"
    VERSION=1.0.0 COMMIT=$commit tool release-draft --dir release-build
    [ "$status" -eq 1 ]
    grep -c 'release create' "$STUB_LOG" | grep -q -x 0
}

# image.json of a release VERSION with the image digest DIGEST, in the stub's assets of vVERSION.
image_release() {
    mkdir -p "$STUB_GH/assets-v$1"
    printf '{\n  "schema": 1,\n  "digest": "%s",\n  "version": "%s"\n}\n' "$2" "$1" > "$STUB_GH/assets-v$1/image.json"
}

@test "release-promote tags the published digest and points latest at the newest release that is no pre-release" {
    local d1 d2
    make_repo
    d1=sha256:$(printf '1%.0s' {1..64})
    d2=sha256:$(printf '2%.0s' {1..64})
    image_release 1.1.0 "$d1"
    image_release 1.2.0 "$d2"
    gh_reply api --paginate "repos/$SLUG/releases?per_page=100" --jq '.[] | select(.draft | not) | [.tag_name, .prerelease] | @tsv' \
        <<< $'v1.2.0\ttrue\nv1.1.0\tfalse'
    GITHUB_ACTOR=example-owner GH_TOKEN=synthetic-token-value tool release-promote --tag v1.2.0
    [ "$status" -eq 0 ] || { printf '%s\n' "$stderr" >&2; return 1; }
    grep -q -x -F "ghcr.io/$SLUG:1.2.0 $d2" "$STUB_DOCKER_TAGS"
    grep -q -x -F "ghcr.io/$SLUG:latest $d1" "$STUB_DOCKER_TAGS"
    grep -q -F 'docker login: a password came on stdin' "$STUB_LOG"
    [[ $(cat "$STUB_LOG") != *synthetic-token-value* ]]
}

@test "release-promote --rehearse tags the built digest rehearsal and nothing else" {
    local d3
    make_repo
    d3=sha256:$(printf '3%.0s' {1..64})
    mkdir -p "$REPO/release-build"
    printf '{\n  "schema": 1,\n  "digest": "%s",\n  "version": "0.0.0"\n}\n' "$d3" > "$REPO/release-build/image.json"
    GITHUB_ACTOR=example-owner GH_TOKEN=synthetic-token-value tool release-promote --rehearse --dir release-build
    [ "$status" -eq 0 ] || { printf '%s\n' "$stderr" >&2; return 1; }
    [ "$(cat "$STUB_DOCKER_TAGS")" = "ghcr.io/$SLUG:rehearsal $d3" ]
}

# A published release v1.0.0 of the tar kind in the stub: its archive with the release manifest
# of the commit $1 and a VERSION file that holds $2 (default 1.0.0 and a newline; - for no
# VERSION), SHA256SUMS, and the API's view of it. ARCHIVE=zip makes it the zip kind's archive,
# built by git archive, so the test needs no zip tool.
published_tar() {
    local dir=$BATS_TEST_TMPDIR/pkg asset
    rm -rf "$dir" "$STUB_GH/assets-v1.0.0"
    mkdir -p "$dir/example-1.0.0" "$STUB_GH/assets-v1.0.0"
    printf '{\n  "schema": 1,\n  "name": "example",\n  "version": "1.0.0",\n  "tag": "v1.0.0",\n  "commit": "%s"\n}\n' \
        "$1" > "$dir/example-1.0.0/example-release.json"
    [[ ${2-} == - ]] || printf '%s' "${2-$'1.0.0\n'}" > "$dir/example-1.0.0/VERSION"
    if [[ ${ARCHIVE:-tar} == zip ]]; then
        asset=example-1.0.0.zip
        git init -q "$dir/example-1.0.0"
        git -C "$dir/example-1.0.0" add -A
        git -C "$dir/example-1.0.0" archive --format=zip --prefix=example-1.0.0/ \
            "$(git -C "$dir/example-1.0.0" write-tree)" > "$STUB_GH/assets-v1.0.0/$asset"
    else
        asset=example-1.0.0.tar.gz
        tar -czf "$STUB_GH/assets-v1.0.0/$asset" -C "$dir" example-1.0.0
    fi
    (cd "$STUB_GH/assets-v1.0.0" && sha256sum "$asset" > SHA256SUMS)
    gh_reply api "repos/$SLUG/releases/tags/v1.0.0" --jq '[.draft, .immutable, .author.login] | @tsv' \
        <<< $'false\ttrue\tgithub-actions[bot]'
    gh_reply api "repos/$SLUG/commits/v1.0.0" --jq .sha <<< "$1"
}

@test "release-verify checks a published private release without changing anything" {
    local commit
    release_repo tar
    commit=$(git -C "$REPO" rev-parse HEAD)
    published_tar "$commit"
    STUB_GH_READONLY=1 tool release-verify --tag v1.0.0
    [ "$status" -eq 0 ] || { printf '%s\n' "$stderr" >&2; return 1; }
    grep -q -F 'gh release verify v1.0.0' "$STUB_LOG"
    grep -q -F 'gh release verify-asset v1.0.0 ' "$STUB_LOG"
    [ "$(grep -c 'attestation' "$STUB_LOG")" -eq 0 ]
    STUB_GH_READONLY=1 tool release-verify --tag v1.0.0 --public
    [ "$status" -eq 0 ] || { printf '%s\n' "$stderr" >&2; return 1; }
    grep -q -F -e "gh attestation verify" "$STUB_LOG"
    grep -q -F -e "--signer-workflow $SLUG/.github/workflows/release.yml --source-ref refs/heads/main --source-digest $commit --deny-self-hosted-runners" "$STUB_LOG"
}

@test "release-verify refuses a draft, a mutable release, another author, a wrong commit and wrong sums" {
    local commit
    release_repo tar
    commit=$(git -C "$REPO" rev-parse HEAD)
    published_tar "$commit"
    gh_reply api "repos/$SLUG/releases/tags/v1.0.0" --jq '[.draft, .immutable, .author.login] | @tsv' \
        <<< $'false\tfalse\tsomeone'
    tool release-verify --tag v1.0.0
    [ "$status" -eq 1 ]
    [[ $stderr == *"v1.0.0 is not immutable"* ]]
    [[ $stderr == *"v1.0.0 was drafted by someone, not github-actions[bot]"* ]]
    published_tar 0123456789012345678901234567890123456789
    gh_reply api "repos/$SLUG/commits/v1.0.0" --jq .sha <<< "$commit"
    tool release-verify --tag v1.0.0
    [ "$status" -eq 1 ]
    [[ $stderr == *"example-release.json names commit 0123456789012345678901234567890123456789, not the tag's $commit"* ]]
    published_tar "$commit"
    printf 'other\n' >> "$STUB_GH/assets-v1.0.0/example-1.0.0.tar.gz"
    tool release-verify --tag v1.0.0
    [ "$status" -eq 1 ]
    [[ $stderr == *"SHA256SUMS does not match the assets"* ]]
}

@test "release-verify requires the archive's VERSION to name the tag's version" {
    local commit
    release_repo tar
    commit=$(git -C "$REPO" rev-parse HEAD)
    published_tar "$commit" $'1.0.1\n'
    tool release-verify --tag v1.0.0
    [ "$status" -eq 1 ]
    [[ $stderr == *"VERSION in the archive says 1.0.1, not 1.0.0"* ]]
    [[ $stderr == *"v1.0.0 failed 1 check(s)"* ]]
    published_tar "$commit" -
    tool release-verify --tag v1.0.0
    [ "$status" -eq 1 ]
    [[ $stderr == *"the archive holds no example-1.0.0/VERSION"* ]]
    published_tar "$commit" ''
    tool release-verify --tag v1.0.0
    [ "$status" -eq 1 ]
    [[ $stderr == *"VERSION in the archive says nothing, not 1.0.0"* ]]
    published_tar "$commit" $'1.0.0\n1.0.0\n'
    tool release-verify --tag v1.0.0
    [ "$status" -eq 1 ]
    [[ $stderr == *"VERSION in the archive holds more than one line"* ]]
    published_tar "$commit" $'1.0.0\n\n'
    tool release-verify --tag v1.0.0
    [ "$status" -eq 1 ]
    [[ $stderr == *"VERSION in the archive holds more than one line"* ]]
    # The text in the message is cut short and keeps only plain characters.
    published_tar "$commit" "1.0.0 %0A$(printf 'x%.0s' {1..60})"
    tool release-verify --tag v1.0.0
    [ "$status" -eq 1 ]
    [[ $stderr == *"VERSION in the archive says 1.0.0??0A$(printf 'x%.0s' {1..31}), not 1.0.0"* ]]
    # A CR at the end, as a checkout on Windows may leave it, and no newline at all both pass.
    published_tar "$commit" $'1.0.0\r\n'
    tool release-verify --tag v1.0.0
    [ "$status" -eq 0 ] || { printf '%s\n' "$stderr" >&2; return 1; }
    published_tar "$commit" 1.0.0
    tool release-verify --tag v1.0.0
    [ "$status" -eq 0 ] || { printf '%s\n' "$stderr" >&2; return 1; }
}

@test "release-verify reads VERSION in a zip archive too" {
    local commit
    release_repo zip
    commit=$(git -C "$REPO" rev-parse HEAD)
    ARCHIVE=zip published_tar "$commit"
    tool release-verify --tag v1.0.0
    [ "$status" -eq 0 ] || { printf '%s\n' "$stderr" >&2; return 1; }
    ARCHIVE=zip published_tar "$commit" $'1.0.1\n'
    tool release-verify --tag v1.0.0
    [ "$status" -eq 1 ]
    [[ $stderr == *"VERSION in the archive says 1.0.1, not 1.0.0"* ]]
    ARCHIVE=zip published_tar "$commit" -
    tool release-verify --tag v1.0.0
    [ "$status" -eq 1 ]
    [[ $stderr == *"the archive holds no example-1.0.0/VERSION"* ]]
    printf 'not a zip\n' > "$STUB_GH/assets-v1.0.0/example-1.0.0.zip"
    (cd "$STUB_GH/assets-v1.0.0" && sha256sum example-1.0.0.zip > SHA256SUMS)
    tool release-verify --tag v1.0.0
    [ "$status" -eq 1 ]
    [[ $stderr == *"cannot read example-1.0.0.zip: "* ]] || { printf '%s\n' "$stderr" >&2; return 1; }
    [[ $stderr != *"holds no"* ]]
}
