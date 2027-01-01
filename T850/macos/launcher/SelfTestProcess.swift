import Foundation
import Darwin

enum SelfTestProcess {
    private final class Box<T> {
        private let lock = NSLock()
        private var value: T
        init(_ value: T) { self.value = value }
        func withLock<R>(_ body: (inout T) -> R) -> R {
            lock.lock()
            defer { lock.unlock() }
            return body(&value)
        }
    }

    static func runSync(_ spec: CommandSpec, timeout: TimeInterval = 30, environment: [String: String]? = nil) -> (code: Int32, output: String) {
        let runner = ProcessRunner()
        let output = Box("")
        let codeBox = Box<Int32>(-999)
        let semaphore = DispatchSemaphore(value: 0)
        runner.onOutput = { text in output.withLock { $0 += text } }
        runner.onExit = { code in
            codeBox.withLock { $0 = code }
            semaphore.signal()
        }
        do {
            try runner.start(executablePath: spec.executablePath, arguments: spec.arguments, workingDirectory: spec.workingDirectory, environment: environment)
        } catch {
            return (-998, "start failed: \(error)")
        }
        _ = semaphore.wait(timeout: .now() + timeout)
        return (codeBox.withLock { $0 }, output.withLock { $0 })
    }

    static func writeScript(_ url: URL, _ body: String) {
        SelfTest.touch(url, body, executable: true)
    }

