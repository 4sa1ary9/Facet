import CoreServices
import FacetCore
import Foundation

@MainActor
final class WorkspaceWatcher {
    private let root: URL
    private let changed: (_ reloadImages: Bool) -> Void
    private let recordsChanged: () -> Void
    private let studyChanged: () -> Void
    private var scope: Workspace.WatchScope?
    private var stream: FSEventStreamRef?

    init(root: URL, recordsChanged: @escaping () -> Void = {}, studyChanged: @escaping () -> Void = {},
         changed: @escaping (_ reloadImages: Bool) -> Void) {
        self.root = root
        self.recordsChanged = recordsChanged
        self.studyChanged = studyChanged
        self.changed = changed
    }

    isolated deinit { stop() }

    func watch(_ libraries: [Library]) throws {
        let scope = Workspace.WatchScope(root: root, libraries: libraries)
        guard scope != self.scope else { return }
        let failure = FacetError("无法监听工作区，请手动刷新。")
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let options = UInt32(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents)
        guard let next = FSEventStreamCreate(nil, { _, info, count, paths, flags, _ in
            guard let info else { return }
            let watcher = Unmanaged<WorkspaceWatcher>.fromOpaque(info).takeUnretainedValue()
            let files = unsafeBitCast(paths, to: NSArray.self) as! [String]
            let rescan = (0..<count).contains { flags[$0] & UInt32(kFSEventStreamEventFlagMustScanSubDirs) != 0 }
            MainActor.assumeIsolated {
                guard let scope = watcher.scope else { return }
                if rescan || files.contains(where: scope.includesRecords) { watcher.recordsChanged() }
                if rescan { watcher.changed(true); return }
                var notes = false
                for path in files where scope.includes(path) {
                    if !path.lowercased().hasSuffix(".md") { watcher.changed(true); return }
                    notes = true
                }
                if notes { watcher.changed(false) }
                else if files.contains(where: scope.includesStudy) { watcher.studyChanged() }
            }
        }, &context, scope.paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.6, options)
        else { throw failure }
        FSEventStreamSetDispatchQueue(next, .main)
        guard FSEventStreamStart(next) else {
            FSEventStreamInvalidate(next)
            FSEventStreamRelease(next)
            throw failure
        }
        // 新监听启动后再释放旧监听。清单重载失败时仍能收到原工作区的修正。
        stop()
        self.scope = scope
        stream = next
    }

    private func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }
}
