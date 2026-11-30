#!/bin/bash
#
# Builds, signs, notarizes, staples and packages Helmr for release.
#
#   Scripts/release.sh <version> [--dry-run]
#
# Writes Helmr.app, Helmr-<version>.zip, Helmr-<version>.dmg and SHA256SUMS to build/release/,
# with the archive and the build logs beside them, then prints the commands that publish them.
# It never tags, pushes or publishes anything itself.
#
# Needs (not with --dry-run): a "Developer ID Application" identity in the keychain, and a
# notarytool profile named "helmr" (xcrun notarytool store-credentials helmr ...).
#
# Environment:
#   HELMR_KEYCHAIN  keychain holding the identity and the notary profile; defaults to the
#                   login keychain. It must also be on the user's keychain search list, because
#                   xcodebuild -exportArchive looks for the identity there.
#
# --dry-run signs ad hoc and skips notarization, so its files must not be published. It also
# reports, without requiring, the branch, the identity and the notary profile.

set -euo pipefail

readonly NOTARY_PROFILE="helmr"
readonly APP_NAME="Helmr"

usage() {
    echo "usage: Scripts/release.sh <version> [--dry-run]    (version like 1.2.3)"
}

die() {
    printf '\nrelease: %s\n' "$*" >&2
    exit 1
}

step() {
    printf '\n==> %s\n' "$*"
}

note() {
    printf '    %s\n' "$*"
}

# --- Arguments --------------------------------------------------------------------------------

VERSION=""
DRY_RUN=0
for arg in "$@"; do
    case "$arg" in
        --dry-run) DRY_RUN=1 ;;
        -h | --help) usage; exit 0 ;;
        -*) usage >&2; die "unknown option: $arg" ;;
        *)
            [[ -z "$VERSION" ]] || { usage >&2; die "more than one version given"; }
            VERSION="$arg"
            ;;
    esac
done
[[ -n "$VERSION" ]] || { usage >&2; exit 2; }

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
cd "$ROOT"

# Nothing this script runs may wait for an answer: a locked keychain fails instead of prompting.
exec </dev/null

trap 'printf "\nrelease: failed at line %s: %s\n" "$LINENO" "$BASH_COMMAND" >&2' ERR

OUT="$ROOT/build/release"
LOGS="$OUT/logs"
APP="$OUT/$APP_NAME.app"
ARCHIVE="$OUT/$APP_NAME.xcarchive"
ZIP="$OUT/$APP_NAME-$VERSION.zip"
DMG="$OUT/$APP_NAME-$VERSION.dmg"
TMP=""

cleanup() {
    if [[ -n "$TMP" && -d "$TMP" ]]; then
        rm -rf "$TMP"
    fi
}
trap cleanup EXIT

# Runs a command with its output in build/release/logs/<name>.log, and shows the end of that
# log if it fails.
run_logged() {
    local name="$1"
    shift
    local log="$LOGS/$name.log"
    if ! "$@" >"$log" 2>&1; then
        tail -n 40 "$log" >&2
        die "$name failed; the full log is $log"
    fi
}