    static func runBuildAndProcessTests(_ log: TestLog, tempRoot: URL) {
        let root = tempRoot.appendingPathComponent("process")
        let sourceRoot = root.appendingPathComponent("Fake Source Tree")
        let macScript = sourceRoot.appendingPathComponent("scripts/macos/BuildMacRelease.sh")
        let iosScript = sourceRoot.appendingPathComponent("scripts/ios/BuildIOS.sh")
        let sceneCatalog = sourceRoot.appendingPathComponent("scripts/scenes.json")
        SelfTest.touch(sourceRoot.appendingPathComponent("T850.sln"), "")
        SelfTest.touch(sceneCatalog, "{}\n")
        writeScript(macScript, """
        #!/usr/bin/env bash
        printf 'BUILD-MAC %s\\n' "$*"
        printf 'PWD=%s\\n' "$PWD"
        if [[ " $* " == *" --clean "* ]]; then printf 'CLEAN=1\\n'; fi
        exit 0
        """)
        writeScript(iosScript, """
        #!/usr/bin/env bash
        printf 'BUILD-IOS %s\\n' "$*"
        printf 'PWD=%s\\n' "$PWD"
        if [[ " $* " == *" --clean "* ]]; then printf 'CLEAN=1\\n'; fi
        exit 0
        """)
        let source = SourceContext(sourceRoot: sourceRoot)

        let macBuild = Commands.buildCommand(context: source, platform: .macOS, configuration: .release, rebuild: false)
        let macResult = runSync(macBuild)
        log.equal("proc.build.mac.exit", macResult.code, 0)
        log.contains("proc.build.mac.args", macResult.output, "BUILD-MAC --configuration Release")
        log.check("proc.build.mac.pwd", macResult.output.contains("PWD=") && macResult.output.contains("Fake Source Tree"),
                  "output \(macResult.output) missing working directory")
        log.lacks("proc.build.mac.noClean", macResult.output, "CLEAN=1")

        let macRebuild = Commands.buildCommand(context: source, platform: .macOS, configuration: .debug, rebuild: true)
        let macRebuildResult = runSync(macRebuild)
        log.equal("proc.rebuild.mac.exit", macRebuildResult.code, 0)
        log.contains("proc.rebuild.mac.args", macRebuildResult.output, "BUILD-MAC --configuration Debug --clean")
        log.contains("proc.rebuild.mac.clean", macRebuildResult.output, "CLEAN=1")

        let iosBuild = Commands.buildCommand(context: source, platform: .simulator, configuration: .release, rebuild: false)
        let iosResult = runSync(iosBuild)
        log.equal("proc.build.ios.exit", iosResult.code, 0)
        log.contains("proc.build.ios.args", iosResult.output, "BUILD-IOS --configuration Release --simulator-only")
        let iosRebuild = Commands.buildCommand(context: source, platform: .simulator, configuration: .debug, rebuild: true)
        let iosRebuildResult = runSync(iosRebuild)
        log.equal("proc.rebuild.ios.exit", iosRebuildResult.code, 0)
        log.contains("proc.rebuild.ios.args", iosRebuildResult.output, "BUILD-IOS --configuration Debug --simulator-only --clean")

        // Live output arrives while the process is still running.
        let liveScript = root.appendingPathComponent("live.sh")
        writeScript(liveScript, """
        #!/usr/bin/env bash
        printf 'first\\n'
        sleep 0.4
        printf 'second\\n'
        exit 0
        """)
        do {
            let runner = ProcessRunner()
            let output = Box("")
            let firstSem = DispatchSemaphore(value: 0)
            let exitSem = DispatchSemaphore(value: 0)
            let sawRunning = Box(false)
            let signalled = Box(false)
            let exitCode = Box<Int32>(-999)
            runner.onOutput = { text in
                output.withLock { $0 += text }
                let hasFirst = output.withLock { $0.contains("first") }
                if hasFirst {
                    let shouldSignal = signalled.withLock { value -> Bool in
                        if value { return false }
                        value = true
                        return true
                    }
                    if shouldSignal {
                        sawRunning.withLock { $0 = runner.isRunning }
                        firstSem.signal()
                    }
                }
            }
            runner.onExit = { code in
                exitCode.withLock { $0 = code }
                exitSem.signal()
            }
            try runner.start(executablePath: liveScript.path, arguments: [], workingDirectory: root)
            let firstWait = firstSem.wait(timeout: .now() + 30)
            log.check("proc.live.firstArrived", firstWait == .success, "no first output line")
            log.check("proc.live.runningDuringFirst", sawRunning.withLock { $0 }, "process was not running when first line arrived")
            _ = exitSem.wait(timeout: .now() + 30)
            log.equal("proc.live.exit", exitCode.withLock { $0 }, 0)
            log.contains("proc.live.second", output.withLock { $0 }, "second")
        } catch {
            log.check("proc.live.start", false, "\(error)")
        }

        let spacedProgram = root.appendingPathComponent("space program.sh")
        writeScript(spacedProgram, """
        #!/usr/bin/env bash
        printf 'space-ok %s\\n' "$*"
        """)
        let spacedNoArgs = runSync(CommandSpec(executablePath: spacedProgram.path, arguments: [], workingDirectory: root, displayPrefix: nil))
        log.equal("proc.spacePath.noArgs.exit", spacedNoArgs.code, 0)
        log.contains("proc.spacePath.noArgs.output", spacedNoArgs.output, "space-ok")
        let spacedWithArgs = runSync(CommandSpec(executablePath: spacedProgram.path, arguments: ["one two"], workingDirectory: root, displayPrefix: nil))
        log.equal("proc.spacePath.args.exit", spacedWithArgs.code, 0)
        log.contains("proc.spacePath.args.output", spacedWithArgs.output, "space-ok one two")

        runEnvironmentTest(log, root: root)
        runLeftoverProgramTest(log, root: root)
        runCancelTest(log, root: root, label: "graceful", synchronous: false)
        runCancelTest(log, root: root, label: "sync", synchronous: true)
        runLeaderGoneCancelTests(log, root: root)
    }

