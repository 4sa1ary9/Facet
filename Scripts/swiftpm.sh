#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"

check_imports() {
    local directory=$1 version=$2 imports dependency
    shift 2
    imports=$(swiftc -frontend -swift-version "$version" -emit-imported-modules "$directory"/**/*.swift)
    for dependency in ${(f)imports}; do
        if [[ " $* " != *" $dependency "* ]]; then
            print -u2 "${directory:t} 不允许导入 $dependency，请核对 Docs/ARCHITECTURE.md 的依赖方向。"
            return 1
        fi
    done
}

command=${1:?请指定 build 或 test}
shift
sdk=$(xcrun --sdk macosx26.5 --show-sdk-path)
args=(--package-path App --sdk "$sdk" --explicit-target-dependency-import-check error)
case $command in
    test)
        check_imports App/Sources/FacetCore 6 Foundation os NaturalLanguage GRDB Yams FSRS
        check_imports App/Sources/FacetCLI 6 Foundation FacetCore ArgumentParser MCP
        check_imports App/Sources/FacetApp 6 Foundation Observation SwiftUI AppKit CoreServices EventKit ServiceManagement FacetCore FloCore FloKit
        check_imports App/Vendor/flo-state/Sources/FloCore 5 Foundation JavaScriptCore
        check_imports App/Vendor/flo-state/Sources/FloKit 5 Foundation AppKit Quartz WebKit ImageIO UniformTypeIdentifiers CoreText FloCore
        if [[ "$sdk" == /Library/Developer/CommandLineTools/* ]]; then
            args+=(--disable-sandbox -Xswiftc -load-plugin-library -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib)
        fi
        ;;
    build) ;;
    *) print -u2 "请指定 build 或 test"; exit 2 ;;
esac
exec swift "$command" "${args[@]}" "$@"
