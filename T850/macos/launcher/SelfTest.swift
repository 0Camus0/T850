import Foundation
import Darwin
import AppKit

private final class DummyWindowDelegate: NSObject, NSWindowDelegate {
    var originalShouldCloseCalled = false
    var allowClose = true
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        originalShouldCloseCalled = true
        return allowClose
    }
    func windowDidBecomeMain(_ notification: Notification) {}
}

final class TestLog {
    private(set) var passed = 0
    private(set) var failures: [String] = []

    func check(_ name: String, _ condition: Bool, _ detail: @autoclosure () -> String = "") {
        if condition {
            passed += 1
        } else {
            let extra = detail()
            failures.append(extra.isEmpty ? name : "\(name): \(extra)")
        }
    }

    func equal<T: Equatable>(_ name: String, _ actual: T, _ expected: T) {
        check(name, actual == expected, "got \(actual), want \(expected)")
    }

    func contains(_ name: String, _ text: String, _ needle: String) {
        check(name, text.contains(needle), "missing '\(needle)' in '\(text.prefix(300))'")
    }

    func lacks(_ name: String, _ text: String, _ needle: String) {
        check(name, !text.contains(needle), "unexpected '\(needle)' in '\(text.prefix(300))'")
    }

    func hasPair(_ name: String, _ args: [String], _ flag: String, _ value: String) {
        var found = false
        if args.count >= 2 {
            for i in 0..<(args.count - 1) where args[i] == flag && args[i + 1] == value { found = true; break }
        }
        check(name, found, "args \(args) missing \(flag) \(value)")
    }

    func hasFlag(_ name: String, _ args: [String], _ flag: String) {
        check(name, args.contains(flag), "args \(args) missing \(flag)")
    }

    func lacksFlag(_ name: String, _ args: [String], _ flag: String) {
        check(name, !args.contains(flag), "args \(args) unexpectedly contain \(flag)")
    }
}

enum SelfTest {
    static let fixedTimestamp = "20260101_120000"

