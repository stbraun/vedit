#!/bin/sh
# Builds dist/VEdit.app: release build, Info.plist from Packaging/Info.plist with
# the version from Config/Version.xcconfig, the icon, and a signature with the
# hardened runtime. Set VEDIT_SIGN_IDENTITY to a code-signing identity
# (`security find-identity -v -p codesigning`); without it the app is signed
# ad hoc, which runs on this Mac.
#
# Usage: scripts/build_app.sh   or: make app
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
app="$root/dist/VEdit.app"

setting() {
    sed -n "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*\([^[:space:]]*\).*/\1/p" "$root/Config/Version.xcconfig"
}
version=$(setting MARKETING_VERSION)
build=$(setting CURRENT_PROJECT_VERSION)
if [ -z "$version" ] || [ -z "$build" ]; then
    echo "Config/Version.xcconfig is incomplete" >&2
    exit 1
fi

echo "Building VEdit $version ($build) ..."
(cd "$root" && swift build -c release --product VEdit)
binary="$(cd "$root" && swift build -c release --show-bin-path)/VEdit"

# Replace an earlier build. Guarded: only ever this exact bundle path.
case "$app" in
    */dist/VEdit.app) ;;
    *) echo "refusing to replace unexpected path: $app" >&2; exit 1 ;;
esac
if [ -d "$app" ]; then rm -r "$app"; fi
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"

cp "$binary" "$app/Contents/MacOS/VEdit"
sed -e "s/\$(MARKETING_VERSION)/$version/" -e "s/\$(CURRENT_PROJECT_VERSION)/$build/" \
    "$root/Packaging/Info.plist" > "$app/Contents/Info.plist"
plutil -lint -s "$app/Contents/Info.plist"
cp "$root/resrc/AppIcon.icns" "$app/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$app/Contents/PkgInfo"

identity=${VEDIT_SIGN_IDENTITY:--}
[ "$identity" = "-" ] && echo "Signing ad hoc (set VEDIT_SIGN_IDENTITY to sign with a certificate)"
codesign --force --sign "$identity" --options runtime --timestamp=none \
    --entitlements "$root/Packaging/VEdit.entitlements" "$app"
codesign --verify --strict --verbose=1 "$app"
echo "Built $app"
