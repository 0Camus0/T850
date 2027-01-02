import Foundation
import Darwin

/// Exit normalization: Foundation puts the signal number in terminationStatus
/// when terminationReason is .uncaughtSignal. Report shell-style 128+n codes so
/// a direct DayScene crash and a program started through T850.sh agree
/// (SIGABRT 6 -> 134, SIGKILL 9 -> 137, SIGTERM 15 -> 143).
enum ProcessExitStatus {
    static func normalized(reason: Process.TerminationReason, status: Int32) -> Int32 {
        reason == .uncaughtSignal ? 128 + status : status
    }

    static func normalized(_ process: Process) -> Int32 {
        normalized(reason: process.terminationReason, status: process.terminationStatus)
    }
}

/// Appends the Homebrew prefixes at the end of PATH when they exist, so a
/// Finder-started app (PATH=/usr/bin:/bin:/usr/sbin:/sbin) can find tools.
enum ToolPaths {
    static let defaultExtraDirs = ["/opt/homebrew/bin", "/usr/local/bin"]

    static func extraDirs(environment: [String: String]) -> [String] {
        if let override = environment["T850_EXTRA_PATH_DIRS"], !override.isEmpty {
            return override.split(separator: ":", omittingEmptySubsequences: true).map(String.init)
        }
        return defaultExtraDirs
    }

    static func appendedPath(_ path: String, extraDirs: [String], directoryExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0, isDirectory: nil) }) -> String {
        var entries = path.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        for dir in extraDirs where directoryExists(dir) && !entries.contains(dir) {
            entries.append(dir)
        }
        return entries.joined(separator: ":")
    }

    static func environment(_ base: [String: String]) -> [String: String] {
        var env = base
        let path = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        env["PATH"] = appendedPath(path, extraDirs: extraDirs(environment: env))
        return env
    }
}

/// Runs a short command (build, asset download, Simulator launch) in its own
/// process group, streams combined stdout/stderr, and can stop the whole group
/// (SIGTERM, then SIGKILL) so no child build process is left behind.
///
/// The pipe is read with non-blocking poll(). When the process itself has
/// ended, whatever is in the pipe now is emitted and reading stops, even if a
/// background child still holds the write end open.
final class ProcessRunner {
    private let ioQueue = DispatchQueue(label: "com.t850.launcher.process")
    private let lock = NSLock()
    private var process: Process?
    private var pipe: Pipe?
    private var _running = false
    private var _cancelled = false
    private var processGroupID: pid_t = 0
    private var terminated = false
    private var exitStatus: Int32 = 0

    var onOutput: ((String) -> Void)?
    var onExit: ((Int32) -> Void)?

