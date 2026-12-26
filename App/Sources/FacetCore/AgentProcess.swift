import Foundation
import os

package final class ProcessingRun: Sendable {
    package let startedAt = Date()
    static let timeout = 20 * 60
    private struct State {
        var pid: pid_t = 0
        var request: URLSessionDataTask?
        var cancelled = false
        var timedOut = false
        var name: String?
        var deadline = DispatchTime.distantFuture

        func check() throws {
            if cancelled { throw CancellationError() }
            if let name, DispatchTime.now() >= deadline { throw ProcessingRun.timeoutError(name) }
        }

        func checkIdle() throws {
            try check()
            guard pid == 0, request == nil else { throw FacetError("本次任务的 Agent 仍在运行。") }
        }
    }

    private let process = OSAllocatedUnfairLock(initialState: State())
    let sessionsDirectory: URL

    package convenience init() {
        self.init(sessionsDirectory: URL.facetSupportDirectory.appendingPathComponent("sessions", isDirectory: true))
    }

    init(sessionsDirectory: URL) { self.sessionsDirectory = sessionsDirectory }

    static func timeoutError(_ name: String, seconds: Int = timeout) -> FacetError {
        FacetError("\(name) 处理超时（超过 \(seconds / 60) 分钟），请核对是否已有部分生成内容后重试。")
    }

    func beginInvocation(_ name: String) throws {
        try process.withLock {
            try $0.checkIdle()
            guard $0.name == nil else { throw FacetError("本次任务的 Agent 仍在运行。") }
            $0.name = name
            $0.deadline = .now() + .seconds(Self.timeout)
        }
    }

    func endInvocation() {
        process.withLock {
            $0.name = nil
            $0.deadline = .distantFuture
        }
    }

    func checkCancellation() throws { try process.withLock { try $0.check() } }

    func send(_ request: URLRequest) throws -> (Data, Int) {
        let semaphore = DispatchSemaphore(value: 0)
        let result = OSAllocatedUnfairLock<Result<(Data, Int), Error>>(initialState: .failure(URLError(.badServerResponse)))
        let task = URLSession.shared.dataTask(with: request) { data, response, error in
            result.withLock {
                if let error { $0 = .failure(error) }
                else if let data, let http = response as? HTTPURLResponse { $0 = .success((data, http.statusCode)) }
            }
            semaphore.signal()
        }
        let deadline = try process.withLock {
            try $0.checkIdle()
            $0.request = task
            return $0.deadline
        }
        defer { process.withLock { $0.request = nil } }
        task.resume()
        if semaphore.wait(timeout: deadline) == .timedOut { task.cancel() }
        try checkCancellation()
        return try result.withLock { try $0.get() }
    }

    package func cancel() {
        process.withLock {
            $0.cancelled = true
            $0.request?.cancel()
            if $0.pid > 0 { kill(-$0.pid, SIGKILL) }
        }
    }

    package var cancelled: Bool { process.withLock { $0.cancelled } }

    func execute(_ command: AgentCommand, executable: URL, in workspace: URL,
                 timeout: Int = ProcessingRun.timeout, consume: (Data) throws -> Void) throws {
        let input = Pipe(), output = Pipe()
        let writer = input.fileHandleForWriting
        guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else { throw FacetError("准备启动 \(command.name) 时出错，请稍后重试。") }
        var env = ProcessInfo.processInfo.environment
        env.merge(command.environment) { existing, _ in existing }
        env["PATH"] = (env["PATH"] ?? "") + ":" + executable.deletingLastPathComponent().path + ":/opt/homebrew/bin:/usr/local/bin"
        let stderr = try FileHandle(forWritingTo: URL(fileURLWithPath: "/dev/null"))
        let (pid, deadline) = try process.withLock { [env] state in
            try state.checkIdle()
            state.timedOut = false
            state.pid = try Self.spawnAgent(executable: executable.path, arguments: command.arguments,
                environment: env, cwd: workspace.path, stdio: [input.fileHandleForReading, output.fileHandleForWriting, stderr])
            return (state.pid, min(state.deadline, .now() + .seconds(timeout)))
        }
        // 全局并发队列会被同时等待 Agent 的线程占满，超时和写入各用独立的串行队列。
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "facet.agent-timeout"))
        timer.schedule(deadline: deadline)
        timer.setEventHandler { [process] in
            process.withLock {
                if $0.pid == pid {
                    $0.timedOut = true
                    kill(-pid, SIGKILL)
                }
            }
        }
        timer.resume()
        defer {
            timer.cancel()
            process.withLock { $0.pid = 0 }
        }
        let inputFailed = OSAllocatedUnfairLock(initialState: false)
        let group = DispatchGroup()
        let status: Int32
        do {
            try input.fileHandleForReading.close()
            try output.fileHandleForWriting.close()
            DispatchQueue(label: "facet.agent-input").async(group: group) {
                defer { try? writer.close() }
                do { try writer.write(contentsOf: Data(command.request.utf8)) }
                catch { inputFailed.withLock { $0 = true } }
            }
            try Self.readLines(output.fileHandleForReading, consume: consume)
            group.wait()
            status = try Self.waitForAgent(pid)
        } catch {
            kill(-pid, SIGKILL)
            _ = try? Self.waitForAgent(pid)
            group.wait()
            throw error
        }
        try checkCancellation()
        if process.withLock({ $0.timedOut }) {
            throw Self.timeoutError(command.name, seconds: timeout)
        }
        guard status == 0 else { throw FacetError("\(command.name) 异常退出（退出码 \(status)），请检查登录状态与网络后重试。") }
        guard !inputFailed.withLock({ $0 }) else { throw FacetError("无法向 \(command.name) 传递记录内容，请稍后重试。") }
    }

    private static func spawnAgent(
        executable: String, arguments: [String], environment: [String: String], cwd: String,
        stdio: [FileHandle]
    ) throws -> pid_t {
        func check(_ status: Int32) throws {
            guard status == 0 else {
                throw FacetError("无法启动 Agent（\(executable)：\(String(cString: strerror(status)))），请检查安装路径和权限后重试。")
            }
        }

        var attributes: posix_spawnattr_t?
        try check(posix_spawnattr_init(&attributes))
        defer { posix_spawnattr_destroy(&attributes) }
        let flags = POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF
            | POSIX_SPAWN_SETPGROUP
        try check(posix_spawnattr_setflags(&attributes, Int16(flags)))
        try check(posix_spawnattr_setpgroup(&attributes, 0))
        var signals: sigset_t = 0
        sigemptyset(&signals)
        try check(posix_spawnattr_setsigmask(&attributes, &signals))
        sigaddset(&signals, SIGTERM)
        sigaddset(&signals, SIGINT)
        try check(posix_spawnattr_setsigdefault(&attributes, &signals))

        var files: posix_spawn_file_actions_t?
        try check(posix_spawn_file_actions_init(&files))
        defer { posix_spawn_file_actions_destroy(&files) }
        if #available(macOS 26.0, *) {
            try check(posix_spawn_file_actions_addchdir(&files, cwd))
        } else {
            try check(posix_spawn_file_actions_addchdir_np(&files, cwd))
        }
        for (fd, handle) in stdio.enumerated() {
            try check(posix_spawn_file_actions_adddup2(&files, handle.fileDescriptor, Int32(fd)))
        }

        var argv = ([executable] + arguments).map { strdup($0) }
        var envp = environment.map { strdup("\($0.key)=\($0.value)") }
        defer {
            for argument in argv { free(argument) }
            for variable in envp { free(variable) }
        }
        if argv.contains(nil) || envp.contains(nil) { try check(ENOMEM) }
        argv.append(nil)
        envp.append(nil)
        var pid: pid_t = 0
        try check(posix_spawn(&pid, executable, &files, &attributes, &argv, &envp))
        return pid
    }

    private static func waitForAgent(_ pid: pid_t) throws -> Int32 {
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1 {
            if errno != EINTR { throw FacetError("等待 Agent 结束时出错，请核对后重试。") }
        }
        let signal = status & 0x7f
        return signal == 0 ? (status >> 8) & 0xff : 128 + signal
    }

    private static func readLines(_ handle: FileHandle, consume: (Data) throws -> Void) throws {
        var bytes = [UInt8](repeating: 0, count: 32_768)
        var line = Data()
        while true {
            let count = bytes.withUnsafeMutableBytes { read(handle.fileDescriptor, $0.baseAddress, $0.count) }
            if count == 0 { break }
            if count == -1 {
                if errno == EINTR { continue }
                throw FacetError("读取 Agent 输出时出错，请核对后重试。")
            }
            var start = 0
            while let end = bytes[start..<count].firstIndex(of: 10) {
                line.append(contentsOf: bytes[start...end])
                try consume(line)
                line.removeAll(keepingCapacity: true)
                start = end + 1
            }
            line.append(contentsOf: bytes[start..<count])
        }
        if !line.isEmpty { try consume(line) }
    }
}
