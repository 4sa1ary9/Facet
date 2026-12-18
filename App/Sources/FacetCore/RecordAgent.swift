import Foundation
import os

package enum RecordAgent: String, CaseIterable, Sendable {
    case claude, codex

    package var name: String { self == .claude ? "Claude Code" : "Codex" }

    var executable: URL? {
        let env = ProcessInfo.processInfo.environment
        for directory in (env["PATH"] ?? "").split(separator: ":") where directory.hasPrefix("/") {
            let path = directory + "/" + rawValue
            if FileManager.default.isExecutableFile(atPath: path) { return URL(fileURLWithPath: path) }
        }
        // 从访达启动时没有用户的 shell PATH。
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/zsh")
        shell.arguments = ["-lc", #"command -v -- "$1""#, "facet", rawValue]
        let output = Pipe()
        shell.standardOutput = output
        shell.standardError = FileHandle.nullDevice
        guard (try? shell.run()) != nil else { return nil }
        let path = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        shell.waitUntilExit()
        guard path.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: path) else { return nil }
        return URL(fileURLWithPath: path)
    }

    func arguments(writable: Bool, localReading: Bool) -> [String] {
        switch self {
        case .claude:
            // 写入时只放行 defuddle 这一条命令，用来按库规则抓网页归档 raw。
            let tools = localReading ? "Read,Glob,Grep" : "Read,Glob,Grep,Skill,WebFetch,WebSearch" + (writable ? ",Edit,Write" : "")
            return ["-p", "--output-format", "stream-json", "--verbose", "--strict-mcp-config", "--permission-mode", "dontAsk",
                    "--tools", tools + (writable ? ",Bash" : ""), "--allowedTools", tools + (writable ? ",Bash(defuddle:*)" : "")]
        case .codex:
            return ["exec", "--json", "--skip-git-repo-check", "--sandbox", writable ? "workspace-write" : "read-only",
                    "-c", "approval_policy=\"never\"", "-c", localReading ? "web_search=\"disabled\"" : "web_search=\"live\"",
                    "-c", "sandbox_workspace_write.network_access=\(writable)", "-"]
        }
    }
}

package struct AgentReply: Decodable {
    let path, reason, title, body: String?
    package struct Pick: Decodable, Sendable { let path, reason: String? }
    let picks: [Pick]?
}

private struct FinalReply {
    var text: String?
    var final = false

    mutating func consume(_ line: Data, agent: RecordAgent) throws {
        guard let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let type = event["type"] as? String else { return }
        switch agent {
        case .claude:
            if type == "result" {
                guard event["is_error"] as? Bool != true else { throw FacetError("Claude Code 未能完成处理，请检查登录状态、额度或网络后重新投递。") }
                text = event["result"] as? String
            }
        case .codex:
            if type == "turn.failed" { throw FacetError("Codex 未能完成处理，请检查登录状态、额度或网络后重新投递。") }
            guard type == "item.completed", let item = event["item"] as? [String: Any],
                  item["type"] as? String == "agent_message" else { return }
            let phase = item["phase"] as? String
            if phase == "final_answer" || (phase == nil && !final) {
                final = phase == "final_answer"
                text = item["text"] as? String
            }
        }
    }
}

package final class ProcessingRun: Sendable {
    private let process = OSAllocatedUnfairLock(initialState: (pid: pid_t(0), cancelled: false, timedOut: false))
    package init() {}

    package func cancel() {
        process.withLock {
            $0.cancelled = true
            if $0.pid > 0 { kill(-$0.pid, SIGKILL) }
        }
    }

    package var cancelled: Bool { process.withLock { $0.cancelled } }

    func invoke(_ agent: RecordAgent, executable: URL, workspace: URL, prompt: String, writable: Bool,
                localReading: Bool = false) throws -> AgentReply {
        let input = Pipe(), output = Pipe()
        let writer = input.fileHandleForWriting
        guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else { throw FacetError("准备启动 \(agent.name) 时出错，请稍后重新投递。") }
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = (env["PATH"] ?? "") + ":" + executable.deletingLastPathComponent().path + ":/opt/homebrew/bin:/usr/local/bin"
        let stderr = try FileHandle(forWritingTo: URL(fileURLWithPath: "/dev/null"))
        let pid = try process.withLock { [env] state in
            guard !state.cancelled else { throw CancellationError() }
            state.timedOut = false
            state.pid = try Self.spawnAgent(executable: executable.path, arguments: agent.arguments(writable: writable, localReading: localReading),
                environment: env, cwd: workspace.path, stdio: [input.fileHandleForReading, output.fileHandleForWriting, stderr])
            return state.pid
        }
        let timer = DispatchSource.makeTimerSource(queue: .global())
        timer.schedule(deadline: .now() + 1200)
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
        var reply = FinalReply()
        let status: Int32
        do {
            try input.fileHandleForReading.close()
            try output.fileHandleForWriting.close()
            DispatchQueue.global().async(group: group) {
                defer { try? writer.close() }
                do { try writer.write(contentsOf: Data(prompt.utf8)) }
                catch { inputFailed.withLock { $0 = true } }
            }
            try Self.readLines(output.fileHandleForReading) { try reply.consume($0, agent: agent) }
            group.wait()
            status = try Self.waitForAgent(pid)
        } catch {
            kill(-pid, SIGKILL)
            _ = try? Self.waitForAgent(pid)
            throw error
        }
        if cancelled { throw CancellationError() }
        if process.withLock({ $0.timedOut }) { throw FacetError("\(agent.name) 处理超时（超过 20 分钟），请核对是否已有部分生成内容后再重新投递。") }
        guard status == 0 else { throw FacetError("\(agent.name) 异常退出（退出码 \(status)），请检查登录状态与网络后重新投递。") }
        guard !inputFailed.withLock({ $0 }) else { throw FacetError("无法向 \(agent.name) 传递记录内容，请稍后重新投递。") }
        // 模型常把 JSON 包在代码块或说明文字里，只取第一个 { 到最后一个 }。
        guard let text = reply.text, let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
              let result = try? JSONDecoder().decode(AgentReply.self, from: Data(text[start...end].utf8))
        else { throw FacetError("\(agent.name) 返回的结果格式无效，请核对是否已有部分生成内容后再重新投递。") }
        return result
    }

    private static func spawnAgent(
        executable: String, arguments: [String], environment: [String: String], cwd: String,
        stdio: [FileHandle]
    ) throws -> pid_t {
        func check(_ status: Int32) throws {
            guard status == 0 else {
                throw FacetError("无法启动 Agent（\(executable)：\(String(cString: strerror(status)))），请检查安装路径和权限后重新投递。")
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
            if errno != EINTR { throw FacetError("等待 Agent 结束时出错，请核对后再重新投递。") }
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
                throw FacetError("读取 Agent 输出时出错，请核对后再重新投递。")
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
