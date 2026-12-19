#!/bin/bash
# Builds D-Tools for Windows (a single self-installing D-Tools.exe) on a Mac or Linux machine.
# Needs the .NET 10 SDK; installs it into ~/.dotnet the first time (about 250 MB). No Windows, no Visual Studio.
set -euo pipefail
cd "$(dirname "$0")"
export DOTNET_ROOT="${DOTNET_ROOT:-$HOME/.dotnet}" DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1
export PATH="$DOTNET_ROOT:$PATH"
if ! dotnet --list-sdks 2>/dev/null | grep -q '^10\.'; then
  echo "▸ Installing the .NET 10 SDK into $DOTNET_ROOT…"
  curl -sSL https://dot.net/v1/dotnet-install.sh -o /tmp/dotnet-install.sh
  bash /tmp/dotnet-install.sh --channel 10.0 --install-dir "$DOTNET_ROOT" >/dev/null
fi
BUILD=$(date -u +%Y%m%d%H%M)   # UTC so builds from any machine sort correctly
echo "▸ Building D-Tools for Windows ($BUILD)…"
rm -rf dist && mkdir -p dist
dotnet publish DTools.Windows/DTools.Windows.csproj -c Release -p:BuildStamp="$BUILD" -o dist/publish -v quiet -nologo
mv dist/publish/D-Tools.exe dist/D-Tools.exe && rm -rf dist/publish
SHA=$( (command -v shasum >/dev/null && shasum -a 256 dist/D-Tools.exe || sha256sum dist/D-Tools.exe) | cut -d" " -f1)
VER=$(sed -n 's:.*<InformationalVersion>\(.*\)</InformationalVersion>.*:\1:p' DTools.Windows/DTools.Windows.csproj)
printf '{"build": %s, "version": "%s", "sha256": "%s"}\n' "$BUILD" "$VER" "$SHA" > dist/release.json
echo "✓ windows/dist/D-Tools.exe  ($VER, build $BUILD)"
