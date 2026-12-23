#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"

configuration=debug
output="$PWD/build/Facet.app"
for argument in "$@"; do
    case "$argument" in
        debug|release) configuration=$argument ;;
        --install) output=/Applications/Facet.app ;;
        *) print -u2 -- "用法：$0 [debug|release] [--install]"; exit 2 ;;
    esac
done

Scripts/swiftpm.sh build -c "$configuration"
bin=$(Scripts/swiftpm.sh build -c "$configuration" --show-bin-path)
mkdir -p "${output:h}"
work=$(mktemp -d "${output:h}/.facet.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
app="$work/Facet.app"
contents="$app/Contents"
mkdir -p "$contents/MacOS" "$contents/Helpers" "$contents/Resources"
cp "$bin/FacetApp" "$contents/MacOS/"
cp "$bin/facet" "$contents/Helpers/"
cp App/Info.plist "$contents/"
cp App/Resources/Facet.icns "$contents/Resources/"
cp -R "$bin/Facet_FloCore.bundle" "$bin/GRDB_GRDB.bundle" "$bin/swift-crypto_Crypto.bundle" "$contents/Resources/"
identity=${FACET_SIGN_IDENTITY:-}
if [[ -z "$identity" ]] && security find-identity -v -p codesigning 2>/dev/null | grep -F '"Caby Local Dev"' >/dev/null; then
    identity="Caby Local Dev"
fi
codesign --force --sign "${identity:--}" "$contents/Helpers/facet"
codesign --force --sign "${identity:--}" "$app"
codesign --verify --strict "$app"

if [[ "$output" == /Applications/Facet.app ]]; then
    bundle_id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$contents/Info.plist")
    swift - "$bundle_id" <<'SWIFT'
import AppKit
let id = CommandLine.arguments[1]
func running() -> [NSRunningApplication] { NSRunningApplication.runningApplications(withBundleIdentifier: id) }
for app in running() { app.terminate() }
let deadline = Date(timeIntervalSinceNow: 5)
while !running().isEmpty && Date() < deadline {
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
}
if !running().isEmpty {
    print("请先保存草稿并退出 Facet，再重新安装。")
    exit(1)
}
SWIFT
fi

register_facet() {
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$output" || return 1
    swift - "$output" <<'SWIFT'
import AppKit
let app = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let workspace = NSWorkspace.shared
workspace.setDefaultApplication(at: app, toOpenURLsWithScheme: "facet") { error in
    guard error == nil, workspace.urlForApplication(toOpen: URL(string: "facet://process")!)?.path == app.path else {
        print(error?.localizedDescription ?? "无法将 facet:// 注册到已安装的 Facet。")
        exit(1)
    }
    exit(0)
}
dispatchMain()
SWIFT
}

if [[ -e "$output" || -L "$output" ]]; then
    mv -- "$output" "$work/previous.app"
fi
if ! mv -- "$app" "$output" || { [[ "$output" == /Applications/Facet.app ]] && ! register_facet; }; then
    trap - EXIT
    print -u2 -- "替换失败，正在回滚。"
    if [[ ! -e "$app" ]]; then mv -- "$output" "$app"; fi
    if [[ -e "$work/previous.app" || -L "$work/previous.app" ]]; then
        mv -- "$work/previous.app" "$output" || { print -u2 -- "旧应用包保留在 $work/previous.app"; exit 1; }
    fi
    rm -rf -- "$work"
    exit 1
fi
print -r -- "$output"
if [[ "$output" == /Applications/Facet.app ]]; then
    open "$output"
fi
