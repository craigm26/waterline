#!/bin/bash
# Archive Waterline and upload it to App Store Connect, headless, on the build Mac.
#
#   archive_upload.sh archive iOS|visionOS <ver> <build> <KEY_ID> <ISSUER_ID> <PROFILE_UUID> <CERT_SHA1>
#       unsigned archive + signed export, checked. Nothing leaves the Mac. Free; repeat at will.
#   archive_upload.sh upload  (same arguments)
#       sends THE SAME archive. ONE upload, never the same build number twice.
#
# BUDGET, NOT A BUILD STEP. App Store Connect caps uploads per version train at roughly 20 in a
# rolling 24 hours. Before "upload", ask what else is queued for this app and batch it all.
#
# stdin, first line: the password of ci.keychain-db. It reaches `security -i` on stdin and never a
# command line, because other accounts on that shared Mac can read `ps`. The login keychain is not
# used: it has been locked, password unknown, since the Mac's reboot on 2026-12-03.
#
# The archive is unsigned, so declared entitlements would be dropped. Waterline declares none; the
# script refuses if that changes. One iOS App Store profile covers iOS and visionOS.
set -uo pipefail
MODE="${1:-}"; PLATFORM="${2:-}"; VER="${3:-}"; BUILD="${4:-}"
KEY_ID="${5:-}"; ISSUER_ID="${6:-}"; PROFILE="${7:-}"; CERT="${8:-}"
IFS= read -r KP || true
exec </dev/null
umask 077
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:$HOME/bin"
fail() { echo "FAILED: $1"; exit 1; }

BUNDLE=com.craigmerry.waterline; TEAM=WYGG3JXWMG
SRC="$(cd "$(dirname "$0")" && pwd)"
KEY_PATH="$HOME/.appstoreconnect/private_keys/AuthKey_${KEY_ID}.p8"
KC="$HOME/Library/Keychains/ci.keychain-db"
OUT="$HOME/waterline-archive"; N="$PLATFORM-$VER-$BUILD"; ARCHIVE="$OUT/$N.xcarchive"; ULOG="$OUT/upload-$N.log"
PB=/usr/libexec/PlistBuddy

case "$MODE" in archive|upload) ;; *) fail "mode must be archive or upload";; esac
case "$PLATFORM" in iOS|visionOS) ;; *) fail "platform must be iOS or visionOS";; esac
[ -n "$KP" ] || fail "no keychain password on stdin"
[ -n "$CERT" ] || fail "missing arguments, see the top of this file"
[ -f "$KEY_PATH" ] && [ -f "$KC" ] || fail "API key or ci.keychain-db missing"
[ -f "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles/$PROFILE.mobileprovision" ] || fail "profile not installed"
mkdir -p "$OUT"

# The CI keychain goes first on the search list (codesign ignores keychains outside it) and the
# old list comes back on exit. A real signature is the only proof that the keychain is open.
SAVED=$(security list-keychains -d user | sed -n 's/^[[:space:]]*"\(.*\)"[[:space:]]*$/\1/p')
cleanup() {
  trap - EXIT HUP INT TERM PIPE
  security lock-keychain "$KC" >/dev/null 2>&1
  local a=() p; while IFS= read -r p; do [ -n "$p" ] && a+=("$p"); done <<< "$SAVED"
  [ "${#a[@]}" -gt 0 ] && security list-keychains -d user -s "${a[@]}"
}
trap cleanup EXIT; trap 'exit 129' HUP; trap 'exit 130' INT; trap 'exit 143' TERM; trap 'exit 141' PIPE
security list-keychains -d user -s "$KC" "$HOME/Library/Keychains/login.keychain-db"
printf 'unlock-keychain -p "%s" "%s"\n' "$KP" "$KC" | security -i >/dev/null 2>&1
unset KP
security set-keychain-settings -lut 7200 "$KC"
T=$(mktemp -d); cp /usr/bin/true "$T/p"
codesign -f -s "$CERT" "$T/p" >/dev/null 2>&1 || { rm -rf "$T"; fail "the identity cannot sign"; }
rm -rf "$T"

