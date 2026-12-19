#!/bin/bash
# Builds D-Tools.app and D-Tools.dmg using only Apple's Command Line Tools (no Xcode app).
# A running D-Tools (1.1+) notices the new build in dist/ and updates itself in place.
set -euo pipefail
cd "$(dirname "$0")"

# One-time: set up the release server (d-tools.deweysworld.app)
if [ -f .setup-updates ]; then rm -f .setup-updates; bash updates-worker/setup.sh; exit 0; fi
# Publish the Windows build in windows/dist (built with windows/build-windows.sh)
if [ -f .publish-github ]; then rm -f .publish-github; bash ./.publish-github.sh; exit 0; fi
if [ -f .publish-windows ]; then rm -f .publish-windows; bash windows/publish-windows.sh; exit 0; fi
if [ -f .build-windows ]; then rm -f .build-windows; bash windows/build-windows.sh && bash windows/publish-windows.sh; exit 0; fi

if ! xcrun --find swift >/dev/null 2>&1; then
  echo "Installing Apple Command Line Tools (a small system popup will appear)…"
  xcode-select --install || true
  echo "Run ./build.sh again when the install finishes."; exit 1
fi

echo "▸ Compiling (release)…"
swift build -c release
BINDIR=$(swift build -c release --show-bin-path)
BIN="$BINDIR/DTools"
[ -f "$BIN" ] || { echo "Build failed"; exit 1; }

BUILD=$(date +%Y%m%d%H%M)
mkdir -p dist
WORK=dist/.staging
rm -rf "$WORK"
APP="$WORK/D-Tools.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/D-Tools"
cp Resources/Info.plist "$APP/Contents/Info.plist"
/usr/bin/plutil -replace CFBundleVersion -string "$BUILD" "$APP/Contents/Info.plist"
/usr/bin/plutil -replace DTSelfUpdate -bool YES "$APP/Contents/Info.plist"

# Share extension ("FlexDrop" in the macOS Share menu)
APPEX="$APP/Contents/PlugIns/FlexDropShare.appex"
mkdir -p "$APPEX/Contents/MacOS"
cp "$BINDIR/FlexDropShare" "$APPEX/Contents/MacOS/FlexDropShare"
cp Resources/ShareExtension-Info.plist "$APPEX/Contents/Info.plist"
/usr/bin/plutil -replace CFBundleVersion -string "$BUILD" "$APPEX/Contents/Info.plist"

echo "▸ App icon…"
ICONSET=$(mktemp -d)/AppIcon.iconset; mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z $s $s Resources/AppIcon.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  d=$((s*2)); sips -z $d $d Resources/AppIcon.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

# Sign with a stable local certificate so macOS keeps D-Tools' permissions
# (Desktop, Downloads, System Audio Recording) across self-updates.
IDENT="D-Tools Local Signing"
KC="$HOME/Library/Keychains/login.keychain-db"
if ! security find-certificate -c "$IDENT" "$KC" >/dev/null 2>&1; then
  echo "▸ Creating a local signing certificate (one time)…"
  T=$(mktemp -d)
  cat > "$T/cfg" <<CFG
[req]
distinguished_name=dn
x509_extensions=ext
prompt=no
[dn]
CN=$IDENT
[ext]
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
basicConstraints=critical,CA:false
CFG
  /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -keyout "$T/k.pem" -out "$T/c.pem" -days 3650 -config "$T/cfg" >/dev/null 2>&1 \
   && /usr/bin/openssl pkcs12 -export -inkey "$T/k.pem" -in "$T/c.pem" -out "$T/i.p12" -passout pass:dtools >/dev/null 2>&1 \
   && security import "$T/i.p12" -k "$KC" -P dtools -T /usr/bin/codesign >/dev/null 2>&1 \
   || echo "  (couldn't create certificate; falling back to ad-hoc)"
  rm -rf "$T"
fi
echo "▸ Signing…"
sign_all() {  # $1 = identity ("-" for ad-hoc). Extension first (sandboxed), then the app.
  codesign --force --sign "$1" --entitlements Resources/ShareExtension.entitlements "$APPEX" &&
  codesign --force --sign "$1" "$APP"
}
if sign_all "$IDENT" 2>/tmp/dtools-sign.log; then
  echo "  signed with \"$IDENT\""
else
  echo "  stable signing failed ($(head -1 /tmp/dtools-sign.log)); using ad-hoc"
  sign_all -
fi

echo "▸ Making DMG…"
# Branded window (background + icon layout) via dmgbuild: no Finder scripting needed.
/usr/bin/python3 -c "import dmgbuild" 2>/dev/null || /usr/bin/python3 -m pip install --user --quiet dmgbuild >/dev/null 2>&1
rm -f dist/D-Tools.dmg
tiffutil -cathidpicheck Resources/dmg/background.png Resources/dmg/background@2x.png -out dist/.dmg-bg.tiff >/dev/null 2>&1
if /usr/bin/python3 -m dmgbuild -s Resources/dmg/settings.py -D app="$APP" -D bg=dist/.dmg-bg.tiff \
     -D volicon="$APP/Contents/Resources/AppIcon.icns" "D-Tools" dist/D-Tools.dmg >/tmp/dtools-dmg.log 2>&1; then
  echo "  branded DMG ✓"
