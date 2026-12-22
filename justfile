plist := "meetcap/Support/Info.plist"
app := justfile_directory() / "meetcap/dist/Otto.app"
# Keeps the meetings of a local build apart from real ones. "Meetings/" is gitignored. macOS doesn't let the app log into
# a cloud-synced folder, so a checkout in one uses /tmp, by its real path so that Claude's permission rules match.
dev_meetings := if justfile_directory() =~ "/Library/(CloudStorage|Mobile Documents)/" { "/private/tmp/otto-meetings" } else { justfile_directory() / "Meetings" }

# List the recipes
default:
    @just --list

# Run the Swift and Python tests
test:
    swift test --package-path meetcap
    python3 -m unittest discover -s otto/tests
    python3 -m unittest discover -s meetcap/scripts

# Run SwiftLint
lint:
    swiftlint lint --strict --quiet

# Build "meetcap/dist/Otto.app". If its menu bar app was open, it opens again, on the meetings folder `root` if given
build root="":
    MEET_ROOT="{{root}}" meetcap/scripts/build-app.sh

# Build, then start a meeting with this checkout, kept apart from real ones. Takes the arguments of `otto start`
[positional-arguments]
run *args: not-recording (build dev_meetings)
    MEET_ROOT="{{dev_meetings}}" otto/otto start "$@"

# Run any `otto` command with this checkout on the meetings of `just run`, such as `just otto status`. Doesn't build
[positional-arguments]
otto *args:
    @MEET_ROOT="{{dev_meetings}}" otto/otto "$@"

# End the meeting started with `just run`, from another terminal
stop:
    MEET_ROOT="{{dev_meetings}}" otto/otto stop

# Play a fake call and check echo cancellation on this Mac's mic and speakers. `--voice`: read lines over it too
echo-check *args: not-recording build
    meetcap/scripts/echo-check.py {{args}}

# Build, then record a fake call with three voices, to see the meeting window work. `--keep`: go on recording after it
fake-call *args: not-recording (build dev_meetings)
    MEET_ROOT="{{dev_meetings}}" meetcap/scripts/fake-call.py {{args}}

# Remove the build output. Meetings stay
clean: not-recording
    rm -rf meetcap/.build meetcap/dist

# Delete the meetings started with `just run`
[confirm("Delete every meeting started with `just run`, summaries included? [y/N]")]
clean-meetings: not-recording
    @! pgrep -f "/meetcap listen --out {{dev_meetings}}/" >/dev/null || { echo "another checkout is recording into {{dev_meetings}}; end that meeting first" >&2; exit 1; }
    rm -rf "{{dev_meetings}}"

# Building or cleaning would pull the app out from under a local build that is recording
[private]
not-recording:
    @! pgrep -f "^{{app}}/Contents/MacOS/meetcap listen" >/dev/null || { echo "this checkout's Otto is recording; end that meeting first" >&2; exit 1; }

# Everything CI runs
check: test lint build

# Build the app and pack it into a DMG
dmg: build
    release/make-dmg.sh

# Run `just check` before every commit
install-hooks:
    #!/usr/bin/env bash
    set -euo pipefail
    hook=$(git rev-parse --git-path hooks/pre-commit)
    printf '#!/bin/sh\njust check\n' > "$hook"
    chmod +x "$hook"
    echo "installed $hook"

# Release: set the version, commit, tag with notes, push. Without a version, the next patch. From a phone, see README
bump version="":
    #!/usr/bin/env bash
    set -euo pipefail
    git fetch --quiet --tags origin main
    [ -z "$(git status --porcelain)" ] || { echo "uncommitted changes; commit or stash them first" >&2; exit 1; }
    [ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] || { echo "HEAD is not origin/main" >&2; exit 1; }
    out=$(release/next-version.sh "{{version}}")
    read -r version prev <<< "$out"
    just check

    notes=$(mktemp)
    trap 'rm -f "$notes"' EXIT
    release/notes.sh "$version" "$prev" > "$notes"
    echo; echo "Release $version:"; cat "$notes"; echo
    read -rp "Edit the notes, publish, or stop? [e/p/S] " answer
    if [ "$answer" = e ]; then
        "${EDITOR:-vi}" "$notes"
        read -rp "Publish $version? [p/S] " answer
    fi
    [ "$answer" = p ] || { echo "stopped; nothing was changed"; exit 1; }

    release/set-version.sh "$version"
    git add {{plist}}
    git diff --cached --quiet || git commit --quiet -m "Version $version"
    git tag -a "$version" --cleanup=verbatim -F "$notes"
    git push --atomic origin HEAD:main "refs/tags/$version"
    echo "Follow it with: gh run watch"
