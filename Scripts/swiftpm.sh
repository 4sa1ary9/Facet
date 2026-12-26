#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"

check_imports() {
    local target=$1 version=$2 imports dependency
    local -a files=("$target")
    shift 2
    if [[ -d "$target" ]]; then files=("$target"/**/*.swift); fi
    imports=$(swiftc -frontend -swift-version "$version" -emit-imported-modules "${files[@]}")
    for dependency in ${(f)imports}; do
        if [[ " $* " != *" $dependency "* ]]; then
            print -u2 "${target:t} 不允许导入 $dependency，请核对 Docs/ARCHITECTURE.md 的依赖方向。"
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
        for unit in App/Sources/FacetCore/**/*.swift; do
            case "$unit" in
                App/Sources/FacetCore/IndexCache.swift) check_imports "$unit" 6 Foundation GRDB NaturalLanguage ;;
                App/Sources/FacetCore/Scheduling.swift) check_imports "$unit" 6 Foundation FSRS ;;
                App/Sources/FacetCore/(AgentPreset|Markdown|Records|Workspace).swift) check_imports "$unit" 6 Foundation Yams ;;
                App/Sources/FacetCore/(AgentProcess|ReadingPlan).swift) check_imports "$unit" 6 Foundation os ;;
                *) check_imports "$unit" 6 Foundation ;;
            esac
        done
        check_imports App/Sources/FacetCLI 6 Foundation FacetCore ArgumentParser MCP
        app_imports=(Foundation Observation SwiftUI AppKit PDFKit FacetCore FloCore FloKit)
        for unit in App/Sources/FacetApp/**/*.swift; do
            case "$unit" in
                App/Sources/FacetApp/Agenda.swift) check_imports "$unit" 6 Foundation Observation Combine EventKit ;;
                App/Sources/FacetApp/ReadingPositions.swift) check_imports "$unit" 6 Foundation ;;
                App/Sources/FacetApp/WorkspaceWatcher.swift) check_imports "$unit" 6 Foundation FacetCore CoreServices ;;
                App/Sources/FacetApp/FacetApp.swift) check_imports "$unit" 6 "${app_imports[@]}" ServiceManagement ;;
                *) check_imports "$unit" 6 "${app_imports[@]}" ;;
            esac
        done
        check_imports App/Vendor/flo-state/Sources/FloCore 5 Foundation JavaScriptCore
        check_imports App/Vendor/flo-state/Sources/FloKit 5 Foundation AppKit Quartz PDFKit WebKit ImageIO UniformTypeIdentifiers CoreText FloCore
        check_imports App/Tests/FacetFixtures 6 Foundation
        check_imports App/Tests/FacetCoreTests 6 Foundation Testing os FacetFixtures FacetCore FSRS
        check_imports App/Tests/FacetAppTests 6 Foundation Testing AppKit PDFKit FacetFixtures FacetApp FacetCore FloCore FloKit
        check_imports App/Tests/FacetCLITests 6 Foundation Testing FacetFixtures FacetCLI ArgumentParser MCP
        if [[ "$sdk" == /Library/Developer/CommandLineTools/* ]]; then
            args+=(--disable-sandbox -Xswiftc -load-plugin-library -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib)
        fi
        ;;
    build) ;;
    *) print -u2 "请指定 build 或 test"; exit 2 ;;
esac
exec swift "$command" "${args[@]}" "$@"
