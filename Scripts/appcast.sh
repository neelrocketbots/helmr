#!/bin/bash
#
# Signs a release's zip for Sparkle and writes the appcast that announces it.
#
#   Scripts/appcast.sh <version> --sign-update <path> --download-url <url> --release-page <url> \
#       [--notes-html <file>] < private-key
#
# Reads the Sparkle EdDSA private key (base64, as `generate_keys -x` exports it) from standard
# input, never from an argument or a file it keeps. Reads build/release/Helmr.app and
# build/release/Helmr-<version>.zip, as Scripts/release.sh leaves them, and writes
# build/release/appcast.xml: one item, this release, since the feed URL always names the newest
# release's copy. Stops if the key is not the one whose public half the app carries
# (SUPublicEDKey), because no installed copy could then accept the update.

set -euo pipefail

die() {
    printf 'appcast: %s\n' "$*" >&2
    exit 1
}

VERSION=""
SIGN_UPDATE=""
DOWNLOAD_URL=""
RELEASE_PAGE=""
NOTES_HTML=""
while (( $# )); do
    case "$1" in
        --sign-update) SIGN_UPDATE="${2:-}"; shift 2 ;;
        --download-url) DOWNLOAD_URL="${2:-}"; shift 2 ;;
        --release-page) RELEASE_PAGE="${2:-}"; shift 2 ;;
        --notes-html) NOTES_HTML="${2:-}"; shift 2 ;;
        -*) die "unknown option: $1" ;;
        *) [[ -z "$VERSION" ]] || die "more than one version given"; VERSION="$1"; shift ;;
    esac
done
[[ "$VERSION" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] || die "version \"$VERSION\" does not look like 1.2.3"
[[ -x "$SIGN_UPDATE" ]] || die "--sign-update must name Sparkle's sign_update tool"
[[ "$DOWNLOAD_URL" == https://* ]] || die "--download-url must be an https URL"
[[ "$RELEASE_PAGE" == https://* ]] || die "--release-page must be an https URL"
[[ -z "$NOTES_HTML" || -f "$NOTES_HTML" ]] || die "no notes file at $NOTES_HTML"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
OUT="${HELMR_RELEASE_DIR:-$ROOT/build/release}"
APP="$OUT/Helmr.app"
ZIP="$OUT/Helmr-$VERSION.zip"
[[ -d "$APP" ]] || die "no app at $APP; run Scripts/release.sh first"
[[ -f "$ZIP" ]] || die "no zip at $ZIP; run Scripts/release.sh first"

info="$APP/Contents/Info.plist"
shown="$(plutil -extract CFBundleShortVersionString raw -o - "$info")"
build="$(plutil -extract CFBundleVersion raw -o - "$info")"
minimum="$(plutil -extract LSMinimumSystemVersion raw -o - "$info")"
public_key="$(plutil -extract SUPublicEDKey raw -o - "$info")"
[[ "$shown" == "$VERSION" ]] || die "the app is version $shown, not $VERSION"

# The key stays in this process and its pipes. umask keeps the one temporary file private.
umask 077
key="$(tr -d '[:space:]')"
[[ -n "$key" ]] || die "no private key on standard input"
tmp="$(mktemp -d "$OUT/appcast-tmp.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

# The key's public half, by openssl: the 32-byte seed (a 64-byte key starts with it) wrapped as
# PKCS#8, then the last 32 bytes of the public key's DER form.
if ! printf '%s' "$key" | base64 --decode >"$tmp/raw" 2>/dev/null; then
    die "the private key is not base64"
fi
size="$(wc -c <"$tmp/raw" | tr -d ' ')"
[[ "$size" == 32 || "$size" == 64 ]] || die "the private key is $size bytes, not an EdDSA key"
{ printf '\x30\x2e\x02\x01\x00\x30\x05\x06\x03\x2b\x65\x70\x04\x22\x04\x20'; head -c 32 "$tmp/raw"; } >"$tmp/pkcs8.der"
derived="$(openssl pkey -inform DER -in "$tmp/pkcs8.der" -pubout -outform DER | tail -c 32 | base64)"
rm -f "$tmp/raw" "$tmp/pkcs8.der"
[[ "$derived" == "$public_key" ]] ||
    die "the private key does not match the app's SUPublicEDKey ($public_key); installed copies would reject the update"

# Prints: sparkle:edSignature="…" length="…"
attributes="$(printf '%s' "$key" | "$SIGN_UPDATE" --ed-key-file - "$ZIP")"
[[ "$attributes" =~ ^sparkle:edSignature=\"[A-Za-z0-9+/=]+\"\ length=\"[0-9]+\"$ ]] ||
    die "sign_update gave no signature: $attributes"
signature="$(sed -E 's/^sparkle:edSignature="([^"]+)".*/\1/' <<<"$attributes")"
printf '%s' "$key" | "$SIGN_UPDATE" --verify --ed-key-file - "$ZIP" "$signature" >/dev/null ||
    die "sign_update could not verify the signature it made"
key=""

python3 -I - "$OUT/appcast.xml" "$VERSION" "$build" "$minimum" "$DOWNLOAD_URL" "$RELEASE_PAGE" \
    "$attributes" "$NOTES_HTML" <<'PY'
import datetime, html, sys
out, version, build, minimum, url, page, attributes, notes_path = sys.argv[1:]
notes = ""
if notes_path:
    with open(notes_path, encoding="utf-8") as f:
        # Inside CDATA, only "]]>" needs care.
        notes = "\n      <description><![CDATA[%s]]></description>" % f.read().replace("]]>", "]]]]><![CDATA[>")
date = datetime.datetime.now(datetime.timezone.utc).strftime("%a, %d %b %Y %H:%M:%S +0000")
xml = f"""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Helmr</title>
    <link>{html.escape(page)}</link>
    <language>en</language>
    <item>
      <title>Helmr {html.escape(version)}</title>
      <pubDate>{date}</pubDate>
      <sparkle:version>{html.escape(build)}</sparkle:version>
      <sparkle:shortVersionString>{html.escape(version)}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>{html.escape(minimum)}</sparkle:minimumSystemVersion>
      <sparkle:fullReleaseNotesLink>{html.escape(page)}</sparkle:fullReleaseNotesLink>{notes}
      <enclosure url="{html.escape(url)}" type="application/octet-stream" {attributes} />
    </item>
  </channel>
</rss>
"""
with open(out, "w", encoding="utf-8") as f:
    f.write(xml)
PY
xmllint --noout "$OUT/appcast.xml" || die "the appcast written is not well-formed XML"
echo "appcast: ${OUT#"$ROOT"/}/appcast.xml announces Helmr $VERSION (build $build)"
