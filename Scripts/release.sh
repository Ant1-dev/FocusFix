#!/bin/zsh
# Builds a release of FocusFix and packages it for GitHub.
#
#   Scripts/release.sh
#
# Output in dist/: FocusFix-<version>.dmg, FocusFix-<version>.zip, SHA256SUMS.txt
#
# Requires the maintainer's "FocusFix Signing" identity (see Config/Signing.xcconfig).
# A stable signing identity is what keeps users' Accessibility permission valid
# across updates, so this script refuses to ship an ad-hoc build.
set -euo pipefail
cd "$(dirname "$0")/.."

BUILD_DIR="$PWD/build/release"
DIST="$PWD/dist"
APP="$BUILD_DIR/Release/FocusFix.app"

echo "==> Building Release"
rm -rf "$BUILD_DIR"
xcodebuild -project FocusFix.xcodeproj -target FocusFix -configuration Release \
  SYMROOT="$BUILD_DIR" ONLY_ACTIVE_ARCH=NO build -quiet

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
echo "==> Version $VERSION"

echo "==> Verifying signature"
codesign --verify --strict --verbose=1 "$APP"
SIGNATURE_INFO=$(codesign -dv --verbose=2 "$APP" 2>&1)
AUTHORITY=$(sed -n 's/^Authority=//p' <<< "$SIGNATURE_INFO" | head -1)
if [[ "$AUTHORITY" != "FocusFix Signing" ]]; then
  echo "error: app is signed by '${AUTHORITY:-ad-hoc}', expected 'FocusFix Signing'" >&2
  exit 1
fi
[[ "$SIGNATURE_INFO" == *"(runtime)"* ]] || { echo "error: Hardened Runtime is off" >&2; exit 1; }
echo "    signed by $AUTHORITY, hardened runtime on, $(lipo -archs "$APP/Contents/MacOS/FocusFix")"

echo "==> Packaging"
rm -rf "$DIST"
mkdir -p "$DIST"

# Zip (ditto keeps the code signature and extended attributes intact).
ditto -c -k --sequesterRsrc --keepParent "$APP" "$DIST/FocusFix-$VERSION.zip"

# DMG with an Applications shortcut for drag-to-install.
STAGE=$(mktemp -d)
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname "FocusFix $VERSION" -srcfolder "$STAGE" -fs HFS+ \
  -format UDZO -ov "$DIST/FocusFix-$VERSION.dmg"
rm -rf "$STAGE"
codesign --sign "FocusFix Signing" --timestamp=none "$DIST/FocusFix-$VERSION.dmg"

(cd "$DIST" && shasum -a 256 FocusFix-*.dmg FocusFix-*.zip > SHA256SUMS.txt)
echo "==> Done"
ls -lh "$DIST"
cat "$DIST/SHA256SUMS.txt"
