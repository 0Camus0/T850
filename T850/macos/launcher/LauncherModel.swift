import Foundation
import SwiftUI
import AppKit
import UniformTypeIdentifiers

final class AppModelHolder {
    static let shared = AppModelHolder()
    weak var model: LauncherModel?
}

final class WindowDelegateForwarder: NSObject, NSWindowDelegate {
    var original: NSWindowDelegate?
    var shouldClose: (() -> Bool)?

    override func responds(to aSelector: Selector!) -> Bool {
        if super.responds(to: aSelector) { return true }
        return original?.responds(to: aSelector) ?? false
    }

    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        if let original, original.responds(to: aSelector) { return original }
        return super.forwardingTarget(for: aSelector)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if let shouldClose, !shouldClose() { return false }
        if let original, original.responds(to: #selector(NSWindowDelegate.windowShouldClose(_:))) {
            return original.windowShouldClose?(sender) ?? true
        }
        return true
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var confirmedQuit = false
    private var attachedWindow = false
    private var forwarder: WindowDelegateForwarder?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        DispatchQueue.main.async { [weak self] in self?.attachWindow() }
    }

    private func attachWindow() {
        guard !attachedWindow, let window = NSApp.windows.first else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                guard let self, !self.attachedWindow else { return }
                if let window = NSApp.windows.first {
                    self.installForwarder(on: window)
                } else {
                    self.attachWindow()
                }
            }
            return
        }
        installForwarder(on: window)
    }

    private func installForwarder(on window: NSWindow) {
        let forwarder = WindowDelegateForwarder()
        forwarder.original = window.delegate
        forwarder.shouldClose = { [weak self] in
            self?.confirmStopIfBusy(reason: "A build or download") ?? true
        }
        self.forwarder = forwarder
        window.delegate = forwarder
        attachedWindow = true
        sizeInitialWindow(window)
    }

    private func sizeInitialWindow(_ window: NSWindow) {
        guard let screen = window.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        var frame = window.frame
        if frame.width > visible.width || frame.height > visible.height {
            frame.size.width = min(frame.width, visible.width)
            frame.size.height = min(frame.height, visible.height)
        }
        frame.origin.x = min(max(frame.minX, visible.minX), max(visible.minX, visible.maxX - frame.width))
        frame.origin.y = min(max(frame.minY, visible.minY), max(visible.minY, visible.maxY - frame.height))
        if frame != window.frame { window.setFrame(frame, display: true) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    private func confirmStopIfBusy(reason: String) -> Bool {
        MainActor.assumeIsolated {
            guard let model = AppModelHolder.shared.model, model.isBusy else { return true }
            if confirmedQuit { return true }
            let alert = NSAlert()
            alert.messageText = "\(reason) is still running"
            alert.informativeText = "Stop it and quit T850Launcher? The whole build/download process group will be stopped."
            alert.addButton(withTitle: "Stop and Quit")
            alert.addButton(withTitle: "Keep Running")
            let response = alert.runModal()
            if response == .alertFirstButtonReturn {
                model.cancelAllBusyWorkSynchronously()
                confirmedQuit = true
                return true
            }
            return false
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if confirmedQuit { return .terminateNow }
        if confirmStopIfBusy(reason: "A build or download") { return .terminateNow }
        return .terminateCancel
    }
}

@MainActor final class LauncherModel: ObservableObject {
    let mode: DetectedMode
    let catalog: [SceneEntry]
    let store: SettingsStore

    @Published var settings: LauncherSettings {
        didSet {
            guard !isLoading else { return }
            store.save(settings, mode: kind)
            if transientMessage != nil {
                transientMessage = nil
                transientIsError = false
            }
        }
    }

    @Published var modelOptions: [String] = []
    @Published var sceneFileOptions: [String] = []

    // Source build state
    @Published var buildOutput: String = ""
    @Published var isBuilding = false
    @Published var buildStatus: String = ""
    @Published var buildIsError = false
    @Published var isCancellingBuild = false

    // Asset download state (both modes)
    @Published var isDownloading = false
    @Published var downloadFraction: Double? = nil
    @Published var downloadOutput: String = ""
    @Published var downloadStatus: String = ""
    @Published var downloadIsError = false

    // Run / editor result / status
    @Published var transientMessage: String? = nil
    @Published var transientIsError = false
    @Published var runMessage: String? = nil
    @Published var runMessageIsError = false

    private var isLoading = true
    private var buildRunner: ProcessRunner?
    private var downloadRunner: ProcessRunner?
    private var shortRunRunner: ProcessRunner?
    private var runMonitors: [LaunchMonitor] = []
    private var buildCancelRequested = false
    private var downloadCancelRequested = false
    private var buildingPlatform: PlatformKind?
    private var buildingConfiguration: BuildConfiguration?
    private var downloadLineBuffer = ""
    private var shortRunOutput = ""
    @Published var isStartingSimulator = false

    var kind: LaunchModeKind { mode.kind ?? .package }

    init(detector: ModeDetector = .live(), environment: [String: String] = ProcessInfo.processInfo.environment,
         store: SettingsStore? = nil) {
        let detected = detector.detect(appBundle: currentAppBundleURL(), environment: environment)
        let kind = detected.kind ?? .package
        let resolvedStore = store ?? SettingsStore(defaults: SettingsStore.defaultDefaults(environment: environment))
        self.mode = detected
        self.store = resolvedStore
        self.catalog = SceneCatalogLoader.current()
        self.settings = resolvedStore.load(mode: kind)
        isLoading = false
        AppModelHolder.shared.model = self
        refreshAssetLists()
    }

    // MARK: Location helpers

    var assetDirs: [URL] { Commands.assetDirs(for: mode) }
    var modelDirs: [URL] { Commands.modelDirs(for: mode) }
    var sceneDirs: [URL] {
        switch mode {
        case .package(let context): return context.sceneDirs
        case .source(let context): return context.sceneDirs
        case .translocationUnresolved: return []
        }
    }

    var modelBrowserDirectory: URL? {
        modelDirs.first { FileManager.default.fileExists(atPath: $0.path) } ?? modelDirs.first
    }

    var sceneBrowserDirectory: URL? {
        sceneDirs.first { FileManager.default.fileExists(atPath: $0.path) } ?? sceneDirs.first
    }

    func refreshAssetLists() {
        modelOptions = AssetLookup.discoverModels(modelDirs: modelDirs)
        sceneFileOptions = AssetLookup.discoverSceneFiles(sceneDirs: sceneDirs)
    }

    // MARK: Settings changes

    func selectScene(_ id: Int) {
        var next = settings
        next.sceneId = id
        if let entry = catalog.first(where: { $0.id == id }), let file = entry.effectiveSceneFile {
            next.sceneFile = file
        }
        if id != 1 { next.benchmark = false }
        settings = next
    }

    func selectPlatform(_ platform: PlatformKind) {
        guard !isBuilding else { return }
        var next = settings
        next.platform = platform.rawValue
        if platform == .simulator && next.shaderFlow == ShaderFlowChoice.spirv.rawValue {
            next.shaderFlow = ShaderFlowChoice.auto.rawValue
        }
        if platform == .simulator && next.benchmark {
            next.benchmark = false
        }
        settings = next
    }

    func selectConfiguration(_ configuration: BuildConfiguration) {
        guard !isBuilding else { return }
        settings.configuration = configuration.rawValue
    }

    var platform: PlatformKind { Commands.effectivePlatform(settings) }
    var configuration: BuildConfiguration { Commands.effectiveConfiguration(settings) }

    var availableShaderFlows: [ShaderFlowChoice] {
        platform == .simulator ? [.auto, .metal] : ShaderFlowChoice.allCases
    }

    // MARK: Commands and validation

    func commandSpec(target: LaunchTarget, timestamp: String) -> CommandSpec? {
        switch mode {
        case .package(let context):
            return Commands.packageCommand(settings, catalog: catalog, context: context, target: target, timestamp: timestamp)
        case .source(let context):
            return Commands.sourceCommand(settings, catalog: catalog, context: context, target: target, timestamp: timestamp)
        case .translocationUnresolved:
            return nil
        }
    }

    var commandPreview: String {
        guard let spec = commandSpec(target: .dayScene, timestamp: Commands.timestamp()) else { return "" }
        return spec.display
    }

    func validation(for target: LaunchTarget) -> ValidationResult {
        Commands.validate(settings, mode: mode, target: target)
    }

    var sceneNotice: SceneFileNotice? {
        Commands.sceneFileNotice(settings, catalog: catalog, mode: mode)
    }

    var isBusy: Bool { isBuilding || isDownloading }

    var canRun: Bool { !isBusy && !isStartingSimulator && validation(for: .dayScene).ok }

    var showEditorButton: Bool {
        switch mode {
        case .translocationUnresolved: return false
        case .package: return true
        case .source: return platform == .macOS
        }
    }

    var statusText: String {
        if let transientMessage = transientMessage { return transientMessage }
        if isBuilding {
            return buildStatus.isEmpty ? "Build is running..." : buildStatus
        }
        let run = validation(for: .dayScene)
        if !run.ok { return run.message }
        if case .source = mode {
            let editor = validation(for: .editor)
            if platform == .simulator { return "Ready to run on iPhone Simulator" }
            return editor.ok ? "Ready to run (Scene + Editor)" : "Scene ready, Editor not found"
        }
        let editor = validation(for: .editor)
        return editor.ok ? "Ready to run (Scene + Editor)" : "Scene ready, Editor not found"
    }

    var statusIsError: Bool {
        if transientMessage != nil { return transientIsError }
        if case .translocationUnresolved = mode { return true }
        return !validation(for: .dayScene).ok
    }

    // MARK: RUN / EDITOR

    private func clearRunMessages() {
        transientMessage = nil
        transientIsError = false
        runMessage = nil
        runMessageIsError = false
        shortRunOutput = ""
    }

    func run(target: LaunchTarget = .dayScene) {
        guard !isStartingSimulator else { return }
        let result = validation(for: target)
        guard result.ok else {
            transientMessage = result.message
            transientIsError = true
            return
        }
        guard let spec = commandSpec(target: target, timestamp: Commands.timestamp()) else {
            transientMessage = LauncherText.translocationMessage
            transientIsError = true
            return
        }
        clearRunMessages()
        switch mode {
        case .translocationUnresolved:
            return
        case .package, .source:
            if case .source = mode, platform == .simulator {
                runOnSimulator(spec: spec)
                return
            }
            let monitor = LaunchMonitor(logName: target == .dayScene ? "dayscene" : "t8ditor")
            monitor.onExit = { [weak self, weak monitor] code, tail, elapsed, _ in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if let monitor { self.runMonitors.removeAll { $0 === monitor } }
                    self.handleRunExit(target: target, code: code, tail: tail, elapsed: elapsed)
                }
            }
            do {
                try monitor.start(spec)
                runMonitors.append(monitor)
                transientMessage = target == .dayScene ? "DayScene running..." : "T8ditor running..."
                transientIsError = false
            } catch {
                transientMessage = "Could not start \(target.label): \(error.localizedDescription)"
                transientIsError = true
            }
        }
    }

    private func runOnSimulator(spec: CommandSpec) {
        let runner = ProcessRunner()
        shortRunOutput = ""
        isStartingSimulator = true
        runner.onOutput = { [weak self] text in
            DispatchQueue.main.async { self?.shortRunOutput += text }
        }
        runner.onExit = { [weak self] code in
            DispatchQueue.main.async {
                guard let self else { return }
                self.shortRunRunner = nil
                self.isStartingSimulator = false
                let tail = self.shortRunOutput.split(whereSeparator: { $0 == "\n" || $0 == "\r" }).map(String.init).suffix(12)
                if code == 0 {
                    self.transientMessage = "Launched on iPhone Simulator."
                    self.transientIsError = false
                } else {
                    self.transientMessage = nil
                    var lines = ["Simulator launch failed (exit code \(code))."]
                    if !tail.isEmpty { lines.append("Last output:"); lines += tail }
                    self.runMessage = lines.joined(separator: "\n")
                    self.runMessageIsError = true
                }
            }
        }
        do {
            try runner.start(executablePath: spec.executablePath, arguments: spec.arguments, workingDirectory: spec.workingDirectory)
            shortRunRunner = runner
            transientMessage = "Launching on iPhone Simulator..."
            transientIsError = false
        } catch {
            isStartingSimulator = false
            transientMessage = "Could not start simulator script: \(error.localizedDescription)"
            transientIsError = true
        }
    }

    private func handleRunExit(target: LaunchTarget, code: Int32, tail: [String], elapsed: TimeInterval) {
        let report = RunExit.report(targetName: target.label, code: code, tail: tail, elapsed: elapsed)
        runMessage = report.message
        runMessageIsError = report.isError
        transientMessage = report.transient
        transientIsError = false
    }

    // MARK: Source build

    func build(rebuild: Bool) {
        guard case .source(let context) = mode else { return }
        guard !isBuilding, !isDownloading else { return }
        let platform = self.platform
        let config = configuration
        buildingPlatform = platform
        buildingConfiguration = config
        let spec = Commands.buildCommand(context: context, platform: platform, configuration: config, rebuild: rebuild)
        buildOutput = ""
        buildStatus = "\(rebuild ? "Rebuilding" : "Building") \(config.rawValue) (\(platform.label))..."
        buildIsError = false
        isBuilding = true
        isCancellingBuild = false
        buildCancelRequested = false
        let runner = ProcessRunner()
        runner.onOutput = { [weak self] text in
            DispatchQueue.main.async { self?.appendBuildOutput(text) }
        }
        runner.onExit = { [weak self] code in
            DispatchQueue.main.async { self?.finishBuild(code: code) }
        }
        do {
            try runner.start(executablePath: spec.executablePath, arguments: spec.arguments, workingDirectory: spec.workingDirectory)
            buildRunner = runner
            transientMessage = nil
            transientIsError = false
            runMessage = nil
        } catch {
            isBuilding = false
            buildingPlatform = nil
            buildingConfiguration = nil
            buildStatus = "Build failed to start: \(error.localizedDescription)"
            buildIsError = true
        }
    }

    func cancelBuild() {
        guard isBuilding else { return }
        buildCancelRequested = true
        isCancellingBuild = true
        buildStatus = "Cancelling build..."
        buildRunner?.cancelGracefully()
    }

    private func appendBuildOutput(_ text: String) {
        buildOutput += text
        if buildOutput.count > 120_000 {
            buildOutput = String(buildOutput.suffix(120_000))
        }
    }

    private func finishBuild(code: Int32) {
        isBuilding = false
        isCancellingBuild = false
        buildRunner = nil
        let platform = buildingPlatform ?? self.platform
        let config = buildingConfiguration ?? configuration
        buildingPlatform = nil
        buildingConfiguration = nil
        if buildCancelRequested {
            buildStatus = "Build cancelled."
            buildIsError = false
        } else if code == 0 {
            buildStatus = "Build succeeded - \(config.rawValue) | \(platform.label)"
            buildIsError = false
            refreshAssetLists()
        } else {
            buildStatus = "Build failed (exit code \(code))"
            buildIsError = true
        }
        buildCancelRequested = false
    }

    // MARK: Asset download

    func downloadAssets() {
        guard !isDownloading else { return }
        guard let spec = Commands.downloadCommand(mode: mode) else {
            downloadStatus = "Asset downloader not found."
            downloadIsError = true
            return
        }
        isDownloading = true
        downloadFraction = nil
        downloadOutput = ""
        downloadLineBuffer = ""
        downloadStatus = "Checking assets..."
        downloadIsError = false
        downloadCancelRequested = false
        let runner = ProcessRunner()
        runner.onOutput = { [weak self] text in
            DispatchQueue.main.async { self?.handleDownloadOutput(text) }
        }
        runner.onExit = { [weak self] code in
            DispatchQueue.main.async { self?.finishDownload(code: code) }
        }
        do {
            try runner.start(executablePath: spec.executablePath, arguments: spec.arguments, workingDirectory: spec.workingDirectory)
            downloadRunner = runner
            transientMessage = nil
            transientIsError = false
        } catch {
            isDownloading = false
            downloadStatus = "Download failed to start: \(error.localizedDescription)"
            downloadIsError = true
        }
    }

    func cancelDownload() {
        guard isDownloading else { return }
        downloadCancelRequested = true
        downloadStatus = "Cancelling download..."
        downloadRunner?.cancelGracefully()
    }

    private func appendDownloadOutput(_ line: String) {
        downloadOutput += line + "\n"
        if downloadOutput.count > 60_000 {
            downloadOutput = String(downloadOutput.suffix(60_000))
        }
    }

    private func handleDownloadOutput(_ text: String) {
        downloadOutput += text
        if downloadOutput.count > 60_000 {
            downloadOutput = String(downloadOutput.suffix(60_000))
        }
        downloadLineBuffer += text
        while let newline = downloadLineBuffer.firstIndex(of: "\n") {
            let line = String(downloadLineBuffer[..<newline]).trimmingCharacters(in: .whitespacesAndNewlines)
            downloadLineBuffer = String(downloadLineBuffer[downloadLineBuffer.index(after: newline)...])
            guard !line.isEmpty else { continue }
            parseDownloadLine(line)
        }
    }

    private func parseDownloadLine(_ line: String) {
        if let range = line.range(of: "Downloaded "), let colon = line[range.upperBound...].firstIndex(of: ":") {
            let piece = line[range.upperBound..<colon]
            let parts = piece.split(separator: "/")
            if parts.count == 2, let done = Int(parts[0].trimmingCharacters(in: .whitespaces)),
               let total = Int(parts[1].trimmingCharacters(in: .whitespaces)), total > 0 {
                downloadFraction = min(1.0, max(0.0, Double(done) / Double(total)))
                downloadStatus = "Downloading assets \(done)/\(total)..."
                return
            }
        }
        if line.contains("Downloading ") && line.contains("asset(s)") {
            downloadFraction = 0
            downloadStatus = line.replacingOccurrences(of: "[T850] ", with: "")
            return
        }
        if line.contains("Cloud assets ready") {
            if line.contains("missing=0") || line.contains("Cloud assets ready (") {
                downloadFraction = 1
            }
            downloadStatus = line.replacingOccurrences(of: "[T850] ", with: "")
            return
        }
        if line.contains("WARNING") {
            downloadStatus = line.replacingOccurrences(of: "[T850] ", with: "")
        }
    }

    private func finishDownload(code: Int32) {
        isDownloading = false
        downloadRunner = nil
        refreshAssetLists()
        if downloadCancelRequested {
            downloadStatus = "Download cancelled."
            downloadIsError = false
            downloadFraction = nil
        } else if code == 0 {
            downloadStatus = "Assets ready."
            downloadIsError = false
            if downloadFraction == nil { downloadFraction = 1 }
        } else {
            downloadStatus = "Asset download ended with code \(code)."
            downloadIsError = true
            if downloadFraction == nil { downloadFraction = nil }
        }
        downloadCancelRequested = false
    }

    // MARK: Close-window stop

    func cancelAllBusyWorkSynchronously() {
        if isBuilding {
            buildCancelRequested = true
            isCancellingBuild = true
            buildStatus = "Cancelling build..."
            buildRunner?.cancelSynchronously()
            buildRunner = nil
            isBuilding = false
            buildingPlatform = nil
            buildingConfiguration = nil
            buildStatus = "Build cancelled."
            buildIsError = false
        }
        if isDownloading {
            downloadCancelRequested = true
            downloadRunner?.cancelSynchronously()
            downloadRunner = nil
            isDownloading = false
            downloadStatus = "Download cancelled."
            downloadIsError = false
            downloadFraction = nil
        }
    }

    // MARK: Command copy and file pickers

    func copyCommand() {
        let preview = commandPreview
        guard !preview.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(preview, forType: .string)
        transientMessage = "Copied command line."
        transientIsError = false
    }

    func browseModel() {
        let panel = NSOpenPanel()
        panel.title = "Select model"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [UTType(filenameExtension: "glb"), UTType(filenameExtension: "gltf")].compactMap { $0 }
        if let directory = modelBrowserDirectory, FileManager.default.fileExists(atPath: directory.path) {
            panel.directoryURL = directory
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let dir = modelBrowserDirectory, let relative = AssetLookup.relativePath(of: url, under: dir) {
            settings.model = "Models/" + relative
        } else {
            settings.model = url.path
        }
    }

    func browseSceneFile() {
        let panel = NSOpenPanel()
        panel.title = "Select .t8scene"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [UTType(filenameExtension: "t8scene")].compactMap { $0 }
        if let directory = sceneBrowserDirectory, FileManager.default.fileExists(atPath: directory.path) {
            panel.directoryURL = directory
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let dir = sceneBrowserDirectory, let relative = AssetLookup.relativePath(of: url, under: dir) {
            settings.sceneFile = "Scenes/" + relative
        } else {
            settings.sceneFile = url.path
        }
    }

    func browseReplay() {
        let panel = NSOpenPanel()
        panel.title = "Select snapshot.json"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [UTType.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        settings.replayPath = url.path
        settings.replayEnabled = true
    }
}
