import Foundation
import Darwin

// MARK: - Gatekeeper translocation (Security.framework, loaded with dlsym)

enum SecurityTranslocate {
    typealias IsTranslocatedFn = @convention(c) (CFURL, UnsafeMutablePointer<Bool>?, UnsafeMutablePointer<Unmanaged<CFError>?>?) -> Bool
    typealias OriginalPathFn = @convention(c) (CFURL, UnsafeMutablePointer<Unmanaged<CFError>?>?) -> Unmanaged<CFURL>?

    private static let handle: UnsafeMutableRawPointer? = {
        dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_LAZY | RTLD_LOCAL)
    }()

    private static let isTranslocatedFn: IsTranslocatedFn? = {
        guard let handle = handle, let symbol = dlsym(handle, "SecTranslocateIsTranslocatedURL") else { return nil }
        return unsafeBitCast(symbol, to: IsTranslocatedFn?.self)
    }()

    private static let originalPathFn: OriginalPathFn? = {
        guard let handle = handle, let symbol = dlsym(handle, "SecTranslocateCreateOriginalPathForURL") else { return nil }
        return unsafeBitCast(symbol, to: OriginalPathFn?.self)
    }()

    static var symbolsAvailable: Bool {
        isTranslocatedFn != nil && originalPathFn != nil
    }

    static func isTranslocated(_ url: URL) -> Bool {
        guard let fn = isTranslocatedFn else { return false }
        var flag = false
        var error: Unmanaged<CFError>?
        let ok = fn(url as CFURL, &flag, &error)
        return ok && flag
    }

    static func originalPath(for url: URL) -> URL? {
        guard let fn = originalPathFn else { return nil }
        var error: Unmanaged<CFError>?
        guard let result = fn(url as CFURL, &error) else { return nil }
        return result.takeRetainedValue() as URL
    }

    static func originalBundleURL(for appBundle: URL) -> URL? {
        let current = appBundle.standardizedFileURL
        guard isTranslocated(current), let original = originalPath(for: current) else { return nil }
        let resolved = original.standardizedFileURL
        if resolved.path == current.path { return nil }
        return resolved
    }
}

// MARK: - Locations

struct PackageContext: Equatable {
    let appBundle: URL
    let packageDir: URL
    let dataDir: URL

    var t850Sh: URL { packageDir.appendingPathComponent("T850.sh") }
    var packageAssets: URL { packageDir.appendingPathComponent("Assets") }
    var dataAssets: URL { dataDir.appendingPathComponent("Assets") }
    var assetDirs: [URL] { [packageAssets, dataAssets] }
    var modelDirs: [URL] { assetDirs.map { $0.appendingPathComponent("Models") } }
    var sceneDirs: [URL] { assetDirs.map { $0.appendingPathComponent("Scenes") } }
    var modelAssetsDir: URL { packageAssets.appendingPathComponent("Models") }
    var sceneAssetsDir: URL { packageAssets.appendingPathComponent("Scenes") }
    var daySceneURL: URL { packageDir.appendingPathComponent("DayScene") }
    var editorURL: URL { packageDir.appendingPathComponent("T8ditor") }
}

struct SourceContext: Equatable {
    let sourceRoot: URL

    var assetsDir: URL { sourceRoot.appendingPathComponent("Assets") }
    var assetDirs: [URL] { [assetsDir] }
    var modelDirs: [URL] { [assetsDir.appendingPathComponent("Models")] }
    var sceneDirs: [URL] { [assetsDir.appendingPathComponent("Scenes")] }
    var modelAssetsDir: URL { assetsDir.appendingPathComponent("Models") }
    var sceneAssetsDir: URL { assetsDir.appendingPathComponent("Scenes") }
    var buildMacScript: URL { sourceRoot.appendingPathComponent("scripts/macos/BuildMacRelease.sh") }
    var buildIOSScript: URL { sourceRoot.appendingPathComponent("scripts/ios/BuildIOS.sh") }
    var simulatorScript: URL { sourceRoot.appendingPathComponent("scripts/ios/RunIOSSimulator.sh") }
    var downloader: URL { sourceRoot.appendingPathComponent("steamdeck/DownloadCloudAssets.py") }

    func runtimeDir(configuration: String) -> URL {
        sourceRoot.appendingPathComponent("bin/macOS/\(configuration)")
    }

    func daySceneURL(configuration: String) -> URL {
        runtimeDir(configuration: configuration).appendingPathComponent("DayScene")
    }

    func editorURL(configuration: String) -> URL {
        runtimeDir(configuration: configuration).appendingPathComponent("T8ditor")
    }

    func simulatorAppURL(configuration: String) -> URL {
        sourceRoot.appendingPathComponent("bin/iOS-Simulator/\(configuration)/DayScene.app")
    }
}

enum DetectedMode: Equatable {
    case package(PackageContext)
    case source(SourceContext)
    case translocationUnresolved(appBundle: URL, originalAppBundle: URL?)

    var kind: LaunchModeKind? {
        switch self {
        case .package: return .package
        case .source: return .source
        case .translocationUnresolved: return nil
        }
    }
}