opts() {  # $1 = export | upload
  cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
	<key>method</key><string>app-store-connect</string>
	<key>destination</key><string>$1</string>
	<key>teamID</key><string>$TEAM</string>
	<key>signingStyle</key><string>manual</string>
	<key>signingCertificate</key><string>$CERT</string>
	<key>uploadSymbols</key><true/>
	<key>manageAppVersionAndBuildNumber</key><false/>
	<key>provisioningProfiles</key><dict><key>$BUNDLE</key><string>$PROFILE</string></dict>
</dict></plist>
EOF
}

if [ "$MODE" = archive ]; then
  cd "$SRC" || fail cd
  xcodegen generate >/dev/null || fail xcodegen
  grep -q CODE_SIGN_ENTITLEMENTS Waterline.xcodeproj/project.pbxproj && fail "entitlements declared; an unsigned archive drops them"
  rm -rf "$ARCHIVE" "$OUT/export-$N"
  xcodebuild archive -project Waterline.xcodeproj -scheme Waterline -configuration Release \
    -destination "generic/platform=$PLATFORM" -archivePath "$ARCHIVE" -derivedDataPath "$OUT/dd" \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO > "$OUT/archive-$N.log" 2>&1
  grep -q 'ARCHIVE SUCCEEDED' "$OUT/archive-$N.log" || { grep error: "$OUT/archive-$N.log" | sort -u | head; fail archive; }
  opts export > "$OUT/export-$N.plist"
  xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$OUT/export-$N" \
    -exportOptionsPlist "$OUT/export-$N.plist" > "$OUT/export-$N.log" 2>&1 || { tail -25 "$OUT/export-$N.log"; fail "signed export"; }
  X=$(mktemp -d); (cd "$X" && unzip -q "$OUT/export-$N"/*.ipa); BAD=0
  while read -r b; do
    v=$($PB -c 'Print CFBundleShortVersionString' "$b/Info.plist"); n=$($PB -c 'Print CFBundleVersion' "$b/Info.plist")
    gta=$(codesign -d --entitlements - --xml "$b" 2>/dev/null | plutil -extract get-task-allow raw - 2>/dev/null || echo absent)
    echo "  ${b##*/}: $v ($n), $($PB -c 'Print DTPlatformName' "$b/Info.plist"), $($PB -c 'Print DTXcodeBuild' "$b/Info.plist"), get-task-allow=$gta"
    [ "$v" = "$VER" ] && [ "$n" = "$BUILD" ] && [ "$gta" != true ] || BAD=1
  done < <(find "$X/Payload" \( -name '*.app' -o -name '*.appex' \))
  codesign --verify --deep --strict "$X/Payload/"*.app || BAD=1
  rm -rf "$X"
  [ $BAD = 0 ] || fail "wrong version, get-task-allow or signature"
  echo "ARCHIVE_OK $N"
else
  [ -d "$ARCHIVE" ] || fail "no archive for $N; run archive first"
  [ -e "$ULOG" ] && fail "$N already has an upload log: never upload a build number twice"
  opts upload > "$OUT/upload-$N.plist"
  xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$OUT/sent-$N" -exportOptionsPlist "$OUT/upload-$N.plist" \
    -allowProvisioningUpdates -authenticationKeyPath "$KEY_PATH" -authenticationKeyID "$KEY_ID" \
    -authenticationKeyIssuerID "$ISSUER_ID" > "$ULOG" 2>&1
  rc=$?
  grep -E 'error|ITMS|Upload succeeded|EXPORT (SUCCEEDED|FAILED)' "$ULOG" | sort -u | head -20
  [ $rc = 0 ] || fail "upload (exit $rc), log at $ULOG"
  echo "UPLOAD_OK $N"
fi
