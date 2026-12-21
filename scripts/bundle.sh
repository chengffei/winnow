#!/bin/bash
# Builds build/Winnow.app with the pinned czkawka_cli inside. Usage: scripts/bundle.sh [--release] [--universal] [--open]
# --universal also builds for Intel: the app for both architectures, and czkawka_cli joined from the official
# arm64 binary and the Intel one made by scripts/build-cli-intel.sh (upstream publishes no Intel build).
set -e
cd "$(dirname "$0")/.."

CONFIG=debug
OPEN=0
UNIVERSAL=0
for arg in "$@"; do
    case "$arg" in
        --release) CONFIG=release ;;
        --universal) UNIVERSAL=1 ;;
        --open) OPEN=1 ;;
    esac
done

# SwiftPM from Command Line Tools lacks the SwiftUI macro plugins; use Xcode's toolchain.
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
scripts/fetch-cli.sh
if [ "$UNIVERSAL" = 1 ]; then
    swift build -c "$CONFIG" --product WinnowApp --arch arm64 --arch x86_64
    BIN="$(swift build -c "$CONFIG" --product WinnowApp --arch arm64 --arch x86_64 --show-bin-path)/WinnowApp"
    [ -x ThirdParty/czkawka_cli_x86_64 ] || { echo "error: run scripts/build-cli-intel.sh first" >&2; exit 1; }
    CLI=build/czkawka_cli_universal
    mkdir -p build
    lipo -create ThirdParty/czkawka_cli ThirdParty/czkawka_cli_x86_64 -output "$CLI"
else
    swift build -c "$CONFIG" --product WinnowApp
    BIN=".build/$CONFIG/WinnowApp"
    CLI=ThirdParty/czkawka_cli
fi

APP=build/Winnow.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Winnow"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/ThirdPartyNotices.txt Resources/AppIcon.icns "$APP/Contents/Resources/"
cp "$CLI" "$APP/Contents/Resources/czkawka_cli"
# Checks every UI string has all translations, then writes <lang>.lproj/Localizable.strings.
python3 -I scripts/build-strings.py "$APP/Contents/Resources"

IDENTITY=$(security find-identity -v -p codesigning | grep -o '"Apple Development[^"]*"' | head -1 | tr -d '"')
codesign --force --options runtime --sign "${IDENTITY:--}" "$APP/Contents/Resources/czkawka_cli"
codesign --force --options runtime --sign "${IDENTITY:--}" "$APP"
echo "Built $APP (signed with ${IDENTITY:-ad-hoc})"

if [ "$OPEN" = 1 ]; then
    pkill -f "$PWD/$APP/Contents/MacOS/Winnow" || true
    open "$APP"
fi
