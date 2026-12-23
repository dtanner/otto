#!/bin/zsh
# Builds "Otto.app" (a background app with no Dock icon) into meetcap/dist/.
# macOS grants mic and system-audio permission to this bundle itself, whatever terminal launches it.
#
# Signing: MEETCAP_SIGN_IDENTITY if set, else a valid "Developer ID Application" certificate, else "Apple Development",
# else ad-hoc. Developer ID comes first because releases use it: macOS then treats a local build and the installed
# release as the same app, and they share permissions.
# MEETCAP_SIGN_IDENTITY="Developer ID Application" (the release workflow) also gets Apple's timestamp, which
# notarization requires; local builds skip it, so they work offline.
# Permissions stick across rebuilds only with a real certificate; ad-hoc builds are asked again after each build.
set -euo pipefail
root=${0:A:h:h}
cd "$root"

swift build -c release
bin=$(swift build -c release --show-bin-path)

app="$root/dist/Otto.app"
menu="$app/Contents/Library/LoginItems/Otto Menu.app"
# A running copy of this build's menu bar app is replaced, then opened again at the end.
reopen=
if pkill -f "^$menu/Contents/MacOS/meetingsmenu"; then reopen=1; fi
# Earlier names: meetcap.app until 2026-12-13, Meeting Assistant.app until 2026-12-15. Two copies with one bundle ID
# confuse macOS.
rm -rf "$app" "$root/dist/meetcap.app" "$root/dist/Meeting Assistant.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/otto" "$menu/Contents/MacOS" "$menu/Contents/Resources"
cp Support/Info.plist "$app/Contents/Info.plist"
cp "$bin/meetcap" "$app/Contents/MacOS/meetcap"
cp ../otto/otto ../otto/prompt.md ../otto/attached.md ../otto/followup.md scripts/meetcap-app.sh "$app/Contents/Resources/otto/"
cp -R ../otto/skill ../otto/recall-skill "$app/Contents/Resources/otto/"
cp "$bin/meetingsmenu" "$menu/Contents/MacOS/"
cp Support/AppIcon.icns "$menu/Contents/Resources/"
cp Support/Menu-Info.plist "$menu/Contents/Info.plist"
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Support/Info.plist)
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" -c "Set :CFBundleVersion $version" "$menu/Contents/Info.plist"
cp ../LICENSE Support/AppIcon.icns "$app/Contents/Resources/"

# The licenses of everything compiled in, which the app has to carry.
licenses="$app/Contents/Resources/licenses"
for package in .build/checkouts/*(/); do
    files=($package/(LICENSE|COPYING|NOTICE|ThirdPartyLicenses)*(N))
    (( $#files )) || { echo "no license found in $package" >&2; exit 1; }
    mkdir -p "$licenses/${package:t}"
    cp -R $files "$licenses/${package:t}/"
done
upstream=Sources/CEchoCanceller/upstream
grep -E '/(LICENSE|COPYING|PATENTS|AUTHORS)$' $upstream/MANIFEST | while read -r file; do
    mkdir -p "$licenses/${file:h}"
    cp "$upstream/$file" "$licenses/$file"
done

find_identity() {
    security find-identity -v -p codesigning | grep "\"$1" | grep -v REVOKED | head -1 | awk '{print $2}' || true
}
identity=${MEETCAP_SIGN_IDENTITY:-$(find_identity "Developer ID Application")}
identity=${identity:-$(find_identity "Apple Development")}
if [[ -z $identity ]]; then
    echo "warning: no signing certificate; signing ad-hoc (mic permission resets on every build)" >&2
    identity=-
fi
timestamp=--timestamp=none
[[ $identity == "Developer ID"* ]] && timestamp=--timestamp
# Inside out: the outer signature covers the menu bar app, which gets no microphone entitlement.
codesign --force --options runtime $timestamp --sign "$identity" "$menu"
codesign --force --options runtime $timestamp \
    --entitlements Support/meetcap.entitlements --sign "$identity" "$app"
codesign --verify --strict --deep "$app"
if [[ -n $reopen ]]; then open ${MEET_ROOT:+--env} ${MEET_ROOT:+"MEET_ROOT=$MEET_ROOT"} "$menu"; fi
echo "built $app"