else
  echo "  dmgbuild failed ($(tail -1 /tmp/dtools-dmg.log)); plain DMG instead"
  STAGE=$(mktemp -d)
  cp -R "$APP" "$STAGE/"
  ln -s /Applications "$STAGE/Applications"
  hdiutil create -volname "D-Tools" -srcfolder "$STAGE" -ov -format UDZO dist/D-Tools.dmg >/dev/null
  rm -rf "$STAGE"
fi
rm -f dist/.dmg-bg.tiff

# Publish atomically (one rename event for the running app's updater).
rm -rf dist/D-Tools.app
mv "$APP" dist/D-Tools.app
rm -rf "$WORK"
echo "✓ Done: build $BUILD → $(pwd)/dist/D-Tools.dmg"

register_extras() {
  LSREG=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
  "$LSREG" -f /Applications/D-Tools.app >/dev/null 2>&1 || true
  pluginkit -a /Applications/D-Tools.app/Contents/PlugIns/FlexDropShare.appex >/dev/null 2>&1 || true
  pluginkit -e use -i world.dewey.dtools.flexdrop-share >/dev/null 2>&1 || true
  /System/Library/CoreServices/pbs -update >/dev/null 2>&1 || true
  echo "  share extension: $(pluginkit -m -i world.dewey.dtools.flexdrop-share 2>/dev/null | head -1 || echo 'not registered')"
}

# Publish every build to d-tools.deweysworld.app so friends get it too.
# (Skip once with: touch .no-publish   ·   or run with DT_PUBLISH=0)
if [ -f .no-publish ]; then rm -f .no-publish .publish; SKIP_PUBLISH=1; else SKIP_PUBLISH=0; fi
if [ "$SKIP_PUBLISH" = "0" ] && [ "${DT_PUBLISH:-1}" = "1" ]; then
  rm -f .publish
  HOST=https://d-tools.deweysworld.app
  TOK=$(cat "$HOME/.config/dtools/publish-token" 2>/dev/null)
  if [ -z "$TOK" ]; then echo "PUBLISH: no token (run setup first)"; else
    echo "▸ Publishing build $BUILD to ${HOST}…"
    ZIPN="D-Tools-$BUILD.zip"; DMGN="D-Tools-$BUILD.dmg"
    ditto -c -k --sequesterRsrc --keepParent dist/D-Tools.app "dist/$ZIPN"
    cp dist/D-Tools.dmg "dist/$DMGN"
    ok=1
    curl -sf -X PUT -H "Authorization: Bearer $TOK" --data-binary @"dist/$ZIPN" "$HOST/publish/$ZIPN" >/dev/null || ok=0
    curl -sf -X PUT -H "Authorization: Bearer $TOK" --data-binary @"dist/$DMGN" "$HOST/publish/$DMGN" >/dev/null || ok=0
    VER=$(/usr/bin/plutil -extract CFBundleShortVersionString raw Resources/Info.plist)
    NOTES=$(awk '/^## /{n++; next} n==1' RELEASE_NOTES.md)
    BODY=$(BUILD="$BUILD" VER="$VER" NOTES="$NOTES" ZIPN="$ZIPN" DMGN="$DMGN" /usr/bin/python3 -c \
      'import json,os;print(json.dumps({"build":int(os.environ["BUILD"]),"version":os.environ["VER"],"notes":os.environ["NOTES"].strip(),"zip":os.environ["ZIPN"],"dmg":os.environ["DMGN"]}))')
    curl -sf -X PUT -H "Authorization: Bearer $TOK" --data-binary @Resources/AppIcon.png "$HOST/publish/icon.png" >/dev/null || true
    [ $ok = 1 ] && curl -sf -X POST -H "Authorization: Bearer $TOK" -H "Content-Type: application/json" -d "$BODY" "$HOST/publish/latest" >/dev/null || ok=0
    rm -f "dist/$ZIPN" "dist/$DMGN"
    [ $ok = 1 ] && echo "PUBLISHED: $VER ($BUILD) → $HOST" || echo "PUBLISH FAILED"
  fi
fi

if [ "${DT_SMOKE:-1}" = "1" ]; then
  INSTALLED=/Applications/D-Tools.app
  if pgrep -x D-Tools >/dev/null && /usr/libexec/PlistBuddy -c "Print :DTSelfUpdate" "$INSTALLED/Contents/Info.plist" >/dev/null 2>&1; then
    echo "▸ D-Tools is running and will update itself…"
    for i in $(seq 1 20); do
      sleep 1
      CUR=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$INSTALLED/Contents/Info.plist" 2>/dev/null || echo 0)
      if [ "$CUR" = "$BUILD" ] && pgrep -x D-Tools >/dev/null; then sleep 1; register_extras; echo "SMOKE: RUNNING (self-updated to $BUILD)"; exit 0; fi
    done
    echo "SMOKE: self-update did not finish in 20s"
  else
    echo "▸ Installing to /Applications…"
    pkill -x D-Tools 2>/dev/null || true; sleep 1
    rm -rf "$INSTALLED" && cp -R dist/D-Tools.app /Applications/
    open "$INSTALLED"; sleep 4
    register_extras
    if pgrep -x D-Tools >/dev/null; then echo "SMOKE: RUNNING"; else echo "SMOKE: NOT RUNNING"; ls -t ~/Library/Logs/DiagnosticReports 2>/dev/null | grep -i "d-tools" | head -2; fi
  fi
fi
