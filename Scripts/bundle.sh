#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
configuration=${1:-debug}
args=(--package-path App --sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk -c "$configuration")
swift build "${args[@]}"
bin=$(swift build "${args[@]}" --show-bin-path)
app=build/Facet.app/Contents
mkdir -p "$app/MacOS" "$app/Helpers" "$app/Resources"
cp "$bin/FacetApp" "$app/MacOS/FacetApp.new"
mv -f "$app/MacOS/FacetApp.new" "$app/MacOS/FacetApp"
cp "$bin/facet" "$app/Helpers/"
cp App/Info.plist "$app/"
cp App/Resources/Facet.icns "$app/Resources/"
cp -R "$bin/Facet_FloCore.bundle" "$bin/GRDB_GRDB.bundle" "$bin/swift-crypto_Crypto.bundle" "$app/Resources/"
identity=${FACET_SIGN_IDENTITY:-}
if [[ -z "$identity" ]] && security find-identity -v -p codesigning 2>/dev/null | grep -F '"Caby Local Dev"' >/dev/null; then
    identity="Caby Local Dev"
fi
codesign --force --sign "${identity:--}" "$app/Helpers/facet"
codesign --force --sign "${identity:--}" build/Facet.app
codesign --verify --strict build/Facet.app
echo "$PWD/build/Facet.app"
