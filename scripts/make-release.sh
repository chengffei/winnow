#!/bin/bash
# Release builds in two flavours, into dist/:
#   Winnow-<version>.dmg / .zip                universal (Apple silicon and Intel); also as Winnow.zip
#   Winnow-<version>-AppleSilicon.dmg / .zip   arm64 only, smaller; also as Winnow-AppleSilicon.zip
# plus Winnow-<version>.sha256 and a fixed-name Winnow.sha256 covering all of them.
# The fixed names let install.sh use releases/latest/download/ without the rate-limited API.
set -e
cd "$(dirname "$0")/.."
mkdir -p dist

package() {
    local suffix="$1"
    local APP=build/Winnow.app
    VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")
    local DMG="dist/Winnow-$VERSION$suffix.dmg" ZIP="dist/Winnow-$VERSION$suffix.zip" STAGE=build/dmg
    rm -rf "$STAGE" "$DMG" "$ZIP"
    mkdir -p "$STAGE"
    cp -R "$APP" "$STAGE/"
    ln -s /Applications "$STAGE/Applications"
    hdiutil create -volname "Winnow $VERSION" -srcfolder "$STAGE" -format UDZO -imagekey zlib-level=9 -quiet "$DMG"
    ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
    cp "$ZIP" "dist/Winnow$suffix.zip"
    rm -rf "$STAGE"
    echo "$DMG: $(lipo -archs "$APP/Contents/MacOS/Winnow") / cli $(lipo -archs "$APP/Contents/Resources/czkawka_cli")"
}

scripts/bundle.sh --release --universal
package ""
scripts/bundle.sh --release
package "-AppleSilicon"

(cd dist && shasum -a 256 "Winnow-$VERSION.dmg" "Winnow-$VERSION.zip" Winnow.zip \
    "Winnow-$VERSION-AppleSilicon.dmg" "Winnow-$VERSION-AppleSilicon.zip" Winnow-AppleSilicon.zip \
    | tee "Winnow-$VERSION.sha256" > Winnow.sha256)
