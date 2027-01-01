import Foundation

enum LauncherCLI {
    private static func writeError(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }

    static func printCommand(arguments: [String]) -> Bool {
        let environment = ProcessInfo.processInfo.environment
        let bundle = currentAppBundleURL()
        let detector = ModeDetector.live()
        let mode = detector.detect(appBundle: bundle, environment: environment)
        guard let kind = mode.kind else {
            writeError(LauncherText.translocationMessage)
            return false
        }
        let catalog = SceneCatalogLoader.current()
        guard !catalog.isEmpty else {
            writeError("T850Launcher: scene catalog (scenes.json) is missing from the app bundle.")
            return false
        }
        let store = SettingsStore(defaults: SettingsStore.defaultDefaults(environment: environment))
        var settings = store.load(mode: kind)
        var target: LaunchTarget = .dayScene
        var sceneOverridden = false
        var sceneFileOverridden = false

        var index = 1
        let args = arguments
        func nextValue(_ option: String) -> String? {
            guard index + 1 < args.count else {
                writeError("T850Launcher: \(option) requires a value.")
                return nil
            }
            index += 1
            return args[index]
        }

        while index < args.count {
            let arg = args[index]
            switch arg {
            case "--print-command", "--selftest":
                break
            case "--editor":
                target = .editor
            case "--platform":
                guard let value = nextValue(arg) else { return false }
                let lowered = value.lowercased()
                if lowered == "macos" || lowered == "mac" { settings.platform = PlatformKind.macOS.rawValue }
                else if lowered == "simulator" || lowered == "iphone" || lowered == "ios" || lowered == "iphone simulator" { settings.platform = PlatformKind.simulator.rawValue }
                else { writeError("T850Launcher: unknown platform '\(value)' (use macos or simulator)."); return false }
            case "--configuration", "--config":
                guard let value = nextValue(arg) else { return false }
                let lowered = value.lowercased()
                if lowered == "release" { settings.configuration = BuildConfiguration.release.rawValue }
                else if lowered == "debug" { settings.configuration = BuildConfiguration.debug.rawValue }
                else { writeError("T850Launcher: unknown configuration '\(value)' (use Release or Debug)."); return false }
            case "--scene":
                guard let value = nextValue(arg), let scene = Int(value) else {
                    writeError("T850Launcher: --scene requires an integer."); return false
                }
                settings.sceneId = scene
                sceneOverridden = true
            case "--api":
                guard let value = nextValue(arg) else { return false }
                settings.api = value
            case "--shaderFlow":
                guard let value = nextValue(arg) else { return false }
                settings.shaderFlow = value
            case "--postProcessMode":
                guard let value = nextValue(arg) else { return false }
                settings.postProcess = value
            case "--culling":
                guard let value = nextValue(arg) else { return false }
                settings.culling = value
            case "--model":
                guard let value = nextValue(arg) else { return false }
                settings.model = value
            case "--sceneFile":
                guard let value = nextValue(arg) else { return false }
                settings.sceneFile = value
                sceneFileOverridden = true
            case "--sandbox":
                guard let value = nextValue(arg) else { return false }
                settings.sandboxInput = value
            case "--width":
                guard let value = nextValue(arg) else { return false }
                settings.width = value
            case "--height":
                guard let value = nextValue(arg) else { return false }
                settings.height = value
            case "--fullscreen":
                settings.fullscreen = true
            case "--windowed":
                settings.fullscreen = false
            case "--logLevel", "--log-level":
                guard let value = nextValue(arg) else { return false }
                settings.logLevel = value
            case "--logFile", "--log-file":
                settings.logToFile = true
            case "--no-logFile", "--no-log-file":
                settings.logToFile = false
            case "--telemetry":
                settings.telemetry = true
            case "--no-telemetry":
                settings.telemetry = false
            case "--telemetryFrequencyFrames":
                guard let value = nextValue(arg) else { return false }
                settings.telemetryFrequency = value
            case "--dump":
                settings.dumpEnabled = true
            case "--dump-seconds", "--dumpSeconds":
                guard let value = nextValue(arg) else { return false }
                settings.dumpEnabled = true
                settings.dumpTrigger = DumpTriggerChoice.seconds.rawValue
                settings.dumpSeconds = value
            case "--dump-frame", "--dumpFrame":
                guard let value = nextValue(arg) else { return false }
                settings.dumpEnabled = true
                settings.dumpTrigger = DumpTriggerChoice.frame.rawValue
                settings.dumpFrame = value
            case "--debugFrames":
                settings.debugFrames = true
            case "--replaySnapshot":
                guard let value = nextValue(arg) else { return false }
                settings.replayEnabled = true
                settings.replayPath = value
            case "--keepRunning":
                settings.keepRunning = true
            case "--benchmark":
                settings.benchmark = true
                settings.benchmarkMode = BenchmarkModeChoice.single.rawValue
            case "--benchmarkMatrix":
                settings.benchmark = true
                settings.benchmarkMode = BenchmarkModeChoice.matrix.rawValue
            default:
                writeError("T850Launcher: unknown --print-command option '\(arg)'.")
                return false
            }
            index += 1
        }

        if !catalog.contains(where: { $0.id == settings.sceneId }) {
            let ids = catalog.map { String($0.id) }.joined(separator: ", ")
            writeError("T850Launcher: scene \(settings.sceneId) is not in the catalog (available: \(ids)).")
            return false
        }
        if sceneOverridden && !sceneFileOverridden {
            if let entry = catalog.first(where: { $0.id == settings.sceneId }), let file = entry.effectiveSceneFile {
                settings.sceneFile = file
            }
        }

        let timestamp = Commands.timestamp()
        let spec: CommandSpec?
        switch mode {
        case .package(let context):
            spec = Commands.packageCommand(settings, catalog: catalog, context: context, target: target, timestamp: timestamp)
        case .source(let context):
            spec = Commands.sourceCommand(settings, catalog: catalog, context: context, target: target, timestamp: timestamp)
        case .translocationUnresolved:
            spec = nil
        }
        guard let spec else {
            if target == .editor {
                writeError("T850Launcher: T8ditor is not built for iPhone Simulator.")
            } else {
                writeError(LauncherText.translocationMessage)
            }
            return false
        }
        print(spec.display)
        return true
    }
}