    private static func runEnvironmentTest(_ log: TestLog, root: URL) {
        let brew = root.appendingPathComponent("fake-homebrew/bin")
        let local = root.appendingPathComponent("fake-usr-local/bin")
        SelfTest.makeDir(brew)
        SelfTest.makeDir(local)
        writeScript(brew.appendingPathComponent("cmake"), "#!/usr/bin/env bash\necho fake-cmake\n")
        writeScript(local.appendingPathComponent("ninja"), "#!/usr/bin/env bash\necho fake-ninja\n")
        let base = "/usr/bin:/bin:/usr/sbin:/sbin"
        let script = root.appendingPathComponent("check-path.sh")
        writeScript(script, """
        #!/usr/bin/env bash
        command -v cmake || true
        command -v ninja || true
        printf 'PATH=%s\\n' "$PATH"
        """)
        let env = ["PATH": base, "T850_EXTRA_PATH_DIRS": "\(brew.path):\(local.path)", "HOME": root.path]
        let result = runSync(CommandSpec(executablePath: script.path, arguments: [], workingDirectory: root, displayPrefix: nil), environment: env)
        log.equal("proc.env.exit", result.code, 0)
        log.contains("proc.env.cmake", result.output, brew.appendingPathComponent("cmake").path)
        log.contains("proc.env.ninja", result.output, local.appendingPathComponent("ninja").path)
        log.contains("proc.env.pathEnd", result.output, "PATH=\(base):\(brew.path):\(local.path)")
    }