# True if HEAD is on main or a release/* branch, or, when detached (as in CI), is contained in one.
on_release_branch() {
    local branch ref
    branch="$(git symbolic-ref --quiet --short HEAD || true)"
    if [[ -n "$branch" ]]; then
        [[ "$branch" == "main" || "$branch" == release/* ]]
        return
    fi
    while IFS= read -r ref; do
        case "$ref" in
            heads/main | heads/release/* | remotes/*/main | remotes/*/release/*) return 0 ;;
        esac
    done < <(git for-each-ref --contains HEAD --format='%(refname)' refs/heads refs/remotes |
        sed 's#^refs/##')
    return 1
}

# Submits a file to the notary service, waits, and stops with the service's log if it is not
# accepted. Credentials come from the keychain profile; none are passed here.
notarize() {
    local file="$1" label="$2"
    local result="$TMP/notary-$label.json"
    local status id
    note "submitting $(basename "$file") (this usually takes a few minutes)"
    if ! xcrun notarytool submit "$file" --keychain-profile "$NOTARY_PROFILE" \
        --keychain "$KEYCHAIN" --wait --timeout 1h --output-format json >"$result" 2>"$LOGS/notary-$label.err"; then
        cat "$LOGS/notary-$label.err" >&2
    fi
    status="$(plutil -extract status raw -o - "$result" 2>/dev/null || true)"
    id="$(plutil -extract id raw -o - "$result" 2>/dev/null || true)"
    if [[ "$status" != "Accepted" ]]; then
        if [[ -n "$id" ]]; then
            xcrun notarytool log "$id" "$LOGS/notary-$label.json" --keychain-profile "$NOTARY_PROFILE" \
                --keychain "$KEYCHAIN" >/dev/null 2>&1 || true
            die "notarization of $(basename "$file") ended as \"${status:-unknown}\" (submission $id); see $LOGS/notary-$label.json"
        fi
        die "notarization of $(basename "$file") did not complete; see $LOGS/notary-$label.err"
    fi
    note "accepted (submission $id)"
}

# --- 1. Preflight -----------------------------------------------------------------------------

step "Preflight"

[[ "$VERSION" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] ||
    die "version \"$VERSION\" does not look like 1.2.3"

for tool in git xcodegen xcodebuild xcrun codesign security plutil ditto diskutil hdiutil shasum; do
    command -v "$tool" >/dev/null || die "$tool is not installed"
done
if (( ! DRY_RUN )); then
    command -v spctl >/dev/null || die "spctl is not installed"
fi

[[ "$(git rev-parse --is-shallow-repository)" == "false" ]] ||
    die "this is a shallow clone; the build number counts commits, so fetch the full history"

dirty="$(git status --porcelain)"
[[ -z "$dirty" ]] || die "the working tree is not clean:
$dirty"
note "working tree is clean"

if on_release_branch; then
    note "on $(git symbolic-ref --quiet --short HEAD || echo "a commit of main or release/*")"
elif (( DRY_RUN )); then
    note "not on main or a release/* branch (allowed for a dry run)"
else
    die "release from main or a release/* branch"
fi

if [[ -n "${HELMR_KEYCHAIN:-}" ]]; then
    KEYCHAIN="$HELMR_KEYCHAIN"
else
    KEYCHAIN="$(security login-keychain | sed -e 's/^[[:space:]]*"//' -e 's/"[[:space:]]*$//')"
fi
[[ "$KEYCHAIN" != *[[:space:]]* ]] || die "the keychain path must not contain spaces: $KEYCHAIN"

missing=()
SIGN_HASH=""
SIGN_NAME=""
TEAM_ID=""
if [[ ! -f "$KEYCHAIN" ]]; then
    missing+=("the keychain $KEYCHAIN does not exist")
else
    note "keychain: $KEYCHAIN"
    search_list="$(security list-keychains -d user)"
    if [[ -n "${HELMR_KEYCHAIN:-}" && "$search_list" != *"\"$KEYCHAIN\""* ]]; then
        missing+=("HELMR_KEYCHAIN is not on the keychain search list (security list-keychains -d user -s ...)")
    fi
    identities="$(security find-identity -v -p codesigning "$KEYCHAIN" | grep '"Developer ID Application: ' || true)"
    if [[ -z "$identities" ]]; then
        missing+=("no valid \"Developer ID Application\" identity in $KEYCHAIN")
    else
        first="$(head -n 1 <<<"$identities")"
        SIGN_HASH="$(awk '{ print $2 }' <<<"$first")"
        SIGN_NAME="$(sed -e 's/^[^"]*"//' -e 's/"$//' <<<"$first")"
        TEAM_ID="$(sed -n 's/.*(\([A-Z0-9]\{10\}\))$/\1/p' <<<"$SIGN_NAME")"
        [[ -n "$TEAM_ID" ]] || missing+=("cannot read the team ID from \"$SIGN_NAME\"")
        note "identity: $SIGN_NAME ($SIGN_HASH)"
        count="$(wc -l <<<"$identities" | tr -d ' ')"
        (( count == 1 )) || note "found $count Developer ID identities; using the first"
    fi
    if xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" --keychain "$KEYCHAIN" \
        --output-format json >/dev/null 2>&1; then
        note "notary profile \"$NOTARY_PROFILE\" works"
    else
        missing+=("the notary profile \"$NOTARY_PROFILE\" is missing or cannot sign in (xcrun notarytool store-credentials $NOTARY_PROFILE)")
    fi
fi

if (( ${#missing[@]} )); then
    if (( DRY_RUN )); then
        for problem in "${missing[@]}"; do note "not ready for a real release: $problem"; done
    else
        printf '%s\n' "${missing[@]}" | sed 's/^/    /' >&2
        die "not ready to sign and notarize"
    fi
fi

# --- 2. Build ---------------------------------------------------------------------------------

step "Build $APP_NAME $VERSION"

rm -rf "$OUT"
mkdir -p "$LOGS"
TMP="$(mktemp -d "$ROOT/build/release-tmp.XXXXXX")"

BUILD_NUMBER="$(git rev-list --count HEAD)"
COMMIT="$(git rev-parse HEAD)"
note "build $BUILD_NUMBER from $COMMIT"

run_logged xcodegen xcodegen generate --spec "$ROOT/project.yml"
dirty="$(git status --porcelain)"
[[ -z "$dirty" ]] || die "xcodegen changed tracked files; regenerate and commit them first:
$dirty"

if (( DRY_RUN )); then
    signing=(CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=
        "OTHER_CODE_SIGN_FLAGS=--timestamp=none")
else
    signing=(CODE_SIGN_STYLE=Manual "CODE_SIGN_IDENTITY=$SIGN_HASH" "DEVELOPMENT_TEAM=$TEAM_ID"
        "OTHER_CODE_SIGN_FLAGS=--timestamp --keychain $KEYCHAIN")
fi

run_logged xcodebuild-archive xcodebuild archive \
    -project "$ROOT/$APP_NAME.xcodeproj" -scheme "$APP_NAME" -configuration Release \
    -destination "generic/platform=macOS" \
    -archivePath "$ARCHIVE" -derivedDataPath "$TMP/DerivedData" \
    "MARKETING_VERSION=$VERSION" "CURRENT_PROJECT_VERSION=$BUILD_NUMBER" \
    "${signing[@]}"
note "archived to ${ARCHIVE#"$ROOT"/}"

# --- 3. Sign ----------------------------------------------------------------------------------

if (( DRY_RUN )); then
    step "Sign ad hoc (dry run)"
    # The archive is already signed ad hoc with the hardened runtime; Developer ID export
    # needs the real identity, so a dry run takes the app straight from the archive.
    ditto "$ARCHIVE/Products/Applications/$APP_NAME.app" "$APP"
else
    step "Sign with Developer ID"
    cat >"$TMP/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>method</key>
	<string>developer-id</string>
	<key>destination</key>
	<string>export</string>
	<key>signingStyle</key>
	<string>manual</string>
	<key>signingCertificate</key>
	<string>$SIGN_HASH</string>
	<key>teamID</key>
	<string>$TEAM_ID</string>
</dict>
</plist>
PLIST
    run_logged xcodebuild-export xcodebuild -exportArchive -archivePath "$ARCHIVE" \
        -exportPath "$TMP/export" -exportOptionsPlist "$TMP/ExportOptions.plist"
    ditto "$TMP/export/$APP_NAME.app" "$APP"
fi

run_logged codesign-verify codesign --verify --deep --strict --verbose=2 "$APP"
note "codesign --verify --deep --strict: valid"

details="$(codesign --display --verbose=4 "$APP" 2>&1)"
grep -Eq '^CodeDirectory .*flags=0x[0-9a-f]*\(.*runtime' <<<"$details" ||
    die "the app is not signed with the hardened runtime"
entitlements="$(codesign --display --entitlements - --xml "$APP" 2>/dev/null || true)"
[[ "$entitlements" != *get-task-allow* ]] ||
    die "the app carries the get-task-allow entitlement, which notarization rejects"
if (( ! DRY_RUN )); then
    grep -q "^Authority=Developer ID Application: " <<<"$details" ||
        die "the app is not signed with a Developer ID Application identity"
    grep -q "^TeamIdentifier=$TEAM_ID\$" <<<"$details" || die "the app is not signed for team $TEAM_ID"
    grep -q "^Timestamp=" <<<"$details" || die "the signature has no secure timestamp"
fi
note "hardened runtime on, no get-task-allow"

built_version="$(plutil -extract CFBundleShortVersionString raw -o - "$APP/Contents/Info.plist")"
built_number="$(plutil -extract CFBundleVersion raw -o - "$APP/Contents/Info.plist")"
[[ "$built_version" == "$VERSION" && "$built_number" == "$BUILD_NUMBER" ]] ||
    die "the app says version $built_version ($built_number), expected $VERSION ($BUILD_NUMBER)"
note "Info.plist: $built_version ($built_number)"

# --- 4. Notarize ------------------------------------------------------------------------------

if (( DRY_RUN )); then
    step "Notarize: skipped (dry run)"
else
    step "Notarize"
    ditto -c -k --keepParent "$APP" "$TMP/$APP_NAME-notary.zip"
    notarize "$TMP/$APP_NAME-notary.zip" app
    run_logged staple-app xcrun stapler staple "$APP"
    run_logged validate-app xcrun stapler validate "$APP"
    note "ticket stapled to $APP_NAME.app"
    # Gatekeeper accepts a Developer ID app only once it is notarized, so this runs here.
    run_logged spctl-app spctl --assess --type execute --verbose=2 "$APP"
    note "spctl: accepted"
fi

# --- 5. Package -------------------------------------------------------------------------------

step "Package"

ditto -c -k --keepParent "$APP" "$ZIP"
note "${ZIP#"$ROOT"/}"

mkdir "$TMP/dmg"
ditto "$APP" "$TMP/dmg/$APP_NAME.app"
ln -s /Applications "$TMP/dmg/Applications"
# macOS 27 replaces "hdiutil create" with "diskutil image create"; older systems, such as CI
# machines, have only hdiutil. Either now and then fails with "Resource busy"; a retry clears it.
make_dmg() {
    if diskutil image create from --help >/dev/null 2>&1; then
        diskutil image create from --format UDZO --volumeName "$APP_NAME $VERSION" "$TMP/dmg" "$DMG"
    else
        hdiutil create -volname "$APP_NAME $VERSION" -srcfolder "$TMP/dmg" -format UDZO -ov "$DMG"
    fi
}
for attempt in 1 2 3; do
    rm -f "$DMG"
    if make_dmg >"$LOGS/disk-image.log" 2>&1; then
        break
    fi
    (( attempt < 3 )) || { tail -n 20 "$LOGS/disk-image.log" >&2; die "could not make the disk image"; }
    sleep 5
done

if (( ! DRY_RUN )); then
    # Sign and notarize the disk image too, so Gatekeeper accepts it offline when it is opened.
    run_logged codesign-dmg codesign --sign "$SIGN_HASH" --timestamp --keychain "$KEYCHAIN" "$DMG"
    notarize "$DMG" dmg
    run_logged staple-dmg xcrun stapler staple "$DMG"
    run_logged spctl-dmg spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"
fi
note "${DMG#"$ROOT"/}"

(cd "$OUT" && shasum -a 256 "$(basename "$ZIP")" "$(basename "$DMG")" >SHA256SUMS)
note "build/release/SHA256SUMS"
sed 's/^/      /' "$OUT/SHA256SUMS"

# --- 6. Next steps ----------------------------------------------------------------------------

if (( DRY_RUN )); then
    step "Dry run complete"
    note "These files are signed ad hoc and not notarized. Do not publish them."
    note "Run Scripts/release.sh $VERSION without --dry-run to make the release files."
else
    step "Ready to publish $APP_NAME $VERSION"
    note "Nothing has been tagged, pushed or published. To publish, run:"
    echo
    echo "    git tag -s v$VERSION $COMMIT -m \"$APP_NAME $VERSION\""
    echo "    git push origin v$VERSION"
    echo "    gh release create v$VERSION --verify-tag --title \"$APP_NAME $VERSION\" --generate-notes \\"
    echo "      build/release/$(basename "$ZIP") build/release/$(basename "$DMG") build/release/SHA256SUMS"
fi