struct ModeDetector {
    var fileExists: (URL) -> Bool
    var isDirectory: (URL) -> Bool
    var translocatedOriginal: (URL) -> URL?

    static func live() -> ModeDetector {
        let fm = FileManager.default
        return ModeDetector(
            fileExists: { fm.fileExists(atPath: $0.path) },
            isDirectory: { url in
                var isDir: ObjCBool = false
                return fm.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
            },
            translocatedOriginal: { SecurityTranslocate.originalBundleURL(for: $0) }
        )
    }

    static func defaultDataDir(environment: [String: String]) -> URL {
        if let override = environment["T850_MACOS_DATA_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        let home = environment["HOME"] ?? NSHomeDirectory()
        return URL(fileURLWithPath: home).appendingPathComponent("Library/Application Support/T850/DayScene")
    }

    private func sourceRoot(for bundle: URL) -> URL? {
        var directory = bundle.deletingLastPathComponent().standardizedFileURL
        for _ in 0..<10 {
            let markers = [
                directory.appendingPathComponent("T850.sln"),
                directory.appendingPathComponent("scripts/macos/BuildMacRelease.sh"),
                directory.appendingPathComponent("scripts/ios/BuildIOS.sh"),
                directory.appendingPathComponent("scripts/scenes.json"),
            ]
            if markers.allSatisfy({ fileExists($0) }) {
                return directory
            }
            let parent = directory.deletingLastPathComponent()
            if parent.path == directory.path { break }
            directory = parent
        }
        return nil
    }

    func detect(appBundle: URL, environment: [String: String] = ProcessInfo.processInfo.environment) -> DetectedMode {
        let current = appBundle.standardizedFileURL
        let original = translocatedOriginal(current)?.standardizedFileURL
        var candidates: [URL] = []
        if let original { candidates.append(original) }
        candidates.append(current)

        for candidate in candidates {
            let parent = candidate.deletingLastPathComponent()
            if fileExists(parent.appendingPathComponent("T850.sh")) {
                return .package(PackageContext(appBundle: current, packageDir: parent,
                                               dataDir: ModeDetector.defaultDataDir(environment: environment)))
            }
        }
        for candidate in candidates {
            if let root = sourceRoot(for: candidate) {
                return .source(SourceContext(sourceRoot: root))
            }
        }
        return .translocationUnresolved(appBundle: current, originalAppBundle: original)
    }
}

// MARK: - Current app bundle

func currentAppBundleURL() -> URL {
    let bundle = Bundle.main.bundleURL
    if bundle.pathExtension == "app" { return bundle.standardizedFileURL }
    let executable = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
    var url = executable.standardizedFileURL
    for _ in 0..<3 { url = url.deletingLastPathComponent() }
    return url
}

// MARK: - Asset lookup and discovery

enum AssetLookup {
    static func resolvePath(_ value: String, assetDirs: [URL], fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> URL? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("/") {
            let url = URL(fileURLWithPath: trimmed)
            return fileExists(url) ? url : nil
        }
        var variants = [trimmed]
        if trimmed.hasPrefix("Assets/") {
            variants.append(String(trimmed.dropFirst("Assets/".count)))
        } else {
            variants.append("Assets/" + trimmed)
        }
        for root in assetDirs {
            for variant in variants {
                let url = root.appendingPathComponent(variant)
                if fileExists(url) { return url }
            }
        }
        return nil
    }

    static func assetExists(_ value: String, assetDirs: [URL]) -> Bool {
        resolvePath(value, assetDirs: assetDirs) != nil
    }

    static func discoverModels(modelDirs: [URL], sceneDirs _: [URL] = []) -> [String] {
        var found = Set<String>()
        let fm = FileManager.default
        for modelsDir in modelDirs {
            guard let enumerator = fm.enumerator(at: modelsDir, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { continue }
            for case let url as URL in enumerator {
                let ext = url.pathExtension.lowercased()
                guard ext == "glb" || ext == "gltf" else { continue }
                if url.path.contains("/.t8cache/") { continue }
                if let relative = relativePath(of: url, under: modelsDir) {
                    found.insert("Models/" + relative)
                }
            }
        }
        return found.sorted()
    }

    static func discoverSceneFiles(sceneDirs: [URL]) -> [String] {
        var found = Set<String>()
        let fm = FileManager.default
        for scenesDir in sceneDirs {
            guard let enumerator = fm.enumerator(at: scenesDir, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { continue }
            for case let url as URL in enumerator {
                guard url.pathExtension.lowercased() == "t8scene" else { continue }
                if let relative = relativePath(of: url, under: scenesDir) {
                    found.insert("Scenes/" + relative)
                }
            }
        }
        return found.sorted()
    }

    static func relativePath(of url: URL, under root: URL) -> String? {
        let rootPath = root.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        guard path.hasPrefix(prefix) else { return nil }
        return String(path.dropFirst(prefix.count))
    }

    static func fileIsExecutable(_ url: URL) -> Bool {
        FileManager.default.isExecutableFile(atPath: url.path)
    }
}
