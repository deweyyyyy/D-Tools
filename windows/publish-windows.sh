#!/bin/bash
# Publishes windows/dist/D-Tools.exe to https://d-tools.deweysworld.app (Windows feed + download).
# Runs on Dewey's Mac, where the publish token lives. Triggered by:  touch .publish-windows  (then build.sh / dev-loop).
set -uo pipefail
cd "$(dirname "$0")"
HOST=https://d-tools.deweysworld.app
TOK=$(cat "$HOME/.config/dtools/publish-token" 2>/dev/null)
[ -n "$TOK" ] || { echo "PUBLISH-WIN: no token (run setup first)"; exit 1; }
EXE=dist/D-Tools.exe
META=dist/release.json
# Builds made in the cloud arrive in 20 MB parts; put them back together.
if ls dist/D-Tools.exe.part* >/dev/null 2>&1; then cat dist/D-Tools.exe.part* > "$EXE" && rm -f dist/D-Tools.exe.part*; fi
[ -f "$EXE" ] && [ -f "$META" ] || { echo "PUBLISH-WIN: no build in windows/dist"; exit 1; }

BUILD=$(/usr/bin/python3 -c 'import json;print(json.load(open("dist/release.json"))["build"])')
VER=$(/usr/bin/python3 -c 'import json;print(json.load(open("dist/release.json"))["version"])')
SHA=$(shasum -a 256 "$EXE" | cut -d' ' -f1)
WANT=$(/usr/bin/python3 -c 'import json;print(json.load(open("dist/release.json")).get("sha256",""))')
if [ -n "$WANT" ] && [ "$WANT" != "$SHA" ]; then echo "PUBLISH-WIN: checksum mismatch ($SHA vs $WANT), not publishing"; exit 1; fi
NOTES=$(awk '/^## /{n++; next} n==1' RELEASE_NOTES.md)
NAME="D-Tools-Windows-$BUILD.exe"

echo "▸ Uploading $NAME ($(du -h "$EXE" | cut -f1))…"
curl -sf -X PUT -H "Authorization: Bearer $TOK" -H "Content-Type: application/octet-stream" \
  --data-binary @"$EXE" "$HOST/publish/$NAME" >/dev/null || { echo "PUBLISH-WIN FAILED (upload)"; exit 1; }
BODY=$(BUILD="$BUILD" VER="$VER" NOTES="$NOTES" NAME="$NAME" SHA="$SHA" /usr/bin/python3 -c \
  'import json,os;print(json.dumps({"build":int(os.environ["BUILD"]),"version":os.environ["VER"],"notes":os.environ["NOTES"].strip(),"exe":os.environ["NAME"],"sha256":os.environ["SHA"]}))')
curl -sf -X POST -H "Authorization: Bearer $TOK" -H "Content-Type: application/json" -d "$BODY" "$HOST/publish/latest-win" >/dev/null \
  || { echo "PUBLISH-WIN FAILED (feed)"; exit 1; }
LIVE=$(curl -s "$HOST/latest-win.json" | /usr/bin/python3 -c 'import json,sys;d=json.load(sys.stdin);print(d.get("build"),d.get("sha256"))')
echo "PUBLISHED-WIN: $VER ($BUILD) sha256 $SHA → $HOST/windows   [feed: $LIVE]"