    private static func runLeftoverProgramTest(_ log: TestLog, root: URL) {
        let script = root.appendingPathComponent("leftover.sh")
        let pidFile = root.appendingPathComponent("leftover-leader.pid")
        writeScript(script, """
        #!/usr/bin/env bash
        printf '%s\\n' "$$" > "$1"
        printf 'built\\n'
        (sleep 12; printf 'late\\n') &
        exit 0
        """)
        let runner = ProcessRunner()
        let output = Box("")
        let sem = DispatchSemaphore(value: 0)
        let code = Box<Int32>(-999)
        let started = Date()
        runner.onOutput = { text in output.withLock { $0 += text } }
        runner.onExit = { c in code.withLock { $0 = c }; sem.signal() }
        do {
            try runner.start(executablePath: script.path, arguments: [pidFile.path], workingDirectory: root)
            let done = sem.wait(timeout: .now() + 30)
            let elapsed = Date().timeIntervalSince(started)
            log.check("proc.leftover.ended", done == .success, "still busy after 30 s")
            log.check("proc.leftover.fast", elapsed < 3, "took \(elapsed) s")
            log.equal("proc.leftover.code", code.withLock { $0 }, 0)
            log.contains("proc.leftover.output", output.withLock { $0 }, "built")
            log.lacks("proc.leftover.noLate", output.withLock { $0 }, "late")
            log.check("proc.leftover.notRunning", !runner.isRunning)
            if let text = try? String(contentsOf: pidFile, encoding: .utf8), let leader = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                log.check("proc.leftover.leaderPid", leader > 0, "bad leader pid \(leader)")
                kill(-leader, SIGKILL)
            }
        } catch {
            log.check("proc.leftover.start", false, "\(error)")
        }
    }

    private static func runLeaderGoneCancelTests(_ log: TestLog, root: URL) {
        // Child ignores SIGTERM while the leader dies on SIGTERM; the delayed
        // SIGKILL must still reach the group after the leader is gone.
        let script = root.appendingPathComponent("cancel-leader-gone.sh")
        writeScript(script, """
        #!/usr/bin/env bash
        (trap '' TERM; for i in $(seq 20); do sleep 1; done) &
        child=$!
        printf '%s\\n' "$child" > "$1"
        printf 'started\\n'
        wait "$child"
        """)
        let pidFile = root.appendingPathComponent("cancel-leader-gone.pid")
        let runner = ProcessRunner()
        let output = Box("")
        let sem = DispatchSemaphore(value: 0)
        runner.onOutput = { text in output.withLock { $0 += text } }
        runner.onExit = { _ in sem.signal() }
        do {
            try runner.start(executablePath: script.path, arguments: [pidFile.path], workingDirectory: root)
            let deadline = Date().addingTimeInterval(30)
            while Date() < deadline && !output.withLock({ $0.contains("started") }) { usleep(20_000) }
            let childPid = waitForChildPid(pidFile, timeout: 30)
            log.check("proc.leaderGone.childPid", childPid != nil, "child pid missing")
            runner.cancelGracefully(grace: 0.8)
            let exited = sem.wait(timeout: .now() + 30)
            log.check("proc.leaderGone.exited", exited == .success, "runner did not finish")
            if let childPid {
                var alive = true
                let childDeadline = Date().addingTimeInterval(30)
                while Date() < childDeadline {
                    alive = pidAlive(childPid)
                    if !alive { break }
                    usleep(30_000)
                }
                log.check("proc.leaderGone.childKilled", !alive, "child \(childPid) still alive")
            }
        } catch {
            log.check("proc.leaderGone.start", false, "\(error)")
        }

        // Leader exits before cancel is called: SIGKILL must still reach the
        // group that the child keeps alive.
        let script2 = root.appendingPathComponent("cancel-after-leader.sh")
        writeScript(script2, """
        #!/usr/bin/env bash
        printf '%s\\n' "$$" > "$1"
        (trap '' TERM; sleep 20) &
        printf '%s\\n' "$!" > "$2"
        printf 'started\\n'
        exit 0
        """)
        let leaderFile = root.appendingPathComponent("cancel-after-leader.pid")
        let childFile = root.appendingPathComponent("cancel-after-child.pid")
        let runner2 = ProcessRunner()
        let sem2 = DispatchSemaphore(value: 0)
        runner2.onExit = { _ in sem2.signal() }
        do {
            try runner2.start(executablePath: script2.path, arguments: [leaderFile.path, childFile.path], workingDirectory: root)
            let exited = sem2.wait(timeout: .now() + 30)
            log.check("proc.cancelAfter.exited", exited == .success, "leader did not finish promptly")
            let childPid = waitForChildPid(childFile, timeout: 30)
            log.check("proc.cancelAfter.childPid", childPid != nil, "child pid missing")
            runner2.cancelGracefully(grace: 0.7)
            if let childPid {
                var alive = true
                let childDeadline = Date().addingTimeInterval(30)
                while Date() < childDeadline {
                    alive = pidAlive(childPid)
                    if !alive { break }
                    usleep(30_000)
                }
                log.check("proc.cancelAfter.childKilled", !alive, "child \(childPid) still alive")
            }
            if let text = try? String(contentsOf: leaderFile, encoding: .utf8), let leader = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                kill(-leader, SIGKILL)
            }
        } catch {
            log.check("proc.cancelAfter.start", false, "\(error)")
        }
    }

    private static func waitForChildPid(_ file: URL, timeout: TimeInterval) -> pid_t? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let text = try? String(contentsOf: file, encoding: .utf8),
               let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                return pid
            }
            usleep(20_000)
        }
        return nil
    }

    private static func pidAlive(_ pid: pid_t) -> Bool {
        if pid <= 0 { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    private static func runCancelTest(_ log: TestLog, root: URL, label: String, synchronous: Bool) {
        let script = root.appendingPathComponent("cancel-\(label).sh")
        writeScript(script, """
        #!/usr/bin/env bash
        trap 'printf "term\\n"; exit 143' TERM
        printf 'started\\n'
        sleep 30 &
        child=$!
        printf '%s\\n' "$child" > "$1"
        wait "$child"
        """)
        let pidFile = root.appendingPathComponent("child-\(label).pid")
        let runner = ProcessRunner()
        let output = Box("")
        let exitSem = DispatchSemaphore(value: 0)
        let exitCode = Box<Int32>(-999)
        runner.onOutput = { text in output.withLock { $0 += text } }
        runner.onExit = { code in
            exitCode.withLock { $0 = code }
            exitSem.signal()
        }
        do {
            try runner.start(executablePath: script.path, arguments: [pidFile.path], workingDirectory: root)
            let deadline = Date().addingTimeInterval(30)
            while Date() < deadline && !output.withLock({ $0.contains("started") }) {
                usleep(20_000)
            }
            log.check("proc.cancel.\(label).started", output.withLock { $0.contains("started") }, "script did not start")
            let childPid = waitForChildPid(pidFile, timeout: 30)
            log.check("proc.cancel.\(label).childPid", childPid != nil, "child pid file missing")
            if synchronous {
                runner.cancelSynchronously(grace: 1.0)
            } else {
                runner.cancelGracefully(grace: 1.0)
            }
            let waitResult = exitSem.wait(timeout: .now() + 30)
            log.check("proc.cancel.\(label).exited", waitResult == .success, "runner did not exit after cancel")
            log.check("proc.cancel.\(label).wasCancelled", runner.wasCancelled)
            log.check("proc.cancel.\(label).exitNonZero", exitCode.withLock { $0 } != 0, "exit code \(exitCode.withLock { $0 })")
            log.check("proc.cancel.\(label).notRunning", !runner.isRunning)
            if let childPid {
                var alive = true
                let childDeadline = Date().addingTimeInterval(30)
                while Date() < childDeadline {
                    alive = pidAlive(childPid)
                    if !alive { break }
                    usleep(30_000)
                }
                log.check("proc.cancel.\(label).childGroupKilled", !alive, "child pid \(childPid) still alive")
            }
        } catch {
            log.check("proc.cancel.\(label).start", false, "\(error)")
        }
    }

    static func runLaunchMonitorTest(_ log: TestLog, tempRoot: URL) {
        let monitor = LaunchMonitor(logName: "selftest-quick-exit")
        let spec = CommandSpec(executablePath: "/bin/bash",
                               arguments: ["-c", "printf 'boom\\n' >&2; exit 7"],
                               workingDirectory: tempRoot, displayPrefix: nil)
        let sem = DispatchSemaphore(value: 0)
        let codeBox = Box<Int32>(-999)
        let tailBox = Box<[String]>([])
        let elapsedBox = Box<TimeInterval>(99)
        monitor.onExit = { code, tail, elapsed, _ in
            codeBox.withLock { $0 = code }
            tailBox.withLock { $0 = tail }
            elapsedBox.withLock { $0 = elapsed }
            sem.signal()
        }
        do {
            try monitor.start(spec)
            let waitResult = sem.wait(timeout: .now() + 30)
            log.check("monitor.exit", waitResult == .success, "monitor did not report exit")
            log.equal("monitor.code", codeBox.withLock { $0 }, 7)
            log.check("monitor.quick", RunExit.isQuickExit(elapsedBox.withLock { $0 }), "elapsed \(elapsedBox.withLock { $0 })")
            log.check("monitor.tail", tailBox.withLock { $0 }.joined(separator: "\n").contains("boom"), "tail \(tailBox.withLock { $0 })")

            // Fake coverage: a real quick process exiting 0 with no output
            // produces the Gatekeeper/translocation help.
            let zeroMonitor = LaunchMonitor(logName: "selftest-quick-zero")
            let zeroSpec = CommandSpec(executablePath: "/bin/bash", arguments: ["-c", "exit 0"],
                                       workingDirectory: tempRoot, displayPrefix: nil)
            let zeroSem = DispatchSemaphore(value: 0)
            let zeroCode = Box<Int32>(-999)
            let zeroTail = Box<[String]>([])
            let zeroElapsed = Box<TimeInterval>(99)
            zeroMonitor.onExit = { code, tail, elapsed, _ in
                zeroCode.withLock { $0 = code }
                zeroTail.withLock { $0 = tail }
                zeroElapsed.withLock { $0 = elapsed }
                zeroSem.signal()
            }
            try zeroMonitor.start(zeroSpec)
            let zeroWait = zeroSem.wait(timeout: .now() + 30)
            log.check("monitor.zero.exit", zeroWait == .success, "monitor did not report exit")
            log.equal("monitor.zero.code", zeroCode.withLock { $0 }, 0)
            let zeroReport = RunExit.report(targetName: "DayScene", code: zeroCode.withLock { $0 },
                                            tail: zeroTail.withLock { $0 }, elapsed: zeroElapsed.withLock { $0 })
            log.contains("monitor.zero.gatekeeper", zeroReport.message ?? "", "Open Anyway")
            log.check("monitor.zero.notError", !zeroReport.isError)

            // Plain values: uncaught signal gives 128+n (SIGABRT 6 -> 134).
            // Do not really abort: SIGABRT makes macOS write crash reports
            // (and can show "bash quit unexpectedly").
            let abortCode = ProcessExitStatus.normalized(reason: .uncaughtSignal, status: 6)
            log.equal("processexit.sigabrt.normalized", abortCode, 134)
            log.equal("processexit.sigkill.normalized", ProcessExitStatus.normalized(reason: .uncaughtSignal, status: 9), 137)
            log.equal("processexit.sigterm.normalized", ProcessExitStatus.normalized(reason: .uncaughtSignal, status: 15), 143)
            log.equal("processexit.exit134.normalized", ProcessExitStatus.normalized(reason: .exit, status: 134), 134)
            let abortReport = RunExit.report(targetName: "DayScene", code: abortCode, tail: ["abort"], elapsed: 5)
            log.contains("monitor.abort.message", abortReport.message ?? "", "DayScene crashed (SIGABRT, signal 6).")
            log.contains("monitor.abort.tail", abortReport.message ?? "", "abort")
            log.lacks("monitor.abort.noGatekeeper", abortReport.message ?? "", "Open Anyway")
            log.check("monitor.abort.isError", abortReport.isError)

            // One real signal test uses SIGKILL (no crash report).
            let killSpec = CommandSpec(executablePath: "/bin/bash",
                                       arguments: ["-c", "printf 'killed\\n' >&2; kill -9 $$"],
                                       workingDirectory: tempRoot, displayPrefix: nil)
            if let result = runMonitor(killSpec, name: "selftest-kill") {
                log.equal("monitor.kill.code", result.code, 137)
                let report = RunExit.report(targetName: "DayScene", code: result.code, tail: result.tail, elapsed: result.elapsed)
                log.contains("monitor.kill.message", report.message ?? "", "DayScene crashed (SIGKILL, signal 9).")
                log.contains("monitor.kill.gatekeeper", report.message ?? "", "Open Anyway")
            } else {
                log.check("monitor.kill.exit", false, "no exit report")
            }

            // Programs started through T850.sh keep the 128+n exit code.
            let t850 = tempRoot.appendingPathComponent("fake-T850.sh")
            SelfTest.touch(t850, "#!/usr/bin/env bash\nprintf 'wrapper 137\\n' >&2\nexit 137\n", executable: true)
            let wrapperSpec = CommandSpec(executablePath: t850.path, arguments: [], workingDirectory: tempRoot, displayPrefix: nil)
            if let result = runMonitor(wrapperSpec, name: "selftest-wrapper-137") {
                log.equal("monitor.wrapper137.code", result.code, 137)
                let report = RunExit.report(targetName: "DayScene", code: result.code, tail: result.tail, elapsed: result.elapsed)
                log.contains("monitor.wrapper137.message", report.message ?? "", "DayScene crashed (SIGKILL, signal 9).")
                log.contains("monitor.wrapper137.gatekeeper", report.message ?? "", "Open Anyway")
            } else {
                log.check("monitor.wrapper137.exit", false, "no exit report")
            }
        } catch {
            log.check("monitor.start", false, "\(error)")
        }
    }

    private static func runMonitor(_ spec: CommandSpec, name: String) -> (code: Int32, tail: [String], elapsed: TimeInterval)? {
        let monitor = LaunchMonitor(logName: name)
        let sem = DispatchSemaphore(value: 0)
        let code = Box<Int32>(-999)
        let tail = Box<[String]>([])
        let elapsed = Box<TimeInterval>(99)
        monitor.onExit = { c, t, e, _ in
            code.withLock { $0 = c }
            tail.withLock { $0 = t }
            elapsed.withLock { $0 = e }
            sem.signal()
        }
        do {
            try monitor.start(spec)
            guard sem.wait(timeout: .now() + 30) == .success else { return nil }
            return (code.withLock { $0 }, tail.withLock { $0 }, elapsed.withLock { $0 })
        } catch {
            return nil
        }
    }
}
