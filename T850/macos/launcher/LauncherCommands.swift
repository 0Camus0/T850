import Foundation

enum LaunchTarget: Equatable {
    case dayScene
    case editor
    var label: String { self == .dayScene ? "DayScene" : "T8ditor" }
}

struct CommandSpec: Equatable {
    let executablePath: String
    let arguments: [String]
    let workingDirectory: URL
    let displayPrefix: String?

    var argv: [String] { [executablePath] + arguments }

    var display: String {
        let line = ShellQuote.commandLine(argv)
        if let prefix = displayPrefix { return prefix + line }
        return line
    }
}

struct ValidationResult: Equatable {
    let ok: Bool
    let message: String
}

struct SceneFileNotice: Equatable {
    let message: String
    let suggestDownload: Bool
}

struct RunExitReport: Equatable {
    let message: String?
    let isError: Bool
    let transient: String?
}

enum RunExit {
    static let quickExitThreshold: TimeInterval = 1.5

    static func isQuickExit(_ elapsed: TimeInterval) -> Bool {
        elapsed < quickExitThreshold
    }

    /// A shell-style 128+n code means the process died from signal n.
    static func crashSignal(for code: Int32) -> Int32? {
        guard code > 128, code <= 159 else { return nil }
        return code - 128
    }

    static func signalName(_ signal: Int32) -> String {
        switch signal {
        case 1: return "SIGHUP"
        case 2: return "SIGINT"
        case 3: return "SIGQUIT"
        case 4: return "SIGILL"
        case 5: return "SIGTRAP"
        case 6: return "SIGABRT"
        case 7: return "SIGEMT"
        case 8: return "SIGFPE"
        case 9: return "SIGKILL"
        case 10: return "SIGBUS"
        case 11: return "SIGSEGV"
        case 12: return "SIGSYS"
        case 13: return "SIGPIPE"
        case 14: return "SIGALRM"
        case 15: return "SIGTERM"
        case 16: return "SIGURG"
        case 17: return "SIGSTOP"
        case 18: return "SIGTSTP"
        case 19: return "SIGCONT"
        case 20: return "SIGCHLD"
        case 21: return "SIGTTIN"
        case 22: return "SIGTTOU"
        case 23: return "SIGIO"
        case 24: return "SIGXCPU"
        case 25: return "SIGXFSZ"
        case 26: return "SIGVTALRM"
        case 27: return "SIGPROF"
        case 28: return "SIGWINCH"
        case 29: return "SIGINFO"
        case 30: return "SIGUSR1"
        case 31: return "SIGUSR2"
        default: return "signal \(signal)"
        }
    }

    static func report(targetName: String, code: Int32, tail: [String], elapsed: TimeInterval) -> RunExitReport {
        let quick = isQuickExit(elapsed)
        let noOutput = tail.isEmpty
        // A quick exit without any output is how a Gatekeeper-blocked launch
        // shows up (it never reaches the app), for exit code 0 or non-zero.
        // A short successful run that did write output is a normal run and
        // must not be reported as a Gatekeeper problem.
        let gatekeeperLikely = code == 137 || (quick && noOutput)
        var lines: [String] = []
        var isError = false
        if let signal = crashSignal(for: code) {
            isError = true
            lines.append("\(targetName) crashed (\(signalName(signal)), signal \(signal)).")
            if gatekeeperLikely {
                lines.append(LauncherText.gatekeeperHelp)
            }
        } else if code != 0 {
            isError = true
            lines.append("\(targetName) exited with code \(code).")
            if gatekeeperLikely {
                lines.append(LauncherText.gatekeeperHelp)
            }
        } else if quick {
            lines.append("\(targetName) exited immediately (exit code 0).")
            if gatekeeperLikely {
                lines.append(LauncherText.gatekeeperHelp)
            }
        }
        if !noOutput {
            lines.append("Last output:")
            lines += tail
        }
        let transient = (code == 0 && !quick) ? "\(targetName) exited." : nil
        return RunExitReport(message: lines.isEmpty ? nil : lines.joined(separator: "\n"), isError: isError, transient: transient)
    }
}

enum Commands {
    static let benchmarkSeconds = "90"

