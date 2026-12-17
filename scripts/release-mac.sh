#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
version=$(awk '$1 == "MARKETING_VERSION" && $2 == "=" { print $3 }' branding/Version.xcconfig)
if [[ ! $version =~ ^[0-9]+(\.[0-9]+){1,2}$ ]]; then
    echo "Set MARKETING_VERSION in branding/Version.xcconfig before building a release." >&2
    exit 1
fi

archive="MarkiNotes-$version-macOS.zip"
if [[ -e "releases/$archive" || -L "releases/$archive" ||
      -e "releases/$archive.sha256" || -L "releases/$archive.sha256" ]]; then
    echo "Release artifacts already exist for $version. Bump the version before packaging a new release." >&2
    exit 1
fi

xcodebuild -project macos/MarkiNotes.xcodeproj -scheme MarkiNotes \
    -configuration Release -destination 'generic/platform=macOS' \
    -derivedDataPath build -skipPackagePluginValidation \
    'ARCHS=arm64 x86_64' ONLY_ACTIVE_ARCH=NO CODE_SIGN_IDENTITY=- build

app="$PWD/build/Build/Products/Release/MarkiNotes.app"
actual_version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")
[[ "$actual_version" == "$version" ]]
for architecture in arm64 x86_64; do
    lipo "$app/Contents/MacOS/MarkiNotes" -verify_arch "$architecture"
done
codesign --verify --all-architectures --deep --strict "$app"

work=$(mktemp -d "$PWD/build/release.XXXXXX")
trap 'rm -f "$work/$archive" "$work/$archive.sha256"; rmdir "$work"' EXIT
ditto -c -k --keepParent "$app" "$work/$archive"
(cd "$work" && shasum -a 256 "$archive" > "$archive.sha256")

mkdir -p releases
ln "$work/$archive.sha256" "releases/$archive.sha256"
if ! ln "$work/$archive" "releases/$archive"; then
    rm "releases/$archive.sha256"
    exit 1
fi

printf 'Created releases/%s and its SHA-256 checksum.\n' "$archive"
printf 'Download URL: https://github.com/mauriville/markinotes_app/raw/refs/heads/main/releases/%s\n' "$archive"
printf 'This build is ad-hoc signed and is not notarized. See releases/README.md for first-launch instructions.\n'
