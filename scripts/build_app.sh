#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Override for quick local builds, e.g. CARDDECK_ARCHS=arm64.
read -ra architectures <<< "${CARDDECK_ARCHS:-arm64 x86_64}"
configuration="${CARDDECK_CONFIGURATION:-release}"
output_root="${CARDDECK_BUILD_DIR:-$PWD/build}"
mkdir -p "$output_root"
staging=$(mktemp -d "$output_root/.package.XXXXXX")
trap 'rm -rf "$staging"' EXIT
app="$staging/CardDeck.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
binaries=()
for architecture in "${architectures[@]}"; do
    case "$architecture" in
        arm64|x86_64) ;;
        *) echo "Unsupported macOS architecture: $architecture" >&2; exit 2 ;;
    esac
    options=(--triple "${architecture}-apple-macosx14.0" -c "$configuration" --product CardDeck)
    swift build "${options[@]}"
    products=$(swift build "${options[@]}" --show-bin-path)
    binaries+=("$products/CardDeck")
    for bundle in "$products"/*.bundle; do
        [[ ! -d "$bundle" ]] || ditto "$bundle" "$app/Contents/Resources/$(basename "$bundle")"
    done
done
if [[ "${#binaries[@]}" -eq 1 ]]; then
    cp "${binaries[0]}" "$app/Contents/MacOS/CardDeck"
else
    lipo -create "${binaries[@]}" -output "$app/Contents/MacOS/CardDeck"
fi
cp Resources/Info.plist "$app/Contents/Info.plist"
cp Resources/CardDeck.icns Resources/SwiftTerm-LICENSE.txt "$app/Contents/Resources/"
cp LICENSE "$app/Contents/Resources/LICENSE.txt"
plutil -lint "$app/Contents/Info.plist" >/dev/null
sign_identity="${CARDDECK_SIGN_IDENTITY:-}"
if [[ -z "$sign_identity" ]]; then
    detected=$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(.*\)".*/\1/p' | head -n 1 || true)
    if [[ -n "$detected" ]]; then
        sign_identity="$detected"
    else
        sign_identity="-"
    fi
fi
echo "Signing CardDeck.app with identity: $sign_identity"
codesign --force --deep --sign "$sign_identity" "$app"
codesign --verify --deep --strict "$app"
# Retain a usable previous bundle until compilation and signing succeed.
if [[ -d "$output_root/CardDeck.app" ]]; then
    mv "$output_root/CardDeck.app" "$staging/previous.app"
fi
if ! mv "$app" "$output_root/CardDeck.app"; then
    [[ ! -d "$staging/previous.app" ]] || mv "$staging/previous.app" "$output_root/CardDeck.app"
    exit 1
fi
echo "$output_root/CardDeck.app"