    static func touch(_ url: URL, _ contents: String = "", executable: Bool = false) {
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(contents.utf8).write(to: url)
        if executable {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
    }

    static func makeDir(_ url: URL) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    static func makePackageFixture(root: URL, includeDayScene: Bool = true, includeEditor: Bool = true,
                                   includeSceneFiles: Bool = true, includeModel: Bool = true,
                                   t850Executable: Bool = true, withQuakeModel: Bool = false) -> PackageContext {
        let packageDir = root.appendingPathComponent("T850 Package's/T850-macOS-arm64-Release")
        let dataDir = root.appendingPathComponent("home/Library/Application Support/T850/DayScene")
        touch(packageDir.appendingPathComponent("T850.sh"), "#!/usr/bin/env bash\nexit 0\n", executable: t850Executable)
        if includeDayScene { touch(packageDir.appendingPathComponent("DayScene"), "#!/usr/bin/env bash\nexit 0\n", executable: true) }
        if includeEditor { touch(packageDir.appendingPathComponent("T8ditor"), "#!/usr/bin/env bash\nexit 0\n", executable: true) }
        touch(packageDir.appendingPathComponent("config.json"), "{}\n")
        if includeSceneFiles {
            touch(packageDir.appendingPathComponent("Assets/Scenes/Q3/q3dm6_mod_3.t8scene"), "{}\n")
            touch(packageDir.appendingPathComponent("Assets/Scenes/Q3/q3dm6_mod_3_jolt.t8scene"), "{}\n")
            touch(packageDir.appendingPathComponent("Assets/Scenes/Q3/q3dm6.t8q3clip"), "clip\n")
            touch(packageDir.appendingPathComponent("Assets/Scenes/HeightmapExample.t8scene"), "{}\n")
        }
        if includeModel {
            touch(packageDir.appendingPathComponent("Assets/Models/DamagedHelmet.glb"), "glb\n")
        }
        if withQuakeModel {
            touch(dataDir.appendingPathComponent("Assets/Models/Q3/q3dm6.glb"), "glb\n")
        }
        makeDir(packageDir.appendingPathComponent("T850Launcher.app/Contents/MacOS"))
        return PackageContext(appBundle: packageDir.appendingPathComponent("T850Launcher.app"),
                              packageDir: packageDir, dataDir: dataDir)
    }

    static func makeSourceFixture(root: URL) -> SourceContext {
        let sourceRoot = root.appendingPathComponent("T850 Source Tree")
        let fm = FileManager.default
        touch(sourceRoot.appendingPathComponent("T850.sln"), "")
        touch(sourceRoot.appendingPathComponent("scripts/macos/BuildMacRelease.sh"), "#!/usr/bin/env bash\nexit 0\n", executable: true)
        touch(sourceRoot.appendingPathComponent("scripts/ios/BuildIOS.sh"), "#!/usr/bin/env bash\nexit 0\n", executable: true)
        touch(sourceRoot.appendingPathComponent("scripts/ios/RunIOSSimulator.sh"), "#!/usr/bin/env bash\nexit 0\n", executable: true)
        touch(sourceRoot.appendingPathComponent("scripts/scenes.json"), "{}\n")
        touch(sourceRoot.appendingPathComponent("steamdeck/DownloadCloudAssets.py"), "print('stub')\n")
        touch(sourceRoot.appendingPathComponent("Assets/Scenes/Q3/q3dm6_mod_3.t8scene"), "{}\n")
        touch(sourceRoot.appendingPathComponent("Assets/Scenes/Q3/q3dm6_mod_3_jolt.t8scene"), "{}\n")
        touch(sourceRoot.appendingPathComponent("Assets/Scenes/HeightmapExample.t8scene"), "{}\n")
        touch(sourceRoot.appendingPathComponent("Assets/Models/DamagedHelmet.glb"), "glb\n")
        touch(sourceRoot.appendingPathComponent("bin/macOS/Release/DayScene"), "#!/usr/bin/env bash\nexit 0\n", executable: true)
        touch(sourceRoot.appendingPathComponent("bin/macOS/Release/T8ditor"), "#!/usr/bin/env bash\nexit 0\n", executable: true)
        touch(sourceRoot.appendingPathComponent("bin/macOS/Release/config.json"), "{}\n")
        touch(sourceRoot.appendingPathComponent("bin/iOS-Simulator/Release/DayScene.app/DayScene"), "#!/usr/bin/env bash\nexit 0\n", executable: true)
        makeDir(sourceRoot.appendingPathComponent("bin/macOS/Launcher/T850Launcher.app/Contents/MacOS"))
        _ = fm
        return SourceContext(sourceRoot: sourceRoot)
    }

    static func run() -> Bool {
        let log = TestLog()
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("T850LauncherSelftest-\(UUID().uuidString)")
        makeDir(tempRoot)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        testCatalog(log)
        testShellQuote(log)
        testToolPaths(log, tempRoot: tempRoot)
        testPackageCommands(log, tempRoot: tempRoot, catalog: SceneCatalogLoader.current())
        testPackageValidation(log, tempRoot: tempRoot, catalog: SceneCatalogLoader.current())
        testSourceMode(log, tempRoot: tempRoot, catalog: SceneCatalogLoader.current())
        testDetectionAndTranslocation(log, tempRoot: tempRoot)
        testSettingsPersistence(log)
        testWindowDelegateAndModelLock(log, tempRoot: tempRoot)
        testRunExitReports(log)
        SelfTestProcess.runBuildAndProcessTests(log, tempRoot: tempRoot)
        SelfTestProcess.runLaunchMonitorTest(log, tempRoot: tempRoot)

        if log.failures.isEmpty {
            print("PASS launcher selftest (\(log.passed) checks)")
            return true
        }
        for failure in log.failures {
            print("FAIL \(failure)")
        }
        print("FAIL launcher selftest: \(log.failures.count) failed, \(log.passed) passed")
        return false
    }

    // MARK: Catalog and quoting

    static func testCatalog(_ log: TestLog) {
        let catalog = SceneCatalogLoader.current()
        log.equal("catalog.count", catalog.count, 9)
        log.equal("catalog.ids", catalog.map { $0.id }, Array(0..<9))
        let expectedNames = ["Sandbox", "Day", "Quake3 Mock", "Ragdoll Editor", "Scene Template",
                             "Voxel Streaming", "Minecraft", "Backyard", "Backyard 8 (PBF)"]
        log.equal("catalog.names", catalog.map { $0.name }, expectedNames)
        log.equal("catalog.scene2.default", catalog.first { $0.id == 2 }?.effectiveSceneFile, "Scenes/Q3/q3dm6_mod_3.t8scene")
        log.equal("catalog.scene4.default.jolt", catalog.first { $0.id == 4 }?.effectiveSceneFile, "Scenes/Q3/q3dm6_mod_3_jolt.t8scene")
        if let url = SceneCatalog.bundledURL(), let data = try? Data(contentsOf: url),
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let scenes = root["scenes"] as? [[String: Any]],
           let scene4 = scenes.first(where: { ($0["id"] as? Int) == 4 }) {
            log.check("catalog.scene4.noMacSceneFile", scene4["macSceneFile"] == nil, "scene 4 should not carry a mac-only scene file")
            log.check("catalog.scene4.file", (scene4["sceneFile"] as? String) == "Scenes/Q3/q3dm6_mod_3_jolt.t8scene")
        } else {
            log.check("catalog.bundledReadable", false, "cannot read scenes.json from app bundle")
        }
    }

    static func testShellQuote(_ log: TestLog) {
        log.equal("quote.simple", ShellQuote.quote("/Applications/T850.sh"), "/Applications/T850.sh")
        log.equal("quote.space", ShellQuote.quote("/tmp/T850 Game/T850.sh"), "'/tmp/T850 Game/T850.sh'")
        log.equal("quote.apostrophe", ShellQuote.quote("/tmp/T850's/T850.sh"), "'/tmp/T850'\\''s/T850.sh'")
        log.equal("quote.empty", ShellQuote.quote(""), "''")
        log.equal("quote.argument", ShellQuote.quote("Models/My Model.glb"), "'Models/My Model.glb'")
        log.equal("quote.display", ShellQuote.commandLine(["/a b/T850.sh", "--scene", "7"]), "'/a b/T850.sh' --scene 7")
    }

    // MARK: Tool PATH augmentation (Finder's minimal PATH + Homebrew dirs)

    static func testToolPaths(_ log: TestLog, tempRoot: URL) {
        let root = tempRoot.appendingPathComponent("toolpaths")
        let brew = root.appendingPathComponent("fake-homebrew/bin")
        let local = root.appendingPathComponent("fake-usr-local/bin")
        let missing = root.appendingPathComponent("missing")
        makeDir(brew)
        makeDir(local)
        let base = "/usr/bin:/bin:/usr/sbin:/sbin"
        let extra = [missing.path, brew.path, local.path]
        let appended = ToolPaths.appendedPath(base, extraDirs: extra)
        log.equal("toolpath.append.end", appended, "\(base):\(brew.path):\(local.path)")
        log.equal("toolpath.append.noDuplicate", ToolPaths.appendedPath("\(base):\(brew.path)", extraDirs: extra), "\(base):\(brew.path):\(local.path)")
        log.equal("toolpath.extraDirs.override", ToolPaths.extraDirs(environment: ["T850_EXTRA_PATH_DIRS": "\(brew.path):\(local.path)"]), [brew.path, local.path])
        log.equal("toolpath.extraDirs.default", ToolPaths.extraDirs(environment: [:]), ["/opt/homebrew/bin", "/usr/local/bin"])
        let env = ToolPaths.environment(["PATH": base, "T850_EXTRA_PATH_DIRS": "\(brew.path):\(local.path)", "HOME": root.path])
        log.equal("toolpath.environment.path", env["PATH"], "\(base):\(brew.path):\(local.path)")
        log.equal("toolpath.environment.keepsOthers", env["HOME"], root.path)
    }

    // MARK: Package mode commands

    static func testPackageCommands(_ log: TestLog, tempRoot: URL, catalog: [SceneEntry]) {
        precondition(!catalog.isEmpty, "scene catalog missing from app bundle")
        let context = makePackageFixture(root: tempRoot.appendingPathComponent("pkgcmd"))
        func cmd(_ settings: LauncherSettings, target: LaunchTarget = .dayScene, ts: String = fixedTimestamp) -> CommandSpec {
            Commands.packageCommand(settings, catalog: catalog, context: context, target: target, timestamp: ts)
        }

        var base = LauncherSettings()
        base.sceneId = 7
        let spec = cmd(base)
        log.equal("pkg.executable", spec.executablePath, context.t850Sh.path)
        log.equal("pkg.workingDir", spec.workingDirectory, context.packageDir)
        log.contains("pkg.display.quotedPath", spec.display, ShellQuote.quote(context.t850Sh.path))
        log.hasPair("pkg.api.metal", spec.arguments, "--api", "metal")
        log.hasPair("pkg.shaderFlow.auto", spec.arguments, "--shaderFlow", "auto")
        log.hasPair("pkg.postProcess.compute", spec.arguments, "--postProcessMode", "compute")
        log.hasPair("pkg.scene", spec.arguments, "--scene", "7")
        log.hasPair("pkg.culling.full", spec.arguments, "--culling", "full")
        log.hasPair("pkg.width", spec.arguments, "--width", "1280")
        log.hasPair("pkg.height", spec.arguments, "--height", "720")
        log.hasPair("pkg.logLevel.info", spec.arguments, "--logLevel", "info")
        log.lacksFlag("pkg.default.notFullscreen", spec.arguments, "--fullscreen")
        log.lacksFlag("pkg.default.noLogFile", spec.arguments, "--logFile")
        log.lacksFlag("pkg.default.noModel", spec.arguments, "--model")
        log.lacksFlag("pkg.default.noSceneFile", spec.arguments, "--sceneFile")

        var s = base; s.api = "vulkan"
        let vulkan = cmd(s)
        log.hasPair("pkg.api.vulkan", vulkan.arguments, "--api", "vulkan")
        log.lacksFlag("pkg.api.vulkan.noShaderFlow", vulkan.arguments, "--shaderFlow")

        for flow in ["auto", "metal", "spirv"] {
            s = base; s.shaderFlow = flow
            log.hasPair("pkg.shaderFlow.\(flow)", cmd(s).arguments, "--shaderFlow", flow)
        }
        s = base; s.postProcess = "raster"
        log.hasPair("pkg.postProcess.raster", cmd(s).arguments, "--postProcessMode", "raster")

        s = base; s.fullscreen = true
        log.hasFlag("pkg.fullscreen", cmd(s).arguments, "--fullscreen")
        s = base; s.width = "1920"; s.height = "1080"
        log.hasPair("pkg.width.custom", cmd(s).arguments, "--width", "1920")
        log.hasPair("pkg.height.custom", cmd(s).arguments, "--height", "1080")

        for culling in ["full", "lazy", "disabled"] {
            s = base; s.culling = culling
            log.hasPair("pkg.culling.\(culling)", cmd(s).arguments, "--culling", culling)
        }
        for level in ["error", "info", "debug", "verbose", "trace"] {
            s = base; s.logLevel = level
            log.hasPair("pkg.logLevel.\(level)", cmd(s).arguments, "--logLevel", level)
        }
        s = base; s.logToFile = true
        log.hasPair("pkg.logFile.metal", cmd(s).arguments, "--logFile", "logs/T850_\(fixedTimestamp)_metal.log")
        s.api = "vulkan"
        log.hasPair("pkg.logFile.vulkan", cmd(s).arguments, "--logFile", "logs/T850_\(fixedTimestamp)_vulkan.log")
        s = base; s.telemetry = true; s.telemetryFrequency = "60"
        log.hasFlag("pkg.telemetry", cmd(s).arguments, "--telemetry")
        log.hasPair("pkg.telemetry.freq", cmd(s).arguments, "--telemetryFrequencyFrames", "60")
        log.hasPair("pkg.telemetry.output", cmd(s).arguments, "--telemetryOutput", "logs/perf_telemetry.json")

        s = base; s.dumpEnabled = true; s.dumpTrigger = "seconds"; s.dumpSeconds = "7.5"
        log.hasPair("pkg.dump.seconds", cmd(s).arguments, "--dumpSnapshot-seconds", "7.5")
        log.lacksFlag("pkg.dump.seconds.noFrame", cmd(s).arguments, "--dumpSnapshot-frame")
        s.dumpTrigger = "frame"; s.dumpFrame = "300"
        log.hasPair("pkg.dump.frame", cmd(s).arguments, "--dumpSnapshot-frame", "300")
        log.lacksFlag("pkg.dump.frame.noSeconds", cmd(s).arguments, "--dumpSnapshot-seconds")
        s = base; s.debugFrames = true
        log.hasFlag("pkg.debugFrames", cmd(s).arguments, "--debugFrames")
        s = base; s.replayEnabled = true; s.replayPath = "/tmp/snap shots/snapshot.json"
        log.hasPair("pkg.replay", cmd(s).arguments, "--replaySnapshot", "/tmp/snap shots/snapshot.json")
        log.contains("pkg.replay.quoted", cmd(s).display, "'/tmp/snap shots/snapshot.json'")
        s.replayPath = ""
        log.lacksFlag("pkg.replay.empty", cmd(s).arguments, "--replaySnapshot")
        s = base; s.keepRunning = true
        log.hasFlag("pkg.keepRunning", cmd(s).arguments, "--keepRunning")

        s = base; s.sceneId = 0; s.sandboxInput = "model"; s.model = "Models/DamagedHelmet.glb"
        log.hasPair("pkg.scene0.model", cmd(s).arguments, "--model", "Models/DamagedHelmet.glb")
        s.model = "Models/My Model.glb"
        log.contains("pkg.model.quoted", cmd(s).display, "'Models/My Model.glb'")
        s = base; s.sceneId = 0; s.sandboxInput = "scene"; s.sceneFile = "Scenes/HeightmapExample.t8scene"
        log.hasPair("pkg.scene0.sceneFile", cmd(s).arguments, "--sceneFile", "Scenes/HeightmapExample.t8scene")
        s = base; s.sceneId = 2; s.sceneFile = ""
        log.hasPair("pkg.scene2.default", cmd(s).arguments, "--sceneFile", "Scenes/Q3/q3dm6_mod_3.t8scene")
        s = base; s.sceneId = 4; s.sceneFile = ""
        log.hasPair("pkg.scene4.default.jolt", cmd(s).arguments, "--sceneFile", "Scenes/Q3/q3dm6_mod_3_jolt.t8scene")
        s.sceneFile = "Scenes/HeightmapExample.t8scene"
        log.hasPair("pkg.scene4.HeightmapExample", cmd(s).arguments, "--sceneFile", "Scenes/HeightmapExample.t8scene")
        s = base; s.sceneId = 3; s.model = "Models/DamagedHelmet.glb"
        log.hasPair("pkg.scene3.model", cmd(s).arguments, "--model", "Models/DamagedHelmet.glb")

        s = base; s.sceneId = 1; s.benchmark = true; s.benchmarkMode = "single"
        log.hasFlag("pkg.benchmark.single", cmd(s).arguments, "--benchmark")
        log.hasPair("pkg.benchmark.single.seconds", cmd(s).arguments, "--benchmarkSeconds", "90")
        log.hasPair("pkg.benchmark.single.scene", cmd(s).arguments, "--scene", "1")
        s.benchmarkMode = "matrix"
        log.hasFlag("pkg.benchmark.matrix", cmd(s).arguments, "--benchmarkMatrix")
        log.hasPair("pkg.benchmark.matrix.report", cmd(s).arguments, "--benchmarkReport",
                    "benchmark_reports/dayscene_matrix_\(fixedTimestamp)/DayScene_Benchmark_Report.md")
        s = base; s.sceneId = 7; s.benchmark = true
        log.lacksFlag("pkg.benchmark.otherScene", cmd(s).arguments, "--benchmark")

        s = base; s.logToFile = true
        let editor = cmd(s, target: .editor)
        log.equal("pkg.editor.firstArg", editor.arguments.first, "--editor")
        log.hasPair("pkg.editor.api", editor.arguments, "--api", "metal")
        log.hasPair("pkg.editor.shaderFlow", editor.arguments, "--shaderFlow", "auto")
        log.hasPair("pkg.editor.width", editor.arguments, "--width", "1280")
        log.hasPair("pkg.editor.height", editor.arguments, "--height", "720")
        log.hasPair("pkg.editor.logLevel", editor.arguments, "--logLevel", "info")
        log.hasPair("pkg.editor.logFile", editor.arguments, "--logFile", "logs/T8ditor_\(fixedTimestamp)_metal.log")
        log.lacksFlag("pkg.editor.noScene", editor.arguments, "--scene")
        s.api = "vulkan"
        let editorVulkan = cmd(s, target: .editor)
        log.hasPair("pkg.editor.vulkan", editorVulkan.arguments, "--api", "vulkan")
        log.lacksFlag("pkg.editor.vulkan.noShaderFlow", editorVulkan.arguments, "--shaderFlow")
    }

    // MARK: Package validation, notices, missing files, no models

    static func testPackageValidation(_ log: TestLog, tempRoot: URL, catalog: [SceneEntry]) {
        precondition(!catalog.isEmpty)
        let root = tempRoot.appendingPathComponent("pkgval")
        let context = makePackageFixture(root: root)
        let mode = DetectedMode.package(context)
        var s = LauncherSettings()
        s.sceneId = 7
        log.check("pkgval.ready", Commands.validate(s, mode: mode, target: .dayScene).ok)

        s.width = "abc"
        log.equal("pkgval.width.invalid", Commands.validate(s, mode: mode, target: .dayScene).message, "Width and height must be positive integers.")
        s = LauncherSettings(); s.sceneId = 7; s.height = "0"
        log.equal("pkgval.height.zero", Commands.validate(s, mode: mode, target: .dayScene).message, "Width and height must be positive integers.")
        s = LauncherSettings(); s.sceneId = 7; s.dumpEnabled = true; s.dumpTrigger = "seconds"; s.dumpSeconds = "-1"
        log.equal("pkgval.dump.seconds", Commands.validate(s, mode: mode, target: .dayScene).message, "Dump seconds must be a non-negative number.")
        s = LauncherSettings(); s.sceneId = 7; s.dumpEnabled = true; s.dumpTrigger = "frame"; s.dumpFrame = "x"
        log.equal("pkgval.dump.frame", Commands.validate(s, mode: mode, target: .dayScene).message, "Dump frame must be a non-negative integer.")
        s = LauncherSettings(); s.sceneId = 7; s.telemetry = true; s.telemetryFrequency = "-1"
        log.equal("pkgval.telemetry.freq", Commands.validate(s, mode: mode, target: .dayScene).message, "Telemetry frequency must be a non-negative integer.")
        s = LauncherSettings(); s.sceneId = 7; s.replayEnabled = true; s.replayPath = ""
        log.equal("pkgval.replay.empty", Commands.validate(s, mode: mode, target: .dayScene).message, "Replay snapshot path is empty.")
        s.replayPath = "missing.json"
        log.equal("pkgval.replay.missing", Commands.validate(s, mode: mode, target: .dayScene).message, "Replay snapshot not found: missing.json")

        s = LauncherSettings(); s.sceneId = 0; s.sandboxInput = "model"; s.model = "Models/Nope.glb"
        log.equal("pkgval.model.missing", Commands.validate(s, mode: mode, target: .dayScene).message, "Model not found: Models/Nope.glb")
        s.model = ""
        log.equal("pkgval.model.empty", Commands.validate(s, mode: mode, target: .dayScene).message, "No model is selected.")
        s = LauncherSettings(); s.sceneId = 0; s.sandboxInput = "scene"; s.sceneFile = "Scenes/Missing.t8scene"
        log.equal("pkgval.sceneFile.missing", Commands.validate(s, mode: mode, target: .dayScene).message, "Scene file not found: Scenes/Missing.t8scene")
        s.sceneFile = "Scenes/HeightmapExample.t8scene"
        log.check("pkgval.scene0.HeightmapExample.ok", Commands.validate(s, mode: mode, target: .dayScene).ok)
        s = LauncherSettings(); s.sceneId = 4; s.sceneFile = "Scenes/Nope.t8scene"
        log.equal("pkgval.scene4.missing", Commands.validate(s, mode: mode, target: .dayScene).message, "Scene file not found: Scenes/Nope.t8scene")

        // Missing executable / package files
        let noDay = makePackageFixture(root: tempRoot.appendingPathComponent("pkgval-noday"), includeDayScene: false)
        s = LauncherSettings(); s.sceneId = 7
        log.contains("pkgval.dayScene.missing", Commands.validate(s, mode: .package(noDay), target: .dayScene).message, "DayScene not found:")
        let noEditor = makePackageFixture(root: tempRoot.appendingPathComponent("pkgval-noeditor"), includeEditor: false)
        log.contains("pkgval.editor.missing", Commands.validate(s, mode: .package(noEditor), target: .editor).message, "T8ditor not found:")
        let noExec = makePackageFixture(root: tempRoot.appendingPathComponent("pkgval-noexec"), t850Executable: false)
        let noExecMessage = Commands.validate(s, mode: .package(noExec), target: .dayScene).message
        log.contains("pkgval.t850.notExecutable", noExecMessage, "T850.sh is not executable:")
        log.contains("pkgval.t850.notExecutable.help", noExecMessage, "Open Anyway")
        let noScenes = makePackageFixture(root: tempRoot.appendingPathComponent("pkgval-noscenes"), includeSceneFiles: false)
        s = LauncherSettings(); s.sceneId = 4
        log.equal("pkgval.scene4.fileMissing", Commands.validate(s, mode: .package(noScenes), target: .dayScene).message,
                  "Scene file not found: Scenes/Q3/q3dm6_mod_3_jolt.t8scene")

        // Scene 4 notice: default jolt without downloaded Quake model offers Download Assets.
        s = LauncherSettings(); s.sceneId = 4; s.sceneFile = ""
        let notice = Commands.sceneFileNotice(s, catalog: catalog, mode: mode)
        log.check("pkgval.notice.quakeModels", notice?.suggestDownload == true && notice?.message.contains("Quake map models") == true,
                  "got \(String(describing: notice))")
        log.contains("pkgval.notice.download", notice?.message ?? "", "Download Assets")
        let withModel = makePackageFixture(root: tempRoot.appendingPathComponent("pkgval-q3model"), withQuakeModel: true)
        log.check("pkgval.notice.quakeModelPresent", Commands.sceneFileNotice(s, catalog: catalog, mode: .package(withModel)) == nil)
        s.sceneFile = "Scenes/HeightmapExample.t8scene"
        log.check("pkgval.notice.HeightmapNoQuakeNotice", Commands.sceneFileNotice(s, catalog: catalog, mode: mode) == nil)
        s = LauncherSettings(); s.sceneId = 2; s.sceneFile = "Scenes/Missing.t8scene"
        let missingFileNotice = Commands.sceneFileNotice(s, catalog: catalog, mode: mode)
        log.check("pkgval.notice.sceneFileMissing", missingFileNotice?.suggestDownload == true && missingFileNotice?.message.contains("Scene file is missing") == true,
                  "got \(String(describing: missingFileNotice))")
        s = LauncherSettings(); s.sceneId = 7
        log.check("pkgval.notice.none", Commands.sceneFileNotice(s, catalog: catalog, mode: mode) == nil)

        // Offline / no models: lists are empty, scene 7 still validates.
        let emptyDirs = [tempRoot.appendingPathComponent("no-models/Models")]
        log.equal("pkgval.noModels.discover", AssetLookup.discoverModels(modelDirs: emptyDirs), [])
        log.equal("pkgval.noModels.scenes", AssetLookup.discoverSceneFiles(sceneDirs: emptyDirs).count, 0)
        log.check("pkgval.noModels.scene7", Commands.validate(s, mode: mode, target: .dayScene).ok)
        let discoveredScenes = AssetLookup.discoverSceneFiles(sceneDirs: context.sceneDirs)
        log.check("pkgval.discover.sceneFiles", discoveredScenes.contains("Scenes/HeightmapExample.t8scene") &&
                  discoveredScenes.contains("Scenes/Q3/q3dm6_mod_3_jolt.t8scene"), "got \(discoveredScenes)")
    }

    // MARK: Source mode commands, validation and build commands

    static func testSourceMode(_ log: TestLog, tempRoot: URL, catalog: [SceneEntry]) {
        precondition(!catalog.isEmpty)
        let source = makeSourceFixture(root: tempRoot.appendingPathComponent("source"))
        let runtime = source.runtimeDir(configuration: "Release")
        var s = LauncherSettings()
        s.sceneId = 7

        let mac = Commands.sourceCommand(s, catalog: catalog, context: source, target: .dayScene, timestamp: fixedTimestamp)
        log.equal("src.mac.executable", mac?.executablePath, source.daySceneURL(configuration: "Release").path)
        log.equal("src.mac.workingDir", mac?.workingDirectory, runtime)
        log.contains("src.mac.display.prefix", mac?.display ?? "", "cd '\(runtime.path)' && ")
        log.contains("src.mac.display.exe", mac?.display ?? "", "'\(source.daySceneURL(configuration: "Release").path)'")
        log.hasPair("src.mac.api", mac?.arguments ?? [], "--api", "metal")
        log.hasPair("src.mac.scene", mac?.arguments ?? [], "--scene", "7")
        log.hasPair("src.mac.width", mac?.arguments ?? [], "--width", "1280")

        let editor = Commands.sourceCommand(s, catalog: catalog, context: source, target: .editor, timestamp: fixedTimestamp)
        log.equal("src.editor.executable", editor?.executablePath, source.editorURL(configuration: "Release").path)
        log.hasPair("src.editor.api", editor?.arguments ?? [], "--api", "metal")
        log.equal("src.editor.workingDir", editor?.workingDirectory, runtime)

        let build = Commands.buildCommand(context: source, platform: .macOS, configuration: .release, rebuild: false)
        log.equal("src.build.exe", build.executablePath, "/bin/bash")
        log.equal("src.build.args", build.arguments, [source.buildMacScript.path, "--configuration", "Release"])
        log.equal("src.build.workingDir", build.workingDirectory, source.sourceRoot)
        log.contains("src.build.display.quoted", build.display, "'\(source.buildMacScript.path)'")
        let rebuild = Commands.buildCommand(context: source, platform: .macOS, configuration: .debug, rebuild: true)
        log.equal("src.rebuild.args", rebuild.arguments, [source.buildMacScript.path, "--configuration", "Debug", "--clean"])
        let iosBuild = Commands.buildCommand(context: source, platform: .simulator, configuration: .release, rebuild: false)
        log.equal("src.simBuild.args", iosBuild.arguments, [source.buildIOSScript.path, "--configuration", "Release", "--simulator-only"])
        let iosRebuild = Commands.buildCommand(context: source, platform: .simulator, configuration: .debug, rebuild: true)
        log.equal("src.simRebuild.args", iosRebuild.arguments, [source.buildIOSScript.path, "--configuration", "Debug", "--simulator-only", "--clean"])

        // Simulator command: Metal only, auto/metal flow, no width/height/fullscreen/benchmark/telemetry.
        s.platform = "simulator"
        s.api = "vulkan"
        s.shaderFlow = "spirv"
        s.width = "1920"; s.height = "1080"; s.fullscreen = true; s.benchmark = true; s.telemetry = true
        s.sceneId = 4
        let sim = Commands.sourceCommand(s, catalog: catalog, context: source, target: .dayScene, timestamp: fixedTimestamp)
        log.equal("sim.executable", sim?.executablePath, source.simulatorScript.path)
        log.equal("sim.workingDir", sim?.workingDirectory, source.sourceRoot)
        let simArgs = sim?.arguments ?? []
        log.check("sim.app", simArgs.count > 3 && Array(simArgs.prefix(2)) == ["--app", source.simulatorAppURL(configuration: "Release").path],
                  "args \(simArgs)")
        log.check("sim.separator", sim?.arguments.contains("--") == true)
        log.hasPair("sim.api.forcedMetal", sim?.arguments ?? [], "--api", "metal")
        log.hasPair("sim.shaderFlow.clamped", sim?.arguments ?? [], "--shaderFlow", "auto")
        log.hasPair("sim.scene", sim?.arguments ?? [], "--scene", "4")
        log.hasPair("sim.sceneFile.jolt", sim?.arguments ?? [], "--sceneFile", "Scenes/Q3/q3dm6_mod_3_jolt.t8scene")
        log.lacksFlag("sim.noWidth", sim?.arguments ?? [], "--width")
        log.lacksFlag("sim.noHeight", sim?.arguments ?? [], "--height")
        log.lacksFlag("sim.noFullscreen", sim?.arguments ?? [], "--fullscreen")
        log.lacksFlag("sim.noBenchmark", sim?.arguments ?? [], "--benchmark")
        log.lacksFlag("sim.noTelemetry", sim?.arguments ?? [], "--telemetry")
        log.check("sim.noEditorCommand", Commands.sourceCommand(s, catalog: catalog, context: source, target: .editor, timestamp: fixedTimestamp) == nil)
        s.platform = "macos"
        s.api = "metal"
        s.shaderFlow = "metal"
        log.hasPair("sim.metalFlow", Commands.sourceCommand(s, catalog: catalog, context: source, target: .dayScene, timestamp: fixedTimestamp)?.arguments ?? [], "--shaderFlow", "metal")

        // Validation: missing runtime / DayScene / editor -> says Build first.
        var fresh = LauncherSettings(); fresh.sceneId = 7
        let emptySource = SourceContext(sourceRoot: tempRoot.appendingPathComponent("empty-source"))
        let missingRuntime = Commands.validate(fresh, mode: .source(emptySource), target: .dayScene)
        log.check("srcval.runtimeMissing", !missingRuntime.ok && missingRuntime.message.contains("Runtime folder not found") &&
                  missingRuntime.message.contains("Build first (click BUILD)"), missingRuntime.message)
        makeDir(emptySource.runtimeDir(configuration: "Release"))
        let missingDay = Commands.validate(fresh, mode: .source(emptySource), target: .dayScene)
        log.check("srcval.daySceneMissing", !missingDay.ok && missingDay.message.contains("DayScene not found") &&
                  missingDay.message.contains("Build first (click BUILD)"), missingDay.message)
        touch(emptySource.daySceneURL(configuration: "Release"), "#!/usr/bin/env bash\nexit 0\n", executable: true)
        log.check("srcval.ready", Commands.validate(fresh, mode: .source(emptySource), target: .dayScene).ok)
        let missingEditor = Commands.validate(fresh, mode: .source(emptySource), target: .editor)
        log.check("srcval.editorMissing", !missingEditor.ok && missingEditor.message.contains("T8ditor not found") &&
                  missingEditor.message.contains("Build first (click BUILD)"), missingEditor.message)
        var simSettings = fresh; simSettings.platform = "simulator"
        let simMissingApp = Commands.validate(simSettings, mode: .source(emptySource), target: .dayScene)
        log.check("srcval.simAppMissing", !simMissingApp.ok && simMissingApp.message.contains("Simulator app not found") &&
                  simMissingApp.message.contains("Build first (click BUILD)"), simMissingApp.message)
        touch(emptySource.simulatorAppURL(configuration: "Release").appendingPathComponent("DayScene"), "#!/usr/bin/env bash\nexit 0\n", executable: true)
        let simMissingScript = Commands.validate(simSettings, mode: .source(emptySource), target: .dayScene)
        log.check("srcval.simScriptMissing", !simMissingScript.ok && simMissingScript.message.contains("Simulator launch script not found"), simMissingScript.message)
        touch(emptySource.simulatorScript, "#!/usr/bin/env bash\nexit 0\n", executable: true)
        log.check("srcval.simReady", Commands.validate(simSettings, mode: .source(emptySource), target: .dayScene).ok)
        var badWidth = fresh; badWidth.width = "bad"
        log.check("srcval.badWidth", !Commands.validate(badWidth, mode: .source(emptySource), target: .dayScene).ok)
        var badWidthSim = simSettings; badWidthSim.width = "bad"
        log.check("srcval.simIgnoresWidth", Commands.validate(badWidthSim, mode: .source(emptySource), target: .dayScene).ok)

        // Scene 4 default in the scene-file picker list still offers HeightmapExample.
        let sourceScenes = AssetLookup.discoverSceneFiles(sceneDirs: source.sceneDirs)
        log.check("src.discover.scenes", sourceScenes.contains("Scenes/HeightmapExample.t8scene") &&
                  sourceScenes.contains("Scenes/Q3/q3dm6_mod_3_jolt.t8scene"), "got \(sourceScenes)")
        var scene4 = LauncherSettings(); scene4.sceneId = 4; scene4.sceneFile = "Scenes/HeightmapExample.t8scene"
        let heightSpec = Commands.sourceCommand(scene4, catalog: catalog, context: source, target: .dayScene, timestamp: fixedTimestamp)
        log.hasPair("src.scene4.HeightmapSelectable", heightSpec?.arguments ?? [], "--sceneFile", "Scenes/HeightmapExample.t8scene")
        scene4.sceneFile = ""
        let joltSpec = Commands.sourceCommand(scene4, catalog: catalog, context: source, target: .dayScene, timestamp: fixedTimestamp)
        log.hasPair("src.scene4.defaultJolt", joltSpec?.arguments ?? [], "--sceneFile", "Scenes/Q3/q3dm6_mod_3_jolt.t8scene")
    }

    // MARK: Detection and translocation

    static func testDetectionAndTranslocation(_ log: TestLog, tempRoot: URL) {
        let root = tempRoot.appendingPathComponent("detect")
        let pkg = makePackageFixture(root: root.appendingPathComponent("pkg"))
        let env = ["HOME": root.appendingPathComponent("home").path]
        let live = ModeDetector.live()
        func samePath(_ a: URL, _ b: URL) -> Bool {
            let normalize: (URL) -> String = { url in
                let path = url.standardizedFileURL.path
                return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
            }
            return normalize(a) == normalize(b)
        }
        if case .package(let ctx) = live.detect(appBundle: pkg.appBundle, environment: env) {
            log.check("detect.package.dir", samePath(ctx.packageDir, pkg.packageDir), "got \(ctx.packageDir.path), want \(pkg.packageDir.path)")
            log.equal("detect.package.t850", ctx.t850Sh.path, pkg.t850Sh.path)
        } else {
            log.check("detect.package", false, "expected package mode")
        }
        let source = makeSourceFixture(root: root.appendingPathComponent("source"))
        if case .source(let ctx) = live.detect(appBundle: source.sourceRoot.appendingPathComponent("bin/macOS/Launcher/T850Launcher.app"), environment: env) {
            log.check("detect.source.root", samePath(ctx.sourceRoot, source.sourceRoot), "got \(ctx.sourceRoot.path), want \(source.sourceRoot.path)")
        } else {
            log.check("detect.source", false, "expected source mode")
        }

        // Translocation: current app in a temporary copy, original app next to T850.sh.
        let translatedApp = root.appendingPathComponent("AppTranslocation/tmp/T850Launcher.app")
        makeDir(translatedApp)
        let originalApp = pkg.packageDir.appendingPathComponent("T850Launcher.app")
        let translatedDetector = ModeDetector(
            fileExists: { FileManager.default.fileExists(atPath: $0.path) },
            isDirectory: { url in
                var isDir: ObjCBool = false
                return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
            },
            translocatedOriginal: { url in
                url.standardizedFileURL.path == translatedApp.standardizedFileURL.path ? originalApp : nil
            })
        if case .package(let ctx) = translatedDetector.detect(appBundle: translatedApp, environment: env) {
            log.check("translocate.package.dir", samePath(ctx.packageDir, pkg.packageDir), "got \(ctx.packageDir.path), want \(pkg.packageDir.path)")
            log.check("translocate.package.appBundle", samePath(ctx.appBundle, translatedApp), "got \(ctx.appBundle.path), want \(translatedApp.path)")
        } else {
            log.check("translocate.package", false, "expected package mode through original path")
        }
        // Translocation to a source tree resolves source mode.
        let sourceApp = source.sourceRoot.appendingPathComponent("bin/macOS/Launcher/T850Launcher.app")
        let sourceDetector = ModeDetector(
            fileExists: { FileManager.default.fileExists(atPath: $0.path) },
            isDirectory: { url in
                var isDir: ObjCBool = false
                return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
            },
            translocatedOriginal: { _ in sourceApp })
        if case .source(let ctx) = sourceDetector.detect(appBundle: translatedApp, environment: env) {
            log.check("translocate.source.root", samePath(ctx.sourceRoot, source.sourceRoot), "got \(ctx.sourceRoot.path), want \(source.sourceRoot.path)")
        } else {
            log.check("translocate.source.root", false, "expected source mode through original path")
        }

        // No sibling T850.sh, no source markers, no original path -> translocation help.
        let isolated = root.appendingPathComponent("isolated/T850Launcher.app")
        makeDir(isolated)
        let noTranslation = ModeDetector(
            fileExists: { FileManager.default.fileExists(atPath: $0.path) },
            isDirectory: { url in
                var isDir: ObjCBool = false
                return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
            },
            translocatedOriginal: { _ in nil })
        if case .translocationUnresolved(let app, let original) = noTranslation.detect(appBundle: isolated, environment: env) {
            log.check("translocate.unresolved.app", samePath(app, isolated), "got \(app.path), want \(isolated.path)")
            log.check("translocate.unresolved.noOriginal", original == nil)
        } else {
            log.check("translocate.unresolved", false, "expected unresolved translocation mode")
        }
        log.contains("translocate.message.openAnyway", LauncherText.translocationMessage, "Open Anyway")
        log.contains("translocate.message.systemSettings", LauncherText.translocationMessage, "System Settings → Privacy & Security")
        log.contains("translocate.message.xattr", LauncherText.translocationMessage, "xattr -dr com.apple.quarantine T850-macOS-arm64-Release")
        log.contains("translocate.message.noDisable", LauncherText.translocationMessage, "Do not disable Gatekeeper.")
        log.contains("translocate.message.t850", LauncherText.translocationMessage, "T850.sh")
        let unresolvedValidation = Commands.validate(LauncherSettings(), mode: .translocationUnresolved(appBundle: isolated, originalAppBundle: nil), target: .dayScene)
        log.check("translocate.validation", !unresolvedValidation.ok && unresolvedValidation.message == LauncherText.translocationMessage)
        // Security framework symbols are loaded with dlsym on macOS 14+.
        log.check("translocate.securitySymbols", SecurityTranslocate.symbolsAvailable, "SecTranslocate symbols unavailable")
        log.check("translocate.security.notTranslocated", !SecurityTranslocate.isTranslocated(pkg.packageDir), "fixture should not be translocated")
        log.check("translocate.security.originalNil", SecurityTranslocate.originalBundleURL(for: isolated) == nil)
    }

    // MARK: Settings persistence

    static func testSettingsPersistence(_ log: TestLog) {
        let storage = InMemorySettingsStorage()
        let store = SettingsStore(storage: storage)
        let fresh = store.load(mode: .package)
        log.equal("settings.defaults.scene", fresh.sceneId, 7)
        log.equal("settings.defaults.api", fresh.api, "metal")
        log.equal("settings.defaults.shaderFlow", fresh.shaderFlow, "auto")
        log.equal("settings.defaults.width", fresh.width, "1280")
        log.equal("settings.defaults.logLevel", fresh.logLevel, "info")

        var package = LauncherSettings()
        package.api = "vulkan"
        package.shaderFlow = "spirv"
        package.sceneId = 4
        package.sceneFile = "Scenes/HeightmapExample.t8scene"
        package.fullscreen = true
        package.width = "1920"
        package.height = "1080"
        package.dumpEnabled = true
        package.dumpTrigger = "frame"
        package.dumpFrame = "42"
        package.debugFrames = true
        package.replayEnabled = true
        package.replayPath = "/tmp/snapshot.json"
        package.keepRunning = true
        package.logLevel = "debug"
        package.logToFile = true
        package.telemetry = true
        package.telemetryFrequency = "30"
        package.culling = "lazy"
        package.benchmark = true
        package.benchmarkMode = "matrix"
        package.sandboxInput = "scene"
        package.model = "Models/DamagedHelmet.glb"
        package.postProcess = "raster"
        store.save(package, mode: .package)
        let reloaded = SettingsStore(storage: storage).load(mode: .package)
        log.equal("settings.package.roundtrip", reloaded, package)

        var source = LauncherSettings()
        source.platform = "simulator"
        source.configuration = "Debug"
        source.sceneId = 4
        store.save(source, mode: .source)
        log.equal("settings.source.roundtrip", SettingsStore(storage: storage).load(mode: .source), source)
        log.equal("settings.package.unchanged", SettingsStore(storage: storage).load(mode: .package), package)
        let envSuite = "com.t850.launcher.selftest.\(UUID().uuidString)"
        let envDefaults = SettingsStore.defaultDefaults(environment: ["T850_LAUNCHER_PREFS_SUITE": envSuite])
        log.check("settings.defaultsSuite.env", envDefaults.data(forKey: "packageSettings.v1") == nil)
    }

    // MARK: Window delegate forwarding and build configuration lock

    static func testWindowDelegateAndModelLock(_ log: TestLog, tempRoot: URL) {
        let dummy = DummyWindowDelegate()
        let forwarder = WindowDelegateForwarder()
        forwarder.original = dummy
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
                              styleMask: [.titled], backing: .buffered, defer: true)
        forwarder.shouldClose = { false }
        log.check("delegate.forward.respondsClose",
                  forwarder.responds(to: #selector(NSWindowDelegate.windowShouldClose(_:))))
        log.check("delegate.forward.respondsOther",
                  forwarder.responds(to: #selector(NSWindowDelegate.windowDidBecomeMain(_:))))
        log.check("delegate.forward.target",
                  (forwarder.forwardingTarget(for: #selector(NSWindowDelegate.windowDidBecomeMain(_:))) as AnyObject?) === dummy)
        log.check("delegate.forward.shouldCloseFalse", !forwarder.windowShouldClose(window) && !dummy.originalShouldCloseCalled)
        forwarder.shouldClose = { true }
        log.check("delegate.forward.shouldCloseOriginal", forwarder.windowShouldClose(window) && dummy.originalShouldCloseCalled)
        dummy.allowClose = false
        log.check("delegate.forward.originalFalse", !forwarder.windowShouldClose(window))

        let store = SettingsStore(storage: InMemorySettingsStorage())
        MainActor.assumeIsolated {
            let model = LauncherModel(environment: ["HOME": tempRoot.path], store: store)
            model.selectPlatform(.macOS)
            model.selectConfiguration(.release)
            model.isBuilding = true
            model.buildStatus = "Building Release (macOS)..."
            log.equal("model.status.building", model.statusText, "Building Release (macOS)...")
            model.selectPlatform(.simulator)
            model.selectConfiguration(.debug)
            log.equal("model.lock.platformDuringBuild", model.settings.platform, "macos")
            log.equal("model.lock.configDuringBuild", model.settings.configuration, "Release")
            model.isBuilding = false
            model.selectPlatform(.simulator)
            log.equal("model.lock.platformAfterBuild", model.settings.platform, "simulator")
            model.isStartingSimulator = true
            model.selectPlatform(.macOS)
            log.equal("model.lock.platformAllowed", model.settings.platform, "macos")
        }
    }

    // MARK: Run exit reports (error output and Gatekeeper help)

    static func testRunExitReports(_ log: TestLog) {
        let quickError = RunExit.report(targetName: "DayScene", code: 137, tail: [], elapsed: 0.2)
        log.contains("runexit.quick.code", quickError.message ?? "", "DayScene crashed (SIGKILL, signal 9).")
        log.contains("runexit.quick.gatekeeper", quickError.message ?? "", "Open Anyway")
        log.contains("runexit.quick.xattr", quickError.message ?? "", "xattr -dr com.apple.quarantine T850-macOS-arm64-Release")
        log.check("runexit.quick.isError", quickError.isError)

        let abort = RunExit.report(targetName: "DayScene", code: 134, tail: ["line"], elapsed: 7)
        log.contains("runexit.abort.message", abort.message ?? "", "DayScene crashed (SIGABRT, signal 6).")
        log.contains("runexit.abort.tail", abort.message ?? "", "line")
        log.lacks("runexit.abort.noGatekeeper", abort.message ?? "", "Open Anyway")
        log.check("runexit.abort.isError", abort.isError)
        log.equal("runexit.signal.6", RunExit.crashSignal(for: 134), 6)
        log.equal("runexit.signal.9", RunExit.crashSignal(for: 137), 9)
        log.check("runexit.signal.none", RunExit.crashSignal(for: 0) == nil && RunExit.crashSignal(for: 1) == nil && RunExit.crashSignal(for: 128) == nil)

        let errorWithTail = RunExit.report(targetName: "DayScene", code: 1, tail: ["line one", "[ERROR] missing model"], elapsed: 4.0)
        log.contains("runexit.tail.code", errorWithTail.message ?? "", "DayScene exited with code 1.")
        log.contains("runexit.tail.lines", errorWithTail.message ?? "", "[ERROR] missing model")
        log.contains("runexit.tail.header", errorWithTail.message ?? "", "Last output:")
        log.lacks("runexit.tail.noGatekeeperLong", errorWithTail.message ?? "", "Open Anyway")
        log.check("runexit.tail.isError", errorWithTail.isError)

        let quickZero = RunExit.report(targetName: "DayScene", code: 0, tail: [], elapsed: 0.1)
        log.contains("runexit.quickZero", quickZero.message ?? "", "exited immediately (exit code 0)")
        log.contains("runexit.quickZero.gatekeeper", quickZero.message ?? "", "Open Anyway")
        log.contains("runexit.quickZero.xattr", quickZero.message ?? "", "xattr -dr com.apple.quarantine T850-macOS-arm64-Release")
        log.check("runexit.quickZero.notError", !quickZero.isError)
        log.check("runexit.quickZero.threshold", RunExit.isQuickExit(0.1) && !RunExit.isQuickExit(RunExit.quickExitThreshold))

        let quickZeroWithOutput = RunExit.report(targetName: "DayScene", code: 0, tail: ["normal short run"], elapsed: 0.1)
        log.contains("runexit.quickZeroOutput.immediate", quickZeroWithOutput.message ?? "", "exited immediately (exit code 0)")
        log.contains("runexit.quickZeroOutput.tail", quickZeroWithOutput.message ?? "", "normal short run")
        log.lacks("runexit.quickZeroOutput.noGatekeeper", quickZeroWithOutput.message ?? "", "Open Anyway")
        log.check("runexit.quickZeroOutput.notError", !quickZeroWithOutput.isError)

        let quickErrorNoOutput = RunExit.report(targetName: "DayScene", code: 1, tail: [], elapsed: 0.2)
        log.contains("runexit.quickErrorNoOutput.code", quickErrorNoOutput.message ?? "", "DayScene exited with code 1.")
        log.contains("runexit.quickErrorNoOutput.gatekeeper", quickErrorNoOutput.message ?? "", "Open Anyway")

        let quickErrorWithOutput = RunExit.report(targetName: "DayScene", code: 1, tail: ["boom"], elapsed: 0.2)
        log.contains("runexit.quickErrorOutput.tail", quickErrorWithOutput.message ?? "", "boom")
        log.lacks("runexit.quickErrorOutput.noGatekeeper", quickErrorWithOutput.message ?? "", "Open Anyway")

        let laterZero = RunExit.report(targetName: "DayScene", code: 0, tail: [], elapsed: 20)
        log.check("runexit.laterZero.noMessage", laterZero.message == nil)
        log.equal("runexit.laterZero.transient", laterZero.transient, "DayScene exited.")

        // A 137 exit code (for example from a wrapper script) is still SIGKILL help.
        let exit137 = RunExit.report(targetName: "DayScene", code: 137, tail: ["ended"], elapsed: 5)
        log.contains("runexit.exit137.sigkill", exit137.message ?? "", "DayScene crashed (SIGKILL, signal 9).")
        log.contains("runexit.exit137.gatekeeper", exit137.message ?? "", "Open Anyway")
    }
}