    static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        return formatter
    }()

    static func timestamp(_ date: Date = Date()) -> String {
        timestampFormatter.string(from: date)
    }

    static func normalized(_ value: String, allowed: [String], fallback: String) -> String {
        allowed.contains(value) ? value : fallback
    }

    static func effectivePlatform(_ settings: LauncherSettings) -> PlatformKind {
        PlatformKind(rawValue: settings.platform) ?? .macOS
    }

    static func effectiveConfiguration(_ settings: LauncherSettings) -> BuildConfiguration {
        BuildConfiguration(rawValue: settings.configuration) ?? .release
    }

    static func catalogScene(_ settings: LauncherSettings, _ catalog: [SceneEntry]) -> SceneEntry? {
        catalog.first { $0.id == settings.sceneId }
    }

    static func effectiveSceneFile(_ settings: LauncherSettings, catalog: [SceneEntry]) -> String {
        switch settings.sceneId {
        case 2, 4:
            let typed = settings.sceneFile.trimmingCharacters(in: .whitespacesAndNewlines)
            if !typed.isEmpty { return typed }
            return catalogScene(settings, catalog)?.effectiveSceneFile ?? ""
        case 0 where settings.sandboxInput == SandboxInputChoice.scene.rawValue:
            return settings.sceneFile.trimmingCharacters(in: .whitespacesAndNewlines)
        default:
            return ""
        }
    }

    static func daySceneArguments(_ settings: LauncherSettings, catalog: [SceneEntry], platform: PlatformKind, timestamp: String) -> [String] {
        let api = platform == .simulator
            ? ApiChoice.metal.rawValue
            : normalized(settings.api, allowed: [ApiChoice.metal.rawValue, ApiChoice.vulkan.rawValue], fallback: ApiChoice.metal.rawValue)
        let postProcess = normalized(settings.postProcess, allowed: [PostProcessChoice.compute.rawValue, PostProcessChoice.raster.rawValue], fallback: PostProcessChoice.compute.rawValue)
        let culling = normalized(settings.culling, allowed: CullingChoice.allCases.map { $0.rawValue }, fallback: CullingChoice.full.rawValue)
        let logLevel = normalized(settings.logLevel, allowed: LogLevelChoice.allCases.map { $0.rawValue }, fallback: LogLevelChoice.info.rawValue)

        var args: [String] = []
        args += ["--api", api]
        args += ["--postProcessMode", postProcess]
        if api == ApiChoice.metal.rawValue {
            var flow = normalized(settings.shaderFlow, allowed: ShaderFlowChoice.allCases.map { $0.rawValue }, fallback: ShaderFlowChoice.auto.rawValue)
            if platform == .simulator && flow == ShaderFlowChoice.spirv.rawValue {
                flow = ShaderFlowChoice.auto.rawValue // translator-free iOS build rejects spirv
            }
            args += ["--shaderFlow", flow]
        }
        if settings.debugFrames { args.append("--debugFrames") }
        if settings.replayEnabled {
            let path = settings.replayPath.trimmingCharacters(in: .whitespacesAndNewlines)
            if !path.isEmpty { args += ["--replaySnapshot", path] }
        }
        if settings.keepRunning { args.append("--keepRunning") }
        if settings.dumpEnabled {
            if settings.dumpTrigger == DumpTriggerChoice.frame.rawValue {
                args += ["--dumpSnapshot-frame", settings.dumpFrame.trimmingCharacters(in: .whitespaces)]
            } else {
                args += ["--dumpSnapshot-seconds", settings.dumpSeconds.trimmingCharacters(in: .whitespaces)]
            }
        }
        args += ["--scene", String(settings.sceneId)]
        if settings.sceneId == 1 && settings.benchmark && platform == .macOS {
            if settings.benchmarkMode == BenchmarkModeChoice.matrix.rawValue {
                args += ["--benchmarkMatrix", "--benchmarkSeconds", benchmarkSeconds,
                         "--benchmarkReport", "benchmark_reports/dayscene_matrix_\(timestamp)/DayScene_Benchmark_Report.md"]
            } else {
                args += ["--benchmark", "--benchmarkSeconds", benchmarkSeconds]
            }
        }
        args += ["--culling", culling]
        switch settings.sceneId {
        case 0:
            if settings.sandboxInput == SandboxInputChoice.scene.rawValue {
                let file = effectiveSceneFile(settings, catalog: catalog)
                if !file.isEmpty { args += ["--sceneFile", file] }
            } else {
                let model = settings.model.trimmingCharacters(in: .whitespacesAndNewlines)
                if !model.isEmpty { args += ["--model", model] }
            }
        case 2, 4:
            let file = effectiveSceneFile(settings, catalog: catalog)
            if !file.isEmpty { args += ["--sceneFile", file] }
        case 3:
            let model = settings.model.trimmingCharacters(in: .whitespacesAndNewlines)
            if !model.isEmpty { args += ["--model", model] }
        default:
            break
        }
        if platform == .macOS {
            if settings.fullscreen { args.append("--fullscreen") }
            let width = settings.width.trimmingCharacters(in: .whitespaces)
            let height = settings.height.trimmingCharacters(in: .whitespaces)
            if !width.isEmpty && !height.isEmpty { args += ["--width", width, "--height", height] }
        }
        args += ["--logLevel", logLevel]
        if settings.logToFile {
            args += ["--logFile", "logs/T850_\(timestamp)_\(api).log"]
        }
        if settings.telemetry && platform == .macOS {
            args += ["--telemetry", "--telemetryFrequencyFrames", settings.telemetryFrequency.trimmingCharacters(in: .whitespaces),
                     "--telemetryOutput", "logs/perf_telemetry.json"]
        }
        return args
    }

    static func editorArguments(_ settings: LauncherSettings, platform: PlatformKind, timestamp: String) -> [String] {
        let api = platform == .simulator
            ? ApiChoice.metal.rawValue
            : normalized(settings.api, allowed: [ApiChoice.metal.rawValue, ApiChoice.vulkan.rawValue], fallback: ApiChoice.metal.rawValue)
        let logLevel = normalized(settings.logLevel, allowed: LogLevelChoice.allCases.map { $0.rawValue }, fallback: LogLevelChoice.info.rawValue)
        var args = ["--api", api]
        if api == ApiChoice.metal.rawValue {
            args += ["--shaderFlow", normalized(settings.shaderFlow, allowed: ShaderFlowChoice.allCases.map { $0.rawValue }, fallback: ShaderFlowChoice.auto.rawValue)]
        }
        if platform == .macOS {
            args += ["--width", settings.width.trimmingCharacters(in: .whitespaces),
                     "--height", settings.height.trimmingCharacters(in: .whitespaces)]
        }
        args += ["--logLevel", logLevel]
        if settings.logToFile {
            args += ["--logFile", "logs/T8ditor_\(timestamp)_\(api).log"]
        }
        return args
    }

    static func packageCommand(_ settings: LauncherSettings, catalog: [SceneEntry], context: PackageContext,
                               target: LaunchTarget, timestamp: String) -> CommandSpec {
        var args: [String]
        switch target {
        case .dayScene:
            args = daySceneArguments(settings, catalog: catalog, platform: .macOS, timestamp: timestamp)
        case .editor:
            args = ["--editor"] + editorArguments(settings, platform: .macOS, timestamp: timestamp)
        }
        return CommandSpec(executablePath: context.t850Sh.path, arguments: args,
                           workingDirectory: context.packageDir, displayPrefix: nil)
    }

    static func sourceCommand(_ settings: LauncherSettings, catalog: [SceneEntry], context: SourceContext,
                              target: LaunchTarget, timestamp: String) -> CommandSpec? {
        let platform = effectivePlatform(settings)
        let config = effectiveConfiguration(settings).rawValue
        let runtime = context.runtimeDir(configuration: config)
        if platform == .simulator {
            guard target == .dayScene else { return nil }
            let app = context.simulatorAppURL(configuration: config)
            let dayArgs = daySceneArguments(settings, catalog: catalog, platform: .simulator, timestamp: timestamp)
            var args = ["--app", app.path]
            if !dayArgs.isEmpty { args.append("--"); args += dayArgs }
            return CommandSpec(executablePath: context.simulatorScript.path, arguments: args,
                               workingDirectory: context.sourceRoot, displayPrefix: nil)
        }
        let executable = target == .dayScene ? context.daySceneURL(configuration: config) : context.editorURL(configuration: config)
        let args = target == .dayScene
            ? daySceneArguments(settings, catalog: catalog, platform: .macOS, timestamp: timestamp)
            : editorArguments(settings, platform: .macOS, timestamp: timestamp)
        return CommandSpec(executablePath: executable.path, arguments: args, workingDirectory: runtime,
                           displayPrefix: "cd \(ShellQuote.quote(runtime.path)) && ")
    }

    static func buildCommand(context: SourceContext, platform: PlatformKind, configuration: BuildConfiguration, rebuild: Bool) -> CommandSpec {
        let script = platform == .simulator ? context.buildIOSScript : context.buildMacScript
        var args = [script.path, "--configuration", configuration.rawValue]
        if platform == .simulator { args.append("--simulator-only") }
        if rebuild { args.append("--clean") }
        return CommandSpec(executablePath: "/bin/bash", arguments: args, workingDirectory: context.sourceRoot, displayPrefix: nil)
    }

    static func downloadCommand(mode: DetectedMode, environment: [String: String] = ProcessInfo.processInfo.environment) -> CommandSpec? {
        switch mode {
        case .package(let context):
            return CommandSpec(executablePath: context.t850Sh.path, arguments: ["--download-only"],
                               workingDirectory: context.packageDir, displayPrefix: nil)
        case .source(let context):
            guard AssetLookup.fileIsExecutable(context.downloader) || FileManager.default.fileExists(atPath: context.downloader.path) else { return nil }
            return CommandSpec(executablePath: "/usr/bin/env", arguments: ["python3", context.downloader.path, "--root", context.sourceRoot.path],
                               workingDirectory: context.sourceRoot, displayPrefix: nil)
        case .translocationUnresolved:
            return nil
        }
    }

    // MARK: Validation

    static func parsePositiveInt(_ value: String) -> Int? {
        guard let parsed = Int(value.trimmingCharacters(in: .whitespaces)), parsed > 0 else { return nil }
        return parsed
    }

    static func parseNonNegativeInt(_ value: String) -> Int? {
        guard let parsed = Int(value.trimmingCharacters(in: .whitespaces)), parsed >= 0 else { return nil }
        return parsed
    }

    static func parseNonNegativeDouble(_ value: String) -> Double? {
        guard let parsed = Double(value.trimmingCharacters(in: .whitespaces)), parsed >= 0, parsed.isFinite else { return nil }
        return parsed
    }

    static func assetDirs(for mode: DetectedMode) -> [URL] {
        switch mode {
        case .package(let context): return context.assetDirs
        case .source(let context): return context.assetDirs
        case .translocationUnresolved: return []
        }
    }

    static func modelDirs(for mode: DetectedMode) -> [URL] {
        switch mode {
        case .package(let context): return context.modelDirs
        case .source(let context): return context.modelDirs
        case .translocationUnresolved: return []
        }
    }

    static func replayPathExists(_ path: String, mode: DetectedMode, settings: LauncherSettings) -> Bool {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let fm = FileManager.default
        if trimmed.hasPrefix("/") { return fm.fileExists(atPath: trimmed) }
        var roots: [URL] = []
        switch mode {
        case .package(let context):
            roots = [context.dataDir, context.packageDir]
        case .source(let context):
            let config = effectiveConfiguration(settings).rawValue
            roots = [context.runtimeDir(configuration: config), context.sourceRoot]
        case .translocationUnresolved:
            roots = []
        }
        for root in roots {
            if fm.fileExists(atPath: root.appendingPathComponent(trimmed).path) { return true }
        }
        return false
    }

    static func validate(_ settings: LauncherSettings, mode: DetectedMode, target: LaunchTarget) -> ValidationResult {
        switch mode {
        case .translocationUnresolved:
            return ValidationResult(ok: false, message: LauncherText.translocationMessage)
        case .package(let context):
            return validatePackage(settings, context: context, target: target)
        case .source(let context):
            return validateSource(settings, context: context, target: target)
        }
    }

    private static func validateCommonRuntimeFields(_ settings: LauncherSettings, platform: PlatformKind) -> ValidationResult? {
        if platform == .macOS {
            if parsePositiveInt(settings.width) == nil || parsePositiveInt(settings.height) == nil {
                return ValidationResult(ok: false, message: "Width and height must be positive integers.")
            }
        }
        if settings.dumpEnabled {
            if settings.dumpTrigger == DumpTriggerChoice.frame.rawValue {
                if parseNonNegativeInt(settings.dumpFrame) == nil {
                    return ValidationResult(ok: false, message: "Dump frame must be a non-negative integer.")
                }
            } else if parseNonNegativeDouble(settings.dumpSeconds) == nil {
                return ValidationResult(ok: false, message: "Dump seconds must be a non-negative number.")
            }
        }
        if settings.replayEnabled && settings.replayPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ValidationResult(ok: false, message: "Replay snapshot path is empty.")
        }
        if platform == .macOS && settings.telemetry && parseNonNegativeInt(settings.telemetryFrequency) == nil {
            return ValidationResult(ok: false, message: "Telemetry frequency must be a non-negative integer.")
        }
        return nil
    }

    private static func validateSceneFiles(_ settings: LauncherSettings, catalog: [SceneEntry], mode: DetectedMode) -> ValidationResult? {
        let assetDirs = assetDirs(for: mode)
        switch settings.sceneId {
        case 0 where settings.sandboxInput == SandboxInputChoice.scene.rawValue:
            let file = effectiveSceneFile(settings, catalog: catalog)
            if file.isEmpty { return ValidationResult(ok: false, message: "Scene file is not selected.") }
            if !AssetLookup.assetExists(file, assetDirs: assetDirs) {
                return ValidationResult(ok: false, message: "Scene file not found: \(file)")
            }
        case 2, 4:
            let file = effectiveSceneFile(settings, catalog: catalog)
            if file.isEmpty { return ValidationResult(ok: false, message: "Scene file is not selected.") }
            if !AssetLookup.assetExists(file, assetDirs: assetDirs) {
                return ValidationResult(ok: false, message: "Scene file not found: \(file)")
            }
        case 0, 3:
            let model = settings.model.trimmingCharacters(in: .whitespacesAndNewlines)
            if model.isEmpty { return ValidationResult(ok: false, message: "No model is selected.") }
            if !AssetLookup.assetExists(model, assetDirs: assetDirs) {
                return ValidationResult(ok: false, message: "Model not found: \(model)")
            }
        default:
            break
        }
        if settings.replayEnabled {
            let path = settings.replayPath.trimmingCharacters(in: .whitespacesAndNewlines)
            if !path.isEmpty && !replayPathExists(path, mode: mode, settings: settings) {
                return ValidationResult(ok: false, message: "Replay snapshot not found: \(path)")
            }
        }
        return nil
    }

    private static func validatePackage(_ settings: LauncherSettings, context: PackageContext, target: LaunchTarget) -> ValidationResult {
        guard AssetLookup.fileIsExecutable(context.t850Sh) else {
            return ValidationResult(ok: false, message: "T850.sh is not executable: \(context.t850Sh.path). " + LauncherText.gatekeeperHelp)
        }
        if let failure = validateCommonRuntimeFields(settings, platform: .macOS) { return failure }
        switch target {
        case .editor:
            guard AssetLookup.fileIsExecutable(context.editorURL) else {
                return ValidationResult(ok: false, message: "T8ditor not found: \(context.editorURL.path)")
            }
            return ValidationResult(ok: true, message: "Ready to run")
        case .dayScene:
            if let failure = validateSceneFiles(settings, catalog: SceneCatalogLoader.current(), mode: .package(context)) {
                return failure
            }
            guard AssetLookup.fileIsExecutable(context.daySceneURL) else {
                return ValidationResult(ok: false, message: "DayScene not found: \(context.daySceneURL.path).")
            }
            return ValidationResult(ok: true, message: "Ready to run")
        }
    }

    private static func validateSource(_ settings: LauncherSettings, context: SourceContext, target: LaunchTarget) -> ValidationResult {
        let platform = effectivePlatform(settings)
        let config = effectiveConfiguration(settings).rawValue
        if let failure = validateCommonRuntimeFields(settings, platform: platform) { return failure }
        if target == .editor {
            if platform == .simulator {
                return ValidationResult(ok: false, message: "T8ditor is not built for iPhone Simulator.")
            }
            let runtime = context.runtimeDir(configuration: config)
            var isDir: ObjCBool = false
            if !FileManager.default.fileExists(atPath: runtime.path, isDirectory: &isDir) || !isDir.boolValue {
                return ValidationResult(ok: false, message: "Runtime folder not found: \(runtime.path). " + LauncherText.buildFirstPrefix)
            }
            let editor = context.editorURL(configuration: config)
            guard AssetLookup.fileIsExecutable(editor) else {
                return ValidationResult(ok: false, message: "T8ditor not found: \(editor.path). " + LauncherText.buildFirstPrefix)
            }
            return ValidationResult(ok: true, message: "Ready to run")
        }
        if let failure = validateSceneFiles(settings, catalog: SceneCatalogLoader.current(), mode: .source(context)) {
            return failure
        }
        if platform == .simulator {
            let app = context.simulatorAppURL(configuration: config)
            guard AssetLookup.fileIsExecutable(app.appendingPathComponent("DayScene")) else {
                return ValidationResult(ok: false, message: "Simulator app not found: \(app.path). " + LauncherText.buildFirstPrefix)
            }
            guard AssetLookup.fileIsExecutable(context.simulatorScript) else {
                return ValidationResult(ok: false, message: "Simulator launch script not found: \(context.simulatorScript.path)")
            }
            return ValidationResult(ok: true, message: "Ready to run")
        }
        let runtime = context.runtimeDir(configuration: config)
        var isDir: ObjCBool = false
        if !FileManager.default.fileExists(atPath: runtime.path, isDirectory: &isDir) || !isDir.boolValue {
            return ValidationResult(ok: false, message: "Runtime folder not found: \(runtime.path). " + LauncherText.buildFirstPrefix)
        }
        let dayScene = context.daySceneURL(configuration: config)
        guard AssetLookup.fileIsExecutable(dayScene) else {
            return ValidationResult(ok: false, message: "DayScene not found: \(dayScene.path). " + LauncherText.buildFirstPrefix)
        }
        return ValidationResult(ok: true, message: "Ready to run")
    }

    // MARK: Scene 2 / 4 notice (missing Quake file/models -> Download Assets)

    static func sceneFileNotice(_ settings: LauncherSettings, catalog: [SceneEntry], mode: DetectedMode) -> SceneFileNotice? {
        guard settings.sceneId == 2 || settings.sceneId == 4 ||
              (settings.sceneId == 0 && settings.sandboxInput == SandboxInputChoice.scene.rawValue) else {
            return nil
        }
        let file = effectiveSceneFile(settings, catalog: catalog)
        guard !file.isEmpty else { return nil }
        let assetDirs = assetDirs(for: mode)
        if !AssetLookup.assetExists(file, assetDirs: assetDirs) {
            return SceneFileNotice(message: "Scene file is missing: \(file). Click Download Assets to fetch the missing assets, or pick another .t8scene file.",
                                   suggestDownload: true)
        }
        if settings.sceneId == 2 || settings.sceneId == 4 {
            if file.lowercased().contains("q3/"),
               !AssetLookup.assetExists("Models/Q3/q3dm6.glb", assetDirs: assetDirs) {
                return SceneFileNotice(message: "Quake map models are not downloaded yet (Models/Q3/q3dm6.glb is missing). Click Download Assets to fetch them.",
                                       suggestDownload: true)
            }
        }
        return nil
    }
}

enum SceneCatalogLoader {
    private static var cached: [SceneEntry] = []
    private static var loaded = false

    static func current(bundle: Bundle = .main) -> [SceneEntry] {
        if loaded { return cached }
        loaded = true
        guard let url = SceneCatalog.bundledURL(bundle: bundle),
              let scenes = try? SceneCatalog.load(from: url) else {
            cached = []
            return cached
        }
        cached = scenes
        return cached
    }
}
