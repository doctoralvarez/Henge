#!/bin/zsh
# Builds Henge for iOS and writes ~/Desktop/Henge.ipa (or ~/Desktop/Henge.tipa with --trollstore).
# Unsigned build, then signed ad hoc inside out with the entitlements file named by the
# HENGE_ENTITLEMENTS environment variable (default Henge/Henge.entitlements), as Husk's
# package_ipa.sh does: the sideloader (SideStore, AltStore, Impactor) re-signs it
# with the user's own certificate and keeps the entitlements it can.
# --trollstore strips the entitlements TrollStore bans under PPL/TXM.
set -e
IOS="$(cd "$(dirname "$0")/.." && pwd)"
TROLLSTORE=false
[ "$1" = "--trollstore" ] && TROLLSTORE=true
OUT="${HENGE_IPA_OUT:-$HOME/Desktop/Henge.ipa}" # HENGE_IPA_OUT: somewhere else (a trial build that must not replace the one on the Desktop)
[ "$TROLLSTORE" = true ] && OUT="$HOME/Desktop/Henge.tipa"
[ -d "$IOS/deps/StikJIT.xcframework" ] || "$IOS/scripts/fetch_deps.sh"
cd "$IOS"
xcodegen generate >/dev/null
# HENGE_DERIVED_DATA: Xcode's build folder somewhere that outlives the checkout (a runner's), so the next build reuses it.
DD="${HENGE_DERIVED_DATA:-$IOS/build/DerivedData}"
LOG="$IOS/build/DerivedData.buildlog"
mkdir -p "$IOS/build" "$DD"
build() {
    xcodebuild -project Henge.xcodeproj -scheme Henge -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' \
        -derivedDataPath "$DD" CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" "$@" build > "$LOG" 2>&1
}
# Xcode's compilation cache: what was compiled before, by its content, comes back instead of being compiled again, even
# from a fresh checkout. HENGE_XCODE_CACHE=0 turns it off; if a build with it fails, it is tried once without.
CACHE=()
if [ "${HENGE_XCODE_CACHE:-1}" != 0 ]; then
    CACHE=(COMPILATION_CACHE_ENABLE_CACHING=YES)
    [ -n "$HENGE_XCODE_CAS" ] && CACHE+=(COMPILATION_CACHE_CAS_PATH="$HENGE_XCODE_CAS")
fi
build "${CACHE[@]}" || {
    if [ ${#CACHE[@]} -gt 0 ]; then
        echo "==> the build failed with Xcode's compilation cache; once more without it"
        grep -E "error:" "$LOG" | sort -u | head -5
        build || true
    fi
    grep -q "BUILD SUCCEEDED" "$LOG" || {
        # Never package what an older build left behind.
        grep -E "error:|BUILD" "$LOG" | sort -u
        echo "==> the build failed; nothing packaged" >&2
        exit 1
    }
}
grep -E "BUILD" "$LOG" || true
APP="$DD/Build/Products/Release-iphoneos/Henge.app"
rc=0
for f in "$APP/Henge" "$APP/henge-jit.js" "$APP/PlugIns/HengeJITHelper.appex/HengeJITHelper" \
         "$APP/PlugIns/HengeActivity.appex/HengeActivity" "$APP/es.lproj/Localizable.strings" \
         "$APP/Frameworks/StikJIT.framework/StikJIT" "$APP/Frameworks/StikJIT.framework/Info.plist"; do
    if [ -f "$f" ]; then printf "  ok       %s\n" "${f#$APP/}"; else echo "  MISSING  ${f#$APP/}" >&2; rc=1; fi
done
[ $rc -eq 0 ] || { echo "==> bundle is not installable; refusing to package" >&2; exit 1; }

# Xcode draws the icon with the GPU. On a virtual Mac without one at that moment (Henge in the background) it comes out
# blank, with no error. HENGE_ICON_CACHE keeps the files of the last good one, for the same icon only.
ICON="$APP/AppIcon60x60@2x.png"
icon_ok() { [ "$(stat -f %z "$1" 2>/dev/null || echo 0)" -gt 4096 ]; }
if [ -n "${HENGE_ICON_CACHE:-}" ]; then
    ICONS="$HENGE_ICON_CACHE/$(git -C "$IOS/.." rev-parse HEAD:ios/Henge/AppIcon.icon HEAD:ios/Henge/Assets.xcassets | shasum | cut -c1-16)"
    if icon_ok "$ICON"; then
        mkdir -p "$ICONS" && cp "$APP"/AppIcon*.png "$APP/Assets.car" "$ICONS/"
        echo "  ok       icon (kept for later)"
    elif icon_ok "$ICONS/${ICON:t}"; then
        cp "$ICONS"/AppIcon*.png "$ICONS/Assets.car" "$APP/"
        echo "  ok       icon (it was drawn blank: the one kept from before)"
    fi
fi
icon_ok "$ICON" || { echo "==> the app's icon was drawn blank: build again with this Mac's screen showing" >&2; exit 1; }

STAGE="$(mktemp -d "$DD/stage.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/Payload"
cp -R "$APP" "$STAGE/Payload/"
ENT="$STAGE/entitlements.plist"
# HENGE_ENTITLEMENTS picks another file, as for xcodebuild (Henge/Henge.personal.entitlements for a free team).
cp "$IOS/${HENGE_ENTITLEMENTS:-Henge/Henge.entitlements}" "$ENT"
BANNED_KEYS=("com.apple.private.cs.debugger" "dynamic-codesigning" "com.apple.private.skip-library-validation")
if [ "$TROLLSTORE" = true ]; then for k in "${BANNED_KEYS[@]}"; do plutil -remove "$k" "$ENT" 2>/dev/null || true; done; fi
SAPP="$STAGE/Payload/Henge.app"
plutil -insert HengeBuildCommit -string "$(git -C "$IOS/.." rev-parse --short=12 HEAD 2>/dev/null || echo unknown)" "$SAPP/Info.plist"
plutil -insert HengeBuildDate -string "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$SAPP/Info.plist"
# Apple's boot ROM is fetched on the device (BootROM.swift) and must never ship. An older build folder can still
# hold a copy from when the app bundled it, so it goes, and nothing is packaged if any is left.
rm -f "$SAPP/AVPBooter.vmapple2.bin"
if [ -n "$(find "$STAGE" -iname 'AVPBooter*' -o -iname 'AVPSEPBooter*')" ]; then
  echo "Apple's boot ROM is in the app: not packaging." >&2
  exit 1
fi
sign() { codesign --force --sign - --timestamp=none "$@"; }
for fw in "$SAPP"/Frameworks/*.framework; do [ -d "$fw" ] && sign "$fw"; done
for ex in "$SAPP"/PlugIns/*.appex; do [ -d "$ex" ] && sign "$ex"; done
sign --entitlements "$ENT" "$SAPP"
EMBEDDED=$(codesign -d --entitlements - "$SAPP" 2>&1 || true)
# Every key the entitlements file asks for must be in the signature.
for k in $(plutil -convert json -o - "$ENT" | python3 -I -c 'import json, sys; print(" ".join(json.load(sys.stdin)))'); do
    grep -q "$k" <<< "$EMBEDDED" || { echo "==> $k did not embed; refusing to package" >&2; exit 1; }
done
( cd "$STAGE" && zip -qry "$STAGE/package.tmp" Payload )
mv -f "$STAGE/package.tmp" "$OUT" # atomic: a half-written IPA never sits where the good one was
echo "==> $OUT ($(du -h "$OUT" | cut -f1))"