    var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _running
    }

    var wasCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _cancelled
    }

    func start(executablePath: String, arguments: [String], workingDirectory: URL?, environment: [String: String]? = nil) throws {
        let process = Process()
        // perl's setpgrp makes the child its own process-group leader; it then
        // execs the real program with the same pid, so kill(-pid, ...) reaches
        // bash, cmake, ninja, compilers and python download workers alike.
        process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        process.arguments = ["-e", "setpgrp(0, 0); exec { $ARGV[0] } @ARGV or exit 127;", executablePath] + arguments
        process.currentDirectoryURL = workingDirectory
        var env = ProcessInfo.processInfo.environment
        if let environment {
            for (key, value) in environment { env[key] = value }
        }
        process.environment = ToolPaths.environment(env)
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice

        process.terminationHandler = { [weak self] proc in
            guard let self else { return }
            self.lock.lock()
            self.terminated = true
            self.exitStatus = ProcessExitStatus.normalized(proc)
            self.lock.unlock()
        }
        lock.lock()
        self.process = process
        self.pipe = pipe
        self._running = true
        self._cancelled = false
        self.processGroupID = 0
        self.terminated = false
        self.exitStatus = 0
        lock.unlock()
        do {
            try process.run()
        } catch {
            try? pipe.fileHandleForReading.close()
            try? pipe.fileHandleForWriting.close()
            lock.lock()
            self.process = nil
            self.pipe = nil
            self._running = false
            lock.unlock()
            throw error
        }
        let groupID = process.processIdentifier
        lock.lock()
        self.processGroupID = groupID
        lock.unlock()
        // The child owns the write end now; closing ours lets a normal direct
        // child reach EOF while background children may still keep it open.
        try? pipe.fileHandleForWriting.close()
        ioQueue.async { [weak self] in
            self?.readLoop(pipe: pipe)
        }
    }

    private func isTerminated() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return terminated
    }

    private static func decodeChunk(_ data: Data, pending: inout Data, emit: (String) -> Void) {
        pending.append(data)
        while !pending.isEmpty {
            if let text = String(data: pending, encoding: .utf8) {
                emit(text)
                pending.removeAll()
                return
            }
            var cut = pending.count - 1
            var emitted = false
            while cut > 0 {
                if let text = String(data: pending.prefix(cut), encoding: .utf8) {
                    emit(text)
                    pending.removeFirst(cut)
                    emitted = true
                    break
                }
                cut -= 1
            }
            if !emitted {
                emit(String(decoding: pending.prefix(1), as: UTF8.self))
                pending.removeFirst()
            }
        }
    }

    private func readLoop(pipe: Pipe) {
        let handle = pipe.fileHandleForReading
        let fd = handle.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }
        var pending = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        var eof = false

        func drain() {
            while !eof {
                let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
                if n > 0 {
                    ProcessRunner.decodeChunk(Data(buffer[0..<n]), pending: &pending) { [weak self] text in
                        if !text.isEmpty { self?.onOutput?(text) }
                    }
                } else if n == 0 {
                    eof = true
                } else if errno == EINTR {
                    continue
                } else {
                    break // EAGAIN / EWOULDBLOCK / error: nothing more now
                }
            }
        }

        while true {
            if isTerminated() {
                if !eof { drain() }
                break
            }
            if eof {
                usleep(10_000)
                continue
            }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let rc = poll(&pfd, 1, 20)
            if rc > 0 { drain() }
        }
        if !pending.isEmpty {
            let text = String(decoding: pending, as: UTF8.self)
            if !text.isEmpty { onOutput?(text) }
        }
        try? handle.close()
        lock.lock()
        let code = exitStatus
        _running = false
        self.process = nil
        self.pipe = nil
        lock.unlock()
        onExit?(code)
    }

    /// Graceful stop used by CANCEL buttons: SIGTERM the group, SIGKILL after
    /// `grace`. The group is signalled even when its leader has already gone.
    func cancelGracefully(grace: TimeInterval = 2.0) {
        lock.lock()
        _cancelled = true
        let pid = processGroupID
        lock.unlock()
        guard pid > 0 else { return }
        kill(-pid, SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + grace) {
            kill(-pid, SIGKILL)
        }
    }

    /// Blocking stop used when the window closes during a build/download.
    func cancelSynchronously(grace: TimeInterval = 1.5) {
        lock.lock()
        _cancelled = true
        let pid = processGroupID
        lock.unlock()
        guard pid > 0 else { return }
        kill(-pid, SIGTERM)
        let deadline = Date().addingTimeInterval(grace)
        while Date() < deadline {
            lock.lock()
            let alive = process?.isRunning ?? false
            lock.unlock()
            if !alive { break }
            usleep(30_000)
        }
        kill(-pid, SIGKILL)
    }
}

/// Starts a long-running GUI process (DayScene / T8ditor) with stdout+stderr
/// redirected to a temporary file, so the launcher can report a quick exit
/// (Gatekeeper) or a later error with its exit code and last output lines
/// without a pipe that could block the game.
final class LaunchMonitor {
    private let lock = NSLock()
    private let process = Process()
    private let logURL: URL
    private let startedAt = Date()

    var onExit: ((Int32, [String], TimeInterval, [String]) -> Void)?

    init(logName: String) {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("T850Launcher", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        logURL = directory.appendingPathComponent("\(logName)-\(UUID().uuidString).log")
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
    }

    var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return process.isRunning
    }

    var logPath: String { logURL.path }

    func start(_ spec: CommandSpec, environment: [String: String]? = nil) throws {
        let handle = try FileHandle(forWritingTo: logURL)
        process.executableURL = URL(fileURLWithPath: spec.executablePath)
        process.arguments = spec.arguments
        process.currentDirectoryURL = spec.workingDirectory
        var env = ProcessInfo.processInfo.environment
        if let environment {
            for (key, value) in environment { env[key] = value }
        }
        process.environment = ToolPaths.environment(env)
        process.standardOutput = handle
        process.standardError = handle
        process.standardInput = FileHandle.nullDevice
        process.terminationHandler = { [weak self] proc in
            guard let self else { return }
            let code = ProcessExitStatus.normalized(proc)
            let elapsed = Date().timeIntervalSince(self.startedAt)
            try? handle.close()
            let tail = LaunchMonitor.tailLines(of: self.logURL, maxLines: 12)
            let all = LaunchMonitor.tailLines(of: self.logURL, maxLines: 40)
            try? FileManager.default.removeItem(at: self.logURL)
            self.onExit?(code, tail, elapsed, all)
        }
        do {
            try process.run()
        } catch {
            try? handle.close()
            try? FileManager.default.removeItem(at: self.logURL)
            throw error
        }
    }

    private static func tailLines(of url: URL, maxLines: Int) -> [String] {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return [] }
        let text = String(decoding: data, as: UTF8.self)
        let lines = text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }).map { String($0) }
        return Array(lines.suffix(maxLines))
    }
}
