import Foundation
import Darwin

// MARK: - Errors and shared message text

enum LauncherError: Error, LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self {
        case .message(let value): return value
        }
    }
}

enum LauncherText {
    // Same words as the Gatekeeper section in documentation/development/ci.md.
    static let gatekeeperHelp = """
    Release packages are ad-hoc signed, not Developer ID signed or notarised. On another Mac, unzip the folder and allow the blocked item in System Settings → Privacy & Security with Open Anyway. Do not disable Gatekeeper. Terminal users can instead remove the download quarantine attribute once with xattr -dr com.apple.quarantine T850-macOS-arm64-Release (or xattr -d com.apple.quarantine DayScene T8ditor T850.sh T850Launcher.app lib/*.dylib), then run ./T850.sh (or open T850Launcher.app again).
    """

    static let translocationMessage = """
    T850Launcher.app could not find T850.sh in the folder it was opened from. Keep T850Launcher.app, T850.sh and the other files together in the unzipped T850-macOS-arm64-Release folder.

    \(gatekeeperHelp)
    """

    static let buildFirstPrefix = "Build first (click BUILD)."
}

// MARK: - Scene catalog (single source: scripts/scenes.json, bundled as a resource)

struct SceneEntry: Codable, Equatable, Identifiable {
    let id: Int
    let name: String
    let sceneFile: String?
    let web: Bool?

    var effectiveSceneFile: String? {
        guard let file = sceneFile, !file.isEmpty else { return nil }
        return file
    }
}

private struct SceneCatalogFile: Codable {
    let scenes: [SceneEntry]
}

enum SceneCatalog {
    static func load(from url: URL) throws -> [SceneEntry] {
        let data = try Data(contentsOf: url)
        let file = try JSONDecoder().decode(SceneCatalogFile.self, from: data)
        guard !file.scenes.isEmpty else {
            throw LauncherError.message("Scene catalog is empty: \(url.path)")
        }
        return file.scenes.sorted { $0.id < $1.id }
    }

    static func bundledURL(bundle: Bundle = .main) -> URL? {
        if let url = bundle.url(forResource: "scenes", withExtension: "json") {
            return url
        }
        let fallback = bundle.bundleURL.appendingPathComponent("Contents/Resources/scenes.json")
        return FileManager.default.fileExists(atPath: fallback.path) ? fallback : nil
    }
}

// MARK: - Choices

enum LaunchModeKind: Equatable {
    case package
    case source
}

enum PlatformKind: String, CaseIterable, Identifiable {
    case macOS = "macos"
    case simulator = "simulator"
    var id: String { rawValue }
    var label: String { self == .macOS ? "macOS" : "iPhone Simulator" }
}

enum BuildConfiguration: String, CaseIterable, Identifiable {
    case release = "Release"
    case debug = "Debug"
    var id: String { rawValue }
}

enum ApiChoice: String, CaseIterable, Identifiable {
    case metal = "metal"
    case vulkan = "vulkan"
    var id: String { rawValue }
    var label: String { self == .metal ? "Metal" : "Vulkan via MoltenVK" }
}

enum ShaderFlowChoice: String, CaseIterable, Identifiable {
    case auto = "auto"
    case metal = "metal"
    case spirv = "spirv"
    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: return "Auto (native first, translator fallback)"
        case .metal: return "Native MSL (strict metal)"
        case .spirv: return "HLSL → SPIR-V → MSL (strict spirv)"
        }
    }
}

enum PostProcessChoice: String, CaseIterable, Identifiable {
    case compute = "compute"
    case raster = "raster"
    var id: String { rawValue }
    var label: String { self == .compute ? "Compute" : "Raster" }
}

enum CullingChoice: String, CaseIterable, Identifiable {
    case full = "full"
    case lazy = "lazy"
    case disabled = "disabled"
    var id: String { rawValue }
    var label: String {
        switch self {
        case .full: return "Enabled (Full on Load)"
        case .lazy: return "Lazy"
        case .disabled: return "Disabled"
        }
    }
}

enum LogLevelChoice: String, CaseIterable, Identifiable {
    case error = "error"
    case info = "info"
    case debug = "debug"
    case verbose = "verbose"
    case trace = "trace"
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

enum DumpTriggerChoice: String, CaseIterable, Identifiable {
    case seconds = "seconds"
    case frame = "frame"
    var id: String { rawValue }
}

enum BenchmarkModeChoice: String, CaseIterable, Identifiable {
    case single = "single"
    case matrix = "matrix"
    var id: String { rawValue }
}

enum SandboxInputChoice: String, CaseIterable, Identifiable {
    case model = "model"
    case scene = "scene"
    var id: String { rawValue }
    var label: String { self == .model ? "Single GLB model" : "Editor scene (.t8scene)" }
}

// MARK: - Settings (persisted in the app's own UserDefaults/Storage, never config.json)

protocol SettingsStorage: AnyObject {
    func data(forKey defaultName: String) -> Data?
    func set(_ value: Any?, forKey defaultName: String)
}

extension UserDefaults: SettingsStorage {}

final class InMemorySettingsStorage: SettingsStorage {
    private var values: [String: Any] = [:]

    func data(forKey defaultName: String) -> Data? {
        values[defaultName] as? Data
    }

