#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
configuration=${1:-debug}
args=(--package-path App --sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk -c "$configuration")
swift build "${args[@]}"
bin=$(swift build "${args[@]}" --show-bin-path)
app=build/Facet.app/Contents
mkdir -p "$app/MacOS" "$app/Helpers" "$app/Resources"
cp "$bin/FacetApp" "$app/MacOS/"
cp "$bin/facet" "$app/Helpers/"
cp App/Info.plist "$app/"
cp -R "$bin/GRDB_GRDB.bundle" "$bin/swift-crypto_Crypto.bundle" "$app/Resources/"
codesign --force --sign - "$app/Helpers/facet"
codesign --force --sign - build/Facet.app
echo "$PWD/build/Facet.app"