    func set(_ value: Any?, forKey defaultName: String) {
        if let value {
            values[defaultName] = value
        } else {
            values.removeValue(forKey: defaultName)
        }
    }
}

struct LauncherSettings: Codable, Equatable {
    var api: String = ApiChoice.metal.rawValue
    var shaderFlow: String = ShaderFlowChoice.auto.rawValue
    var postProcess: String = PostProcessChoice.compute.rawValue
    var sceneId: Int = 7
    var fullscreen: Bool = false
    var culling: String = CullingChoice.full.rawValue
    var benchmark: Bool = false
    var benchmarkMode: String = BenchmarkModeChoice.single.rawValue
    var sandboxInput: String = SandboxInputChoice.model.rawValue
    var model: String = "Models/DamagedHelmet.glb"
    var sceneFile: String = ""
    var width: String = "1280"
    var height: String = "720"
    var dumpEnabled: Bool = false
    var dumpTrigger: String = DumpTriggerChoice.seconds.rawValue
    var dumpSeconds: String = "5"
    var dumpFrame: String = "300"
    var debugFrames: Bool = false
    var replayEnabled: Bool = false
    var replayPath: String = ""
    var keepRunning: Bool = false
    var logLevel: String = LogLevelChoice.info.rawValue
    var logToFile: Bool = false
    var telemetry: Bool = false
    var telemetryFrequency: String = "60"
    var platform: String = PlatformKind.macOS.rawValue
    var configuration: String = BuildConfiguration.release.rawValue

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = LauncherSettings()
        api = try c.decodeIfPresent(String.self, forKey: .api) ?? d.api
        shaderFlow = try c.decodeIfPresent(String.self, forKey: .shaderFlow) ?? d.shaderFlow
        postProcess = try c.decodeIfPresent(String.self, forKey: .postProcess) ?? d.postProcess
        sceneId = try c.decodeIfPresent(Int.self, forKey: .sceneId) ?? d.sceneId
        fullscreen = try c.decodeIfPresent(Bool.self, forKey: .fullscreen) ?? d.fullscreen
        culling = try c.decodeIfPresent(String.self, forKey: .culling) ?? d.culling
        benchmark = try c.decodeIfPresent(Bool.self, forKey: .benchmark) ?? d.benchmark
        benchmarkMode = try c.decodeIfPresent(String.self, forKey: .benchmarkMode) ?? d.benchmarkMode
        sandboxInput = try c.decodeIfPresent(String.self, forKey: .sandboxInput) ?? d.sandboxInput
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? d.model
        sceneFile = try c.decodeIfPresent(String.self, forKey: .sceneFile) ?? d.sceneFile
        width = try c.decodeIfPresent(String.self, forKey: .width) ?? d.width
        height = try c.decodeIfPresent(String.self, forKey: .height) ?? d.height
        dumpEnabled = try c.decodeIfPresent(Bool.self, forKey: .dumpEnabled) ?? d.dumpEnabled
        dumpTrigger = try c.decodeIfPresent(String.self, forKey: .dumpTrigger) ?? d.dumpTrigger
        dumpSeconds = try c.decodeIfPresent(String.self, forKey: .dumpSeconds) ?? d.dumpSeconds
        dumpFrame = try c.decodeIfPresent(String.self, forKey: .dumpFrame) ?? d.dumpFrame
        debugFrames = try c.decodeIfPresent(Bool.self, forKey: .debugFrames) ?? d.debugFrames
        replayEnabled = try c.decodeIfPresent(Bool.self, forKey: .replayEnabled) ?? d.replayEnabled
        replayPath = try c.decodeIfPresent(String.self, forKey: .replayPath) ?? d.replayPath
        keepRunning = try c.decodeIfPresent(Bool.self, forKey: .keepRunning) ?? d.keepRunning
        logLevel = try c.decodeIfPresent(String.self, forKey: .logLevel) ?? d.logLevel
        logToFile = try c.decodeIfPresent(Bool.self, forKey: .logToFile) ?? d.logToFile
        telemetry = try c.decodeIfPresent(Bool.self, forKey: .telemetry) ?? d.telemetry
        telemetryFrequency = try c.decodeIfPresent(String.self, forKey: .telemetryFrequency) ?? d.telemetryFrequency
        platform = try c.decodeIfPresent(String.self, forKey: .platform) ?? d.platform
        configuration = try c.decodeIfPresent(String.self, forKey: .configuration) ?? d.configuration
    }
}

struct SettingsStore {
    let storage: any SettingsStorage

    init(storage: any SettingsStorage) {
        self.storage = storage
    }

    init(defaults: UserDefaults = .standard) {
        self.storage = defaults
    }

    static func defaultDefaults(environment: [String: String] = ProcessInfo.processInfo.environment) -> UserDefaults {
        if let suite = environment["T850_LAUNCHER_PREFS_SUITE"], !suite.isEmpty,
           let defaults = UserDefaults(suiteName: suite) {
            return defaults
        }
        return .standard
    }

    private func key(for mode: LaunchModeKind) -> String {
        mode == .package ? "packageSettings.v1" : "sourceSettings.v1"
    }

    func load(mode: LaunchModeKind) -> LauncherSettings {
        guard let data = storage.data(forKey: key(for: mode)),
              let settings = try? JSONDecoder().decode(LauncherSettings.self, from: data) else {
            return LauncherSettings()
        }
        return settings
    }

    func save(_ settings: LauncherSettings, mode: LaunchModeKind) {
        if let data = try? JSONEncoder().encode(settings) {
            storage.set(data, forKey: key(for: mode))
        }
    }
}

// MARK: - Shell quoting

enum ShellQuote {
    static func quote(_ value: String) -> String {
        if value.isEmpty { return "''" }
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_@%+=:,./-")
        if value.unicodeScalars.allSatisfy({ safe.contains($0) }) {
            return value
        }
        return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func commandLine(_ argv: [String]) -> String {
        argv.map(quote).joined(separator: " ")
    }
}
